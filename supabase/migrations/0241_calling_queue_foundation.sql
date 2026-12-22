-- 0241 · Calling · Smart Queue, part 1 — foundation (STAGING FIRST; production only with the owner's OK).
--
-- Nothing here changes what callers or admins see today. Two new flags, both 'off':
--   calling_autofill   the background job (0242) fills the calling pool from VSAT leads and keeps the queue up to date
--   calling_next_lead  (part 2) the caller console's "Next Lead" flow
--
-- What this adds:
--   calling_settings        one row: lease, SLA, callback grace, attempts, retry gap, fresh quota, calling hours (IST),
--                           caller capacity. Admin reads / saves it through calling_settings_get / calling_settings_save.
--   calling_stage_rules     one row per student stage (the 20 VSAT pipeline stages + no_application + not_registered):
--                           kind (hot / fresh / wait / closed), weight, the call reason and a short script.
--                           Read-only for admins (calling_stage_rules_list). Kinds approved by the owner on 15 Dec.
--   calling_queue           queue state per lead, kept OUT of calling_leads so a refresh never touches
--                           calling_leads.updated_at (the caller console sorts by it) and never fires its triggers.
--   calling_lead_events     audit: what happened to a lead, who did it, before / after.
--   calling_sync_seen       which VSAT lead (lead_manager.lead_id) the job already brought in, and to which calling lead.
--                           A lead is brought in once: if an admin trashes it, it never comes back by itself.
--   calling_leads_phone10_live_uq   one live (not trashed) calling lead per phone. The migration stops if there are
--                           live duplicates, so they can be cleaned by hand first.
--   calling_import          same as 0071, except a duplicate phone with "dedupe off" is now counted as skipped
--                           instead of failing the whole import on the new unique index.
--   calling__queue_slot     pure helper: (kind, on hold, weight, entered, arrived, now) → level, rank.
--   rt__calling_assign      same as 0149, except it stays quiet while the job holds 'calling.quiet' = 'on' for its
--                           own transaction (the job then sends one broadcast instead of one per row).
--
-- Queue levels (part 1; L0 callbacks and L4 retries come with part 2):
--   L1 hot stage entered < 2 h (newest first) · L2 hot · L3 fresh, arrived < 48 h (newest first) · L5 backlog / waiting
--   closed: level null + closed_reason.
-- Rank: score = weight + 1 point per hour waiting. "now" is the same for every row, so ordering by
--   weight·3600 − epoch(since) gives the same order as the live score and never has to be recomputed as time passes.
--   Newest-first levels use epoch(since). A fetch is then one index range: (level, rank desc), O(log n).
--
-- Not changed: calling_leads columns, every other calling_* function, caller console, admin screens (apart from the
-- new settings form and rules list in Callers), lead_manager (read only), Elevate (synced rows keep every utm_* null,
-- so elevate_on_calling_lead never queues them).
--
-- Security: every new table has RLS on, no policies, no client grants. RPCs are SECURITY DEFINER, search_path '',
-- admin-checked inside, reject unknown keys, revoked from public / anon, granted to authenticated.
--
-- Rollback: supabase/rollback/0241_calling_queue_foundation_down.sql
-- Tests:    supabase/tests/calling_queue_foundation.test.sql

-- ── 0. flags (off) ────────────────────────────────────────────────────────────
insert into public.app_flags (key, value, updated_by) values
  ('calling_autofill', 'off', 'migration 0241'),
  ('calling_next_lead', 'off', 'migration 0241')
on conflict (key) do nothing;

-- ── 1. settings ───────────────────────────────────────────────────────────────
create table if not exists public.calling_settings (
  id smallint primary key default 1 check (id = 1),
  lease_min int not null default 20 check (lease_min between 1 and 240),
  sla_min int not null default 10 check (sla_min between 1 and 240),
  callback_grace_min int not null default 120 check (callback_grace_min between 0 and 1440),
  max_attempts int not null default 6 check (max_attempts between 1 and 20),
  retry_gap_min int not null default 120 check (retry_gap_min between 5 and 10080),
  fresh_quota int not null default 5 check (fresh_quota between 1 and 50),
  hours_start time not null default '09:00' check (hours_start >= '06:00'),
  hours_end time not null default '21:00' check (hours_end <= '23:00'),
  caller_capacity int not null default 150 check (caller_capacity between 1 and 2000),
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  constraint calling_settings_hours check (hours_start < hours_end)
);
alter table public.calling_settings enable row level security;
revoke all on table public.calling_settings from public, anon, authenticated;
insert into public.calling_settings (id) values (1) on conflict (id) do nothing;

create or replace function public.calling__settings_json()
returns jsonb language sql stable security definer set search_path to '' as $fn$
  select jsonb_build_object(
    'lease_min', s.lease_min, 'sla_min', s.sla_min, 'callback_grace_min', s.callback_grace_min,
    'max_attempts', s.max_attempts, 'retry_gap_min', s.retry_gap_min, 'fresh_quota', s.fresh_quota,
    'hours_start', to_char(s.hours_start, 'HH24:MI'), 'hours_end', to_char(s.hours_end, 'HH24:MI'),
    'caller_capacity', s.caller_capacity, 'updated_at', s.updated_at,
    'calling_autofill', coalesce((select value from public.app_flags where key = 'calling_autofill'), 'off'),
    'calling_next_lead', coalesce((select value from public.app_flags where key = 'calling_next_lead'), 'off'))
  from public.calling_settings s where s.id = 1
$fn$;
revoke all on function public.calling__settings_json() from public, anon, authenticated;

-- admin: read the settings (and, read-only, the two flags)
create or replace function public.calling_settings_get()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  return jsonb_build_object('ok', true, 'settings', public.calling__settings_json());
end; $fn$;
revoke all on function public.calling_settings_get() from public, anon;
grant execute on function public.calling_settings_get() to authenticated;

-- admin: save some or all settings. Numbers must be plain whole numbers, times HH:MM (IST). Unknown keys refused.
create or replace function public.calling_settings_save(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  k text; v text;
  ints constant text[] := array['lease_min', 'sla_min', 'callback_grace_min', 'max_attempts', 'retry_gap_min', 'fresh_quota', 'caller_capacity'];
  times constant text[] := array['hours_start', 'hours_end'];
  s public.calling_settings;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
  for k in select jsonb_object_keys(p) loop
    if not (k = any(ints) or k = any(times)) then return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', k); end if;
    v := p->>k;
    if k = any(ints) and (v is null or v !~ '^[0-9]{1,5}$') then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', k); end if;
    if k = any(times) and (v is null or v !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$') then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', k); end if;
  end loop;
  select * into s from public.calling_settings where id = 1 for update;
  begin
    update public.calling_settings set
      lease_min          = coalesce((p->>'lease_min')::int, lease_min),
      sla_min            = coalesce((p->>'sla_min')::int, sla_min),
      callback_grace_min = coalesce((p->>'callback_grace_min')::int, callback_grace_min),
      max_attempts       = coalesce((p->>'max_attempts')::int, max_attempts),
      retry_gap_min      = coalesce((p->>'retry_gap_min')::int, retry_gap_min),
      fresh_quota        = coalesce((p->>'fresh_quota')::int, fresh_quota),
      hours_start        = coalesce((p->>'hours_start')::time, hours_start),
      hours_end          = coalesce((p->>'hours_end')::time, hours_end),
      caller_capacity    = coalesce((p->>'caller_capacity')::int, caller_capacity),
      updated_at = now(), updated_by = auth.uid()
    where id = 1;
  exception when check_violation then
    return jsonb_build_object('ok', false, 'error', 'out_of_range');
  end;
  return jsonb_build_object('ok', true, 'settings', public.calling__settings_json());
end; $fn$;
revoke all on function public.calling_settings_save(jsonb) from public, anon;
grant execute on function public.calling_settings_save(jsonb) to authenticated;

-- ── 2. stage rules ────────────────────────────────────────────────────────────
create table if not exists public.calling_stage_rules (
  stage text primary key,
  kind text not null check (kind in ('hot', 'fresh', 'wait', 'closed')),
  weight int not null default 0 check (weight between 0 and 100),
  reason text not null,
  script text not null,
  sort int not null
);
alter table public.calling_stage_rules enable row level security;
revoke all on table public.calling_stage_rules from public, anon, authenticated;

insert into public.calling_stage_rules (stage, kind, weight, sort, reason, script) values
  ('applied',                  'hot',    40,  1, 'Started the application, fee not paid yet',
     'Ask what is stopping them, answer it, and help them pay the application fee today.'),
  ('application_fee_paid',     'hot',    45,  2, 'Paid the fee, VSAT slot not booked yet',
     'Congratulate them and help them pick a VSAT slot now.'),
  ('booked',                   'hot',    50,  3, 'VSAT slot booked',
     'Confirm the date and time, and check their device, internet and quiet room for the test.'),
  ('eligible',                 'hot',    55,  4, 'Eligible to take the VSAT',
     'Make sure they will sit the exam on their slot; answer any last questions.'),
  ('vsat_not_appeared',        'hot',    60,  5, 'Missed the VSAT',
     'Find out what happened and help them book a new slot.'),
  ('vsat_cleared',             'hot',    68,  6, 'Cleared the VSAT, interview not scheduled yet',
     'Congratulate them and help them schedule the interview.'),
  ('interview_scheduled',      'hot',    70,  7, 'Interview scheduled',
     'Confirm the time and the meeting link, and share how to prepare.'),
  ('pi_not_appeared',          'hot',    72,  8, 'Missed the interview',
     'Find out what happened and help them reschedule the interview.'),
  ('pi_cleared',               'hot',    75,  9, 'Cleared the interview, counselling not scheduled yet',
     'Congratulate them and help them book the counselling session (with a parent).'),
  ('counselling_scheduled',    'hot',    80, 10, 'Counselling scheduled',
     'Confirm the time and remind them to bring a parent.'),
  ('counselling_not_appeared', 'hot',    85, 11, 'Missed the counselling session',
     'Find out what happened and help them rebook counselling.'),
  ('offer_sent',               'hot',    95, 12, 'Offer sent, seat not booked yet',
     'Walk them through the offer and the fee, answer parent questions, and help them book the seat before it lapses.'),
  ('exam_taken',               'wait',   20, 13, 'Took the VSAT, waiting for the result',
     'Check in, tell them when results come, and answer questions about the programme.'),
  ('interviewed',              'wait',   25, 14, 'Interviewed, waiting for the result',
     'Check in and tell them when they will hear back.'),
  ('counselled',               'wait',   30, 15, 'Counselled, waiting for the offer',
     'Check in, answer any open questions from the family.'),
  ('no_application',           'fresh',  15, 16, 'Registered on Vedam One, no application yet',
     'Introduce the programme and the VSAT, and help them start the application.'),
  ('not_registered',           'fresh',  10, 17, 'Not registered on Vedam One',
     'Introduce Vedam and help them register on Vedam One.'),
  ('vsat_not_cleared',         'closed',  0, 18, 'Did not clear the VSAT', 'No call.'),
  ('pi_not_cleared',           'closed',  0, 19, 'Did not clear the interview', 'No call.'),
  ('enrolled',                 'closed',  0, 20, 'Enrolled', 'No call.'),
  ('offer_lapsed',             'closed',  0, 21, 'Offer lapsed', 'No call.'),
  ('offer_cancelled',          'closed',  0, 22, 'Offer cancelled', 'No call.')
on conflict (stage) do nothing;

-- admin: the rules, read-only
create or replace function public.calling_stage_rules_list()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('stage', stage, 'kind', kind, 'weight', weight, 'reason', reason, 'script', script) order by sort)
                     from public.calling_stage_rules), '[]'::jsonb);
end; $fn$;
revoke all on function public.calling_stage_rules_list() from public, anon;
grant execute on function public.calling_stage_rules_list() to authenticated;

-- ── 3. queue state, audit, sync memory ────────────────────────────────────────
create table if not exists public.calling_queue (
  lead_id uuid primary key references public.calling_leads(id) on delete cascade,
  stage text,                         -- calling__vsat_stage value
  pipeline_status text,               -- vsat_pipeline.status (active / on_hold), null without an application
  stage_entered_at timestamptz,
  arrived_at timestamptz not null,    -- when the lead reached Vedam (VSAT lead created / CSV row created)
  level smallint check (level between 0 and 5),
  rank double precision,
  closed_reason text,
  closed_by text check (closed_by in ('stage', 'caller', 'admin')),
  closed_at timestamptz,
  attempts int not null default 0,
  changed_at timestamptz not null default now()   -- last time the job changed this row
);
alter table public.calling_queue enable row level security;
revoke all on table public.calling_queue from public, anon, authenticated;
create index if not exists calling_queue_fetch_idx on public.calling_queue (level, rank desc) where level is not null;

create table if not exists public.calling_lead_events (
  id bigint generated always as identity primary key,
  lead_id uuid not null references public.calling_leads(id) on delete cascade,
  kind text not null check (kind in ('sync_insert', 'sync_link', 'stage_change', 'closed', 'reopened',
                                     'assign', 'reassign', 'claim', 'lease_expired', 'disposition', 'callback_set', 'sla_reroute')),
  actor uuid references auth.users(id) on delete set null,   -- null = the background job
  before jsonb,
  after jsonb,
  note text,
  created_at timestamptz not null default now()
);
alter table public.calling_lead_events enable row level security;
revoke all on table public.calling_lead_events from public, anon, authenticated;
create index if not exists calling_lead_events_lead_idx on public.calling_lead_events (lead_id, created_at desc);

create table if not exists public.calling_sync_seen (
  lead_id uuid primary key,                    -- lead_manager.lead_id (no FK: lead_manager rows may be purged)
  calling_lead_id uuid,                        -- the calling lead it was linked to / created as
  action text not null check (action in ('inserted', 'linked')),
  seen_at timestamptz not null default now()
);
alter table public.calling_sync_seen enable row level security;
revoke all on table public.calling_sync_seen from public, anon, authenticated;
create index if not exists calling_sync_seen_cl_idx on public.calling_sync_seen (calling_lead_id);

-- ── 4. one live lead per phone ────────────────────────────────────────────────
do $$
declare n int;
begin
  select count(*) into n from (select phone10 from public.calling_leads where not is_trashed and phone10 is not null
                                group by phone10 having count(*) > 1) d;
  if n > 0 then
    raise exception '0241 stopped: % phone number(s) have more than one live calling lead. Trash the extra rows in Admin → Calling → Calling Data, then run again.', n;
  end if;
end $$;
create unique index if not exists calling_leads_phone10_live_uq on public.calling_leads (phone10) where not is_trashed;

-- CSV / bulk import — as 0071; a duplicate phone that slips past "dedupe off" is skipped, not an error.
create or replace function public.calling_import(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare r jsonb; v_ins int := 0; v_skip int := 0; v_n int;
  v_dedupe boolean := coalesce((p->>'dedupe')::boolean,true);
  v_src text := coalesce(nullif(p->>'source',''),'csv'); v_p10 text;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode='42501'; end if;
  if v_src not in ('school_connect','csv','inbound','manual') then v_src := 'csv'; end if;
  for r in select value from jsonb_array_elements(coalesce(p->'rows','[]')) loop
    v_p10 := public.phone10(r->>'phone');
    if v_p10 is null or length(v_p10) < 10 then v_skip := v_skip+1; continue; end if;
    if v_dedupe and exists (select 1 from public.calling_leads where phone10=v_p10) then v_skip := v_skip+1; continue; end if;
    insert into public.calling_leads(name,stream,phone,email,source,utm_source,utm_medium,utm_campaign,remarks)
    values (nullif(r->>'name',''), nullif(r->>'stream',''), r->>'phone', nullif(r->>'email',''), v_src,
            nullif(r->>'utm_source',''), nullif(r->>'utm_medium',''), nullif(r->>'utm_campaign',''), nullif(r->>'remarks',''))
    on conflict (phone10) where not is_trashed do nothing;   -- 0241: one live lead per phone
    get diagnostics v_n = row_count;
    if v_n = 1 then v_ins := v_ins+1; else v_skip := v_skip+1; end if;
  end loop;
  return jsonb_build_object('ok',true,'inserted',v_ins,'skipped',v_skip);
end; $fn$;
revoke execute on function public.calling_import(jsonb) from public, anon;
grant execute on function public.calling_import(jsonb) to authenticated;

-- ── 5. the queue slot of one lead (pure) ──────────────────────────────────────
-- kind: the stage's rule kind (null = unknown stage, treated as waiting). Returns level null for closed.
create or replace function public.calling__queue_slot(
  p_kind text, p_on_hold boolean, p_weight int, p_entered timestamptz, p_arrived timestamptz, p_now timestamptz,
  out level smallint, out rank double precision)
language plpgsql immutable set search_path to '' as $fn$
declare
  v_kind text := coalesce(p_kind, 'wait');
  v_since timestamptz;
begin
  if v_kind = 'closed' then level := null; rank := null; return; end if;
  if p_on_hold then v_kind := 'wait'; end if;
  if v_kind = 'hot' then
    v_since := coalesce(p_entered, p_arrived);
    if p_now - v_since < interval '2 hours' then level := 1; rank := extract(epoch from v_since); return; end if;
    level := 2;
  elsif v_kind = 'fresh' then
    v_since := p_arrived;
    if p_now - v_since < interval '48 hours' then level := 3; rank := extract(epoch from v_since); return; end if;
    level := 5;
  else
    v_since := coalesce(p_entered, p_arrived);
    level := 5;
  end if;
  rank := coalesce(p_weight, 0) * 3600.0 - extract(epoch from v_since);
end; $fn$;
revoke all on function public.calling__queue_slot(text, boolean, int, timestamptz, timestamptz, timestamptz) from public, anon, authenticated;

-- ── 6. realtime: quiet while the job writes ───────────────────────────────────
create or replace function public.rt__calling_assign() returns trigger language plpgsql
  security definer set search_path to '' as $fn$
begin
  -- 0241: the calling job sets calling.quiet for its own transaction and sends one broadcast at the end
  if coalesce(current_setting('calling.quiet', true), '') = 'on' then return null; end if;
  if tg_op = 'INSERT' or (old.assigned_to is distinct from new.assigned_to) then
    perform realtime.send(jsonb_build_object('at', extract(epoch from clock_timestamp())), 'change', 'calling_leads', true);
  end if;
  return null;
end $fn$;
revoke all on function public.rt__calling_assign() from public, anon, authenticated;
