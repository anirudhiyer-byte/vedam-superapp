-- 0243 · Calling · Smart Queue, part 2 — Next Lead, dispositions, callback lock (STAGING FIRST; production only with the owner's OK).
--
-- Switched by app_flags.calling_next_lead (seeded 'off' in 0241). Off = nothing here is reachable by a caller and the
-- console looks exactly as before. Next Lead also needs calling_autofill = 'on' (the job that keeps the queue fresh).
--
-- What it adds
--   calling_queue      owner (copy of calling_leads.assigned_to, kept in step by trigger trg_calling_queue_owner),
--                      lease_owner / lease_until (the lead a caller is on right now; one per caller, unique index),
--                      next_at (not offered before), hold (retry | backlog | priority), callback_at / callback_by /
--                      callback_count (the callback lock).
--   calling_caller_state   per caller: how many Next Leads they fetched (for fresh_quota).
--   calling_lead_events.alert  rows an admin should see (callback handed back to the pool).
--
--   calling_next_lead(p)    caller: { peek? }. One transaction, FOR UPDATE SKIP LOCKED, so two callers never get one lead.
--                           Order: my due callbacks (L0) → by level 1..5, my own lead before a pool lead within a level.
--                           Every fresh_quota-th fetch looks at L4 / L5 first. Taking a pool lead makes the caller its owner.
--                           A caller holds one lead at a time: until it is disposed (or the lease ends) Next Lead returns it again.
--                           Outside calling hours (IST) it returns { error: 'outside_hours', opens_at }.
--   calling_dispose(p)      caller: { lead_id, outcome, reason?, callback_at?, note? } on their own lead. Sets the next level:
--                             connected       stage level, not offered for 24 h
--                             not_connected   attempts + 1 → L4 after retry_gap_min; at max_attempts → backlog (L5)
--                             wrong_number    closed (caller)        dnd   closed (caller), never offered again
--                             interested      with callback_at → L0; else like connected
--                             not_interested  closed (caller), reason fees | location | jee | parents | other
--                             callback        L0 for the owner at callback_at (future, inside calling hours);
--                                             first callback + 3 reschedules, then 'callback_limit'
--   calling_my_callbacks()  caller: my open callbacks.
--   calling_next_lead_flags()  caller / admin: { next_lead, queue } so the console knows what to show.
--   calling_alerts(p)       admin: latest alerts.
--
--   calling__tick() gains
--     c. leases past lease_until are released (event lease_expired); the lead stays with its owner.
--     d. a callback more than callback_grace_min past due, or whose owner is no longer a caller (or has no owner), goes
--        back to the pool at the top of L1 ('priority'; not before the promised time if that is still ahead), with the
--        note "callback promised by X at T" and an admin alert.
--     b. (refresh) keeps callbacks (L0), retries (L4), backlog (L5) and priority (L1); a stage change clears retry /
--        backlog, attempts and next_at; a close clears the callback and the lease. A row someone changed while the job
--        ran is left for the next run (no lost updates).
--
-- Locking: everything that decides who gets a lead lives on the calling_queue row that is locked. Lock order is always
-- calling_leads → calling_queue; next_lead takes calling_queue first but only with SKIP LOCKED, so it never waits on
-- calling_leads and cannot deadlock. The job never waits for a row a caller is working on (SKIP LOCKED in c and d).
-- Claims and the job's hand-backs are quiet on realtime (no reload storm on every caller's console).
--
-- Rollback: supabase/rollback/0243_calling_next_lead_down.sql
-- Tests:    supabase/tests/calling_next_lead.test.sql

-- ── 1. queue columns ───────────────────────────────────────────────────────────
alter table public.calling_queue
  add column owner uuid,
  add column lease_owner uuid,
  add column lease_until timestamptz,
  add column next_at timestamptz,
  add column hold text,
  add column callback_at timestamptz,
  add column callback_by uuid,
  add column callback_count smallint not null default 0;

alter table public.calling_queue
  add constraint calling_queue_hold_check check (hold in ('retry', 'backlog', 'priority')),
  add constraint calling_queue_lease_check check ((lease_owner is null) = (lease_until is null)),
  add constraint calling_queue_callback_check check ((callback_at is null) = (callback_by is null)),
  add constraint calling_queue_callback_count_check check (callback_count between 0 and 4);

update public.calling_queue q set owner = l.assigned_to
  from public.calling_leads l where l.id = q.lead_id and q.owner is distinct from l.assigned_to;

create unique index calling_queue_one_lease_uq on public.calling_queue (lease_owner) where lease_owner is not null;
create index calling_queue_owner_idx on public.calling_queue (owner, level, rank desc) where level is not null;
create index calling_queue_pool_idx on public.calling_queue (level, rank desc)
  where level is not null and owner is null and lease_owner is null;
create index calling_queue_lease_idx on public.calling_queue (lease_until) where lease_until is not null;
create index calling_queue_callback_idx on public.calling_queue (callback_at) where callback_at is not null;

-- ── 2. alerts + per-caller state ───────────────────────────────────────────────
alter table public.calling_lead_events add column alert boolean not null default false;
create index calling_lead_events_alert_idx on public.calling_lead_events (created_at desc) where alert;

create table public.calling_caller_state (
  user_id uuid primary key references auth.users (id) on delete cascade,
  fetches bigint not null default 0,
  last_fetch_at timestamptz
);
alter table public.calling_caller_state enable row level security;
revoke all on public.calling_caller_state from public, anon, authenticated;

-- ── 3. helpers (server only) ───────────────────────────────────────────────────
create or replace function public.calling__flag_on(p_key text)
returns boolean language sql stable security definer set search_path to '' as $fn$
  select coalesce((select f.value from public.app_flags f where f.key = p_key), 'off') = 'on'
$fn$;
revoke all on function public.calling__flag_on(text) from public, anon, authenticated;

-- calling hours (IST) at a moment; opens_at = next opening when closed
create or replace function public.calling__hours(p_at timestamptz, out is_open boolean, out opens_at timestamptz)
language plpgsql stable security definer set search_path to '' as $fn$
declare
  s public.calling_settings;
  v_local timestamp := p_at at time zone 'Asia/Kolkata';
begin
  select * into s from public.calling_settings where id = 1;
  is_open := coalesce(v_local::time >= s.hours_start and v_local::time < s.hours_end, false);
  opens_at := case when is_open then null
                   when v_local::time < s.hours_start then (v_local::date + s.hours_start) at time zone 'Asia/Kolkata'
                   else (v_local::date + 1 + s.hours_start) at time zone 'Asia/Kolkata' end;
end; $fn$;
revoke all on function public.calling__hours(timestamptz) from public, anon, authenticated;

-- the level / rank a queue row should have (stage slot, overridden by a close, callback or hold)
create or replace function public.calling__slot(
  p_kind text, p_on_hold boolean, p_weight integer, p_entered timestamptz, p_arrived timestamptz, p_now timestamptz,
  p_closed boolean, p_trashed boolean, p_hold text, p_callback_at timestamptz, p_next_at timestamptz, p_rank double precision,
  out level smallint, out rank double precision)
language plpgsql immutable set search_path to '' as $fn$
declare s record;
begin
  if p_closed or p_trashed then level := null; rank := null; return; end if;
  if p_callback_at is not null then level := 0; rank := -extract(epoch from p_callback_at); return; end if;
  if p_hold = 'priority' then level := 1; rank := coalesce(p_rank, extract(epoch from p_now)); return; end if;
  if p_hold = 'retry' then level := 4; rank := -extract(epoch from coalesce(p_next_at, p_now)); return; end if;
  if p_hold = 'backlog' then
    select * into s from public.calling__queue_slot('wait', false, p_weight, p_entered, p_arrived, p_now);
  else
    select * into s from public.calling__queue_slot(p_kind, p_on_hold, p_weight, p_entered, p_arrived, p_now);
  end if;
  level := s.level; rank := s.rank;
end; $fn$;
revoke all on function public.calling__slot(text, boolean, integer, timestamptz, timestamptz, timestamptz, boolean, boolean,
                                            text, timestamptz, timestamptz, double precision) from public, anon, authenticated;

create or replace function public.calling__user_name(p uuid)
returns text language sql stable security definer set search_path to '' as $fn$
  select coalesce(nullif(btrim(pr.full_name), ''), split_part(au.email, '@', 1))
    from auth.users au left join public.profiles pr on pr.id = au.id
   where au.id = p
$fn$;
revoke all on function public.calling__user_name(uuid) from public, anon, authenticated;

-- what the caller sees on the Next Lead card; source is read live from lead_manager, never copied
create or replace function public.calling__lead_card(p_lead uuid)
returns jsonb language sql stable security definer set search_path to '' as $fn$
  select jsonb_build_object(
    'id', l.id, 'name', l.name, 'phone', l.phone, 'email', l.email, 'stream', l.stream,
    'call_count', l.call_count, 'last_called_at', l.last_called_at, 'remarks', l.remarks,
    'registered', l.linked_profile_id is not null, 'vsat_paid', l.vsat_paid, 'origin', l.source,
    'stage', q.stage, 'kind', r.kind, 'reason', r.reason, 'script', r.script,
    'level', q.level, 'attempts', q.attempts, 'hold', q.hold,
    'callback_at', q.callback_at, 'callback_by', public.calling__user_name(q.callback_by), 'callback_count', q.callback_count,
    'lease_until', q.lease_until,
    'source', (select jsonb_build_object('lead_source', lm.lead_source, 'utm_source', lm.primary_utm_source,
                                         'utm_medium', lm.primary_utm_medium, 'utm_campaign', lm.primary_utm_campaign)
                 from public.lead_manager lm where lm.lead_id = l.linked_profile_id
                order by lm.created_at limit 1),
    'notes', coalesce((select jsonb_agg(jsonb_build_object('at', ev.created_at, 'kind', ev.kind, 'note', ev.note,
                                                           'by', public.calling__user_name(ev.actor)) order by ev.created_at desc)
                         from (select e.created_at, e.kind, e.note, e.actor from public.calling_lead_events e
                                where e.lead_id = l.id and e.note is not null
                                order by e.created_at desc limit 5) ev), '[]'::jsonb))
    from public.calling_leads l
    join public.calling_queue q on q.lead_id = l.id
    left join public.calling_stage_rules r on r.stage = q.stage
   where l.id = p_lead
$fn$;
revoke all on function public.calling__lead_card(uuid) from public, anon, authenticated;

-- ── 4. keep calling_queue.owner in step with calling_leads.assigned_to ─────────
create or replace function public.calling__queue_owner_sync()
returns trigger language plpgsql security definer set search_path to '' as $fn$
begin
  update public.calling_queue q
     set owner = new.assigned_to,
         lease_owner = case when new.is_trashed or q.lease_owner is distinct from new.assigned_to then null else q.lease_owner end,
         lease_until = case when new.is_trashed or q.lease_owner is distinct from new.assigned_to then null else q.lease_until end,
         level = case when new.is_trashed then null else q.level end,
         rank = case when new.is_trashed then null else q.rank end
   where q.lead_id = new.id;
  return null;
end; $fn$;
revoke all on function public.calling__queue_owner_sync() from public, anon, authenticated;

create trigger trg_calling_queue_owner
  after update of assigned_to, is_trashed on public.calling_leads
  for each row when (old.assigned_to is distinct from new.assigned_to or old.is_trashed is distinct from new.is_trashed)
  execute function public.calling__queue_owner_sync();

-- ── 5. caller / admin functions ────────────────────────────────────────────────
create or replace function public.calling_next_lead_flags()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
begin
  if not (public.is_admin() or public.is_caller()) then raise exception 'forbidden' using errcode = '42501'; end if;
  return jsonb_build_object('next_lead', public.calling__flag_on('calling_next_lead'),
                            'queue', public.calling__flag_on('calling_autofill'));
end; $fn$;
revoke all on function public.calling_next_lead_flags() from public, anon;
grant execute on function public.calling_next_lead_flags() to authenticated;

create or replace function public.calling_next_lead(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  v_me uuid := auth.uid();
  v_now timestamptz := now();
  v_peek boolean := false;
  k text;
  s public.calling_settings;
  q public.calling_queue;
  v_lead public.calling_leads;
  v_hours record;
  v_fetch bigint;
  v_quota boolean;
  v_lvl int;
  v_try int;
  v_id uuid;
  v_got boolean := false;
  v_from text;
  v_skip uuid[] := '{}';
  v_why text;
begin
  if not public.is_caller() then raise exception 'forbidden' using errcode = '42501'; end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
  for k in select jsonb_object_keys(p) loop
    if k <> 'peek' then return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', k); end if;
  end loop;
  if p ? 'peek' then
    if jsonb_typeof(p->'peek') <> 'boolean' then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'peek'); end if;
    v_peek := (p->>'peek')::boolean;
  end if;
  if not public.calling__flag_on('calling_next_lead') then return jsonb_build_object('ok', false, 'error', 'off'); end if;
  if not public.calling__flag_on('calling_autofill') then return jsonb_build_object('ok', false, 'error', 'queue_off'); end if;

  -- one Next Lead at a time per caller (double click, two tabs)
  perform pg_advisory_xact_lock(hashtext('public.calling_next_lead'), hashtext(v_me::text));
  perform set_config('calling.quiet', 'on', true);

  -- 1. the lead I already hold comes back until it is disposed or the lease ends
  select * into q from public.calling_queue where lease_owner = v_me for update;
  if found then
    if q.lease_until > v_now and q.owner is not distinct from v_me and q.level is not null and q.closed_by is null then
      perform set_config('calling.quiet', '', true);
      return jsonb_build_object('ok', true, 'pending', true, 'lead', public.calling__lead_card(q.lead_id));
    end if;
    v_why := case when q.lease_until <= v_now then 'expired' when q.owner is distinct from v_me then 'reassigned' else 'closed' end;
    update public.calling_queue set lease_owner = null, lease_until = null where lead_id = q.lead_id;
    insert into public.calling_lead_events (lead_id, actor, kind, before, after)
    values (q.lead_id, v_me, 'lease_expired', jsonb_build_object('lease_until', q.lease_until), jsonb_build_object('why', v_why));
  end if;
  if v_peek then
    perform set_config('calling.quiet', '', true);
    return jsonb_build_object('ok', true, 'pending', false, 'lead', null);
  end if;

  -- 2. calling hours
  select * into v_hours from public.calling__hours(v_now);
  if not v_hours.is_open then
    perform set_config('calling.quiet', '', true);
    return jsonb_build_object('ok', false, 'error', 'outside_hours', 'opens_at', v_hours.opens_at);
  end if;

  -- 3. every fresh_quota-th fetch looks at retries / backlog first
  select * into s from public.calling_settings where id = 1;
  insert into public.calling_caller_state as cs (user_id, fetches, last_fetch_at) values (v_me, 1, v_now)
  on conflict (user_id) do update set fetches = cs.fetches + 1, last_fetch_at = v_now
  returning cs.fetches into v_fetch;
  v_quota := v_fetch % s.fresh_quota = 0;

  -- 4. pick: lock the queue row (SKIP LOCKED), then the lead row (SKIP LOCKED, never wait)
  for v_try in 1..5 loop
    v_id := null;
    select cq.lead_id into v_id from public.calling_queue cq
     where cq.owner = v_me and cq.level = 0 and cq.callback_at <= v_now and cq.lease_owner is null
       and cq.lead_id <> all (v_skip)
     order by cq.rank desc limit 1
     for update skip locked;
    v_from := 'callback';
    if v_id is null then
      foreach v_lvl in array case when v_quota then array[4, 5, 1, 2, 3] else array[1, 2, 3, 4, 5] end loop
        select cq.lead_id into v_id from public.calling_queue cq
         where cq.owner = v_me and cq.level = v_lvl and cq.lease_owner is null
           and (cq.next_at is null or cq.next_at <= v_now) and cq.lead_id <> all (v_skip)
         order by cq.rank desc limit 1
         for update skip locked;
        if v_id is not null then v_from := 'own'; exit; end if;
        select cq.lead_id into v_id from public.calling_queue cq
         where cq.owner is null and cq.lease_owner is null and cq.level = v_lvl
           and (cq.next_at is null or cq.next_at <= v_now) and cq.lead_id <> all (v_skip)
         order by cq.rank desc limit 1
         for update skip locked;
        if v_id is not null then v_from := 'pool'; exit; end if;
      end loop;
    end if;
    exit when v_id is null;

    select * into v_lead from public.calling_leads where id = v_id for update skip locked;
    if found and not v_lead.is_trashed
       and ((v_from = 'pool' and v_lead.assigned_to is null) or (v_from <> 'pool' and v_lead.assigned_to = v_me)) then
      v_got := true;
      exit;
    end if;
    v_skip := v_skip || v_id;
  end loop;

  if not v_got then
    perform set_config('calling.quiet', '', true);
    return jsonb_build_object('ok', true, 'pending', false, 'lead', null, 'empty', true);
  end if;

  -- 5. claim (a pool lead becomes mine) + lease
  if v_from = 'pool' then
    update public.calling_leads
       set assigned_to = v_me, assigned_at = v_now, assigned_by = v_me,
           stage_at_assignment = public.calling__vsat_stage(linked_profile_id)
     where id = v_id;
  end if;
  update public.calling_queue set lease_owner = v_me, lease_until = v_now + make_interval(mins => s.lease_min)
   where lead_id = v_id
  returning * into q;
  insert into public.calling_lead_events (lead_id, actor, kind, after)
  values (v_id, v_me, 'claim', jsonb_build_object('from', v_from, 'level', q.level, 'lease_until', q.lease_until));

  perform set_config('calling.quiet', '', true);
  return jsonb_build_object('ok', true, 'pending', false, 'lead', public.calling__lead_card(v_id));
end; $fn$;
revoke all on function public.calling_next_lead(jsonb) from public, anon;
grant execute on function public.calling_next_lead(jsonb) to authenticated;

create or replace function public.calling_dispose(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  v_me uuid := auth.uid();
  v_now timestamptz := now();
  k text;
  v_id uuid;
  v_out text;
  v_reason text;
  v_cb timestamptz;
  v_note text;
  v_local time;
  s public.calling_settings;
  l public.calling_leads;
  q public.calling_queue;
  r public.calling_stage_rules;
  sl record;
  v_close text;
  v_hold text;
  v_next timestamptz;
  v_attempts int;
  v_status text;
  v_int text;
begin
  if not public.is_caller() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
  for k in select jsonb_object_keys(p) loop
    if k not in ('lead_id', 'outcome', 'reason', 'callback_at', 'note') then
      return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', k);
    end if;
  end loop;
  if not public.calling__flag_on('calling_next_lead') then return jsonb_build_object('ok', false, 'error', 'off'); end if;
  select * into s from public.calling_settings where id = 1;

  -- values
  v_id := case when jsonb_typeof(p->'lead_id') = 'string' then public.calling__uuid(p->>'lead_id') end;
  if v_id is null then return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'lead_id'); end if;
  v_out := case when jsonb_typeof(p->'outcome') = 'string' then p->>'outcome' end;
  if v_out is null or v_out not in ('connected', 'not_connected', 'wrong_number', 'interested', 'not_interested', 'callback', 'dnd') then
    return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'outcome');
  end if;
  if v_out = 'not_interested' then
    v_reason := case when jsonb_typeof(p->'reason') = 'string' then p->>'reason' end;
    if v_reason is null or v_reason not in ('fees', 'location', 'jee', 'parents', 'other') then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'reason');
    end if;
  elsif coalesce(jsonb_typeof(p->'reason'), 'null') <> 'null' then
    return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'reason');
  end if;
  if coalesce(jsonb_typeof(p->'callback_at'), 'null') <> 'null' then
    if v_out not in ('callback', 'interested') or jsonb_typeof(p->'callback_at') <> 'string' then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'callback_at');
    end if;
    begin
      v_cb := (p->>'callback_at')::timestamptz;
    exception when others then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'callback_at');
    end;
    if v_cb <= v_now then return jsonb_build_object('ok', false, 'error', 'callback_past'); end if;
    v_local := (v_cb at time zone 'Asia/Kolkata')::time;
    if not (v_local >= s.hours_start and v_local < s.hours_end) then
      return jsonb_build_object('ok', false, 'error', 'callback_outside_hours',
                                'hours_start', to_char(s.hours_start, 'HH24:MI'), 'hours_end', to_char(s.hours_end, 'HH24:MI'));
    end if;
  elsif v_out = 'callback' then
    return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'callback_at');
  end if;
  if coalesce(jsonb_typeof(p->'note'), 'null') <> 'null' then
    if jsonb_typeof(p->'note') <> 'string' or length(p->>'note') > 1000 then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'note');
    end if;
    v_note := nullif(btrim(p->>'note'), '');
  end if;

  -- the lead: lock order calling_leads → calling_queue
  select * into l from public.calling_leads where id = v_id for update;
  if not found or l.is_trashed then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if l.assigned_to is distinct from v_me then return jsonb_build_object('ok', false, 'error', 'not_your_lead'); end if;
  select * into q from public.calling_queue where lead_id = v_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_in_queue'); end if;
  if q.closed_by is not null then return jsonb_build_object('ok', false, 'error', 'closed'); end if;
  if v_cb is not null and q.callback_count >= 4 then return jsonb_build_object('ok', false, 'error', 'callback_limit'); end if;

  -- next level
  v_hold := q.hold; v_next := q.next_at; v_attempts := q.attempts; v_status := 'connected'; v_int := l.interested;
  case v_out
    when 'connected' then v_hold := null; v_attempts := 0; v_next := v_now + interval '24 hours';
    when 'not_connected' then
      v_status := 'not_connected'; v_attempts := q.attempts + 1;
      v_hold := case when v_attempts >= s.max_attempts then 'backlog' else 'retry' end;
      v_next := v_now + make_interval(mins => s.retry_gap_min);
    when 'wrong_number' then v_status := 'disconnected'; v_close := 'wrong_number';
    when 'interested' then
      v_int := 'yes'; v_hold := null; v_attempts := 0;
      v_next := case when v_cb is null then v_now + interval '24 hours' end;
    when 'not_interested' then v_int := 'no'; v_close := 'not_interested:' || v_reason;
    when 'callback' then v_hold := null; v_attempts := 0; v_next := null;
    when 'dnd' then v_status := 'blocked'; v_close := 'dnd';
  end case;
  if v_close is not null then v_hold := null; v_next := null; v_cb := null; end if;

  select * into r from public.calling_stage_rules where stage = q.stage;
  select * into sl from public.calling__slot(r.kind, coalesce(q.pipeline_status = 'on_hold', false), r.weight,
                                             q.stage_entered_at, q.arrived_at, v_now, v_close is not null, false,
                                             v_hold, v_cb, v_next, q.rank);

  update public.calling_queue
     set lease_owner = null, lease_until = null, hold = v_hold, next_at = v_next, attempts = v_attempts,
         callback_at = v_cb, callback_by = case when v_cb is not null then v_me end,
         callback_count = case when v_cb is not null then q.callback_count + 1 else 0 end,
         level = sl.level, rank = sl.rank,
         closed_reason = coalesce(v_close, closed_reason),
         closed_by = case when v_close is not null then 'caller' else closed_by end,
         closed_at = case when v_close is not null then v_now else closed_at end,
         changed_at = v_now
   where lead_id = v_id;

  update public.calling_leads
     set call_status = v_status, interested = v_int,
         disposition = v_out || coalesce(':' || v_reason, ''),
         remarks = coalesce(v_note, remarks),
         next_followup_at = coalesce(v_cb, next_followup_at)
   where id = v_id;

  insert into public.calling_lead_events (lead_id, actor, kind, before, after, note)
  values (v_id, v_me, 'disposition',
          jsonb_build_object('level', q.level, 'hold', q.hold, 'attempts', q.attempts, 'callback_at', q.callback_at),
          jsonb_build_object('outcome', v_out, 'reason', v_reason, 'level', sl.level, 'hold', v_hold,
                             'attempts', v_attempts, 'next_at', v_next, 'callback_at', v_cb),
          v_note);
  if v_cb is not null then
    insert into public.calling_lead_events (lead_id, actor, kind, after)
    values (v_id, v_me, 'callback_set', jsonb_build_object('callback_at', v_cb, 'count', q.callback_count + 1));
  end if;
  if v_close is not null then
    insert into public.calling_lead_events (lead_id, actor, kind, before, after)
    values (v_id, v_me, 'closed', jsonb_build_object('stage', q.stage),
            jsonb_build_object('stage', q.stage, 'closed_reason', v_close, 'closed_by', 'caller'));
  end if;

  return jsonb_build_object('ok', true, 'level', sl.level, 'next_at', v_next, 'callback_at', v_cb, 'closed', v_close is not null);
end; $fn$;
revoke all on function public.calling_dispose(jsonb) from public, anon;
grant execute on function public.calling_dispose(jsonb) to authenticated;

create or replace function public.calling_my_callbacks()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_grace int;
begin
  if not public.is_caller() then raise exception 'forbidden' using errcode = '42501'; end if;
  select callback_grace_min into v_grace from public.calling_settings where id = 1;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
             'lead_id', x.lead_id, 'name', x.name, 'phone', x.phone, 'stage', x.stage,
             'callback_at', x.callback_at, 'callback_count', x.callback_count,
             'due', x.callback_at <= now(), 'hand_back_at', x.callback_at + make_interval(mins => v_grace))
           order by x.callback_at), '[]'::jsonb)
      from (select q.lead_id, l.name, l.phone, q.stage, q.callback_at, q.callback_count
              from public.calling_queue q join public.calling_leads l on l.id = q.lead_id
             where q.owner = auth.uid() and q.level = 0 and not l.is_trashed
             order by q.callback_at limit 200) x);
end; $fn$;
revoke all on function public.calling_my_callbacks() from public, anon;
grant execute on function public.calling_my_callbacks() to authenticated;

create or replace function public.calling_alerts(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare k text; v_limit int := 50;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
  for k in select jsonb_object_keys(p) loop
    if k <> 'limit' then return jsonb_build_object('ok', false, 'error', 'unknown_key', 'key', k); end if;
  end loop;
  if p ? 'limit' then
    if jsonb_typeof(p->'limit') <> 'number' or (p->>'limit') !~ '^[0-9]{1,3}$' or (p->>'limit')::int not between 1 and 200 then
      return jsonb_build_object('ok', false, 'error', 'invalid_value', 'key', 'limit');
    end if;
    v_limit := (p->>'limit')::int;
  end if;
  return jsonb_build_object('ok', true, 'rows', (
    select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'at', x.created_at, 'kind', x.kind, 'lead_id', x.lead_id,
                                                 'lead_name', x.name, 'note', x.note, 'why', x.after->>'why')
                              order by x.created_at desc), '[]'::jsonb)
      from (select e.id, e.created_at, e.kind, e.lead_id, l.name, e.note, e.after
              from public.calling_lead_events e join public.calling_leads l on l.id = e.lead_id
             where e.alert order by e.created_at desc limit v_limit) x));
end; $fn$;
revoke all on function public.calling_alerts(jsonb) from public, anon;
grant execute on function public.calling_alerts(jsonb) to authenticated;

-- ── 6. the job: + c (leases) and d (callbacks); b keeps dispositions ──────────
create or replace function public.calling__tick()
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  v_now timestamptz := now();
  v_t0 timestamptz := clock_timestamp();
  v_linked int := 0; v_inserted int := 0; v_qnew int := 0; v_qchanged int := 0; v_events int := 0;
  v_leases int := 0; v_handed int := 0;
  v_errors text[] := '{}';
  v_grace int;
  v_ids uuid[];
begin
  if coalesce((select value from public.app_flags where key = 'calling_autofill'), 'off') <> 'on' then
    return jsonb_build_object('ok', true, 'skipped', 'flag_off');
  end if;
  if not pg_try_advisory_xact_lock(hashtext('public.calling__tick')) then
    return jsonb_build_object('ok', true, 'skipped', 'busy');
  end if;
  perform set_config('calling.quiet', 'on', true);

  -- a. sync ------------------------------------------------------------------
  begin
    -- a1. same phone already live in the pool → link
    with c as (select * from public.calling__sync_candidates()),
    t as (
      select c.vsat_lead_id, c.profile_id, c.created_at, l.id as cl_id, l.linked_profile_id
        from c join public.calling_leads l on l.phone10 = c.p10 and not l.is_trashed
    ),
    t1 as (  -- one VSAT lead per calling lead may fill an empty link: the oldest
      select distinct on (t.cl_id) t.cl_id, t.profile_id from t
       where t.linked_profile_id is null and t.profile_id is not null
       order by t.cl_id, t.created_at nulls last, t.vsat_lead_id
    ),
    up as (
      update public.calling_leads l set linked_profile_id = t1.profile_id
        from t1 where l.id = t1.cl_id and l.linked_profile_id is null
      returning l.id, l.linked_profile_id
    ),
    seen as (
      insert into public.calling_sync_seen (lead_id, calling_lead_id, action)
      select t.vsat_lead_id, t.cl_id, 'linked' from t
      on conflict (lead_id) do nothing
      returning lead_id, calling_lead_id
    ),
    ev as (
      insert into public.calling_lead_events (lead_id, kind, before, after)
      select s.calling_lead_id, 'sync_link',
             jsonb_build_object('linked_profile_id', t.linked_profile_id),
             jsonb_build_object('vsat_lead_id', s.lead_id, 'linked_profile_id', coalesce(up.linked_profile_id, t.linked_profile_id))
        from seen s join t on t.vsat_lead_id = s.lead_id
        left join up on up.id = s.calling_lead_id
      returning 1
    )
    select (select count(*) from seen), v_events + (select count(*) from ev) into v_linked, v_events;

    -- a2. new phone → insert (the oldest VSAT lead per phone)
    with c as (
      select * from public.calling__sync_candidates() c
       where not exists (select 1 from public.calling_leads l where l.phone10 = c.p10 and not l.is_trashed)
    ),
    pick as (
      select distinct on (c.p10) * from c order by c.p10, c.created_at nulls last, c.vsat_lead_id
    ),
    ins as (
      insert into public.calling_leads (name, phone, email, source, linked_profile_id)
      select pick.name, pick.phone, pick.email, 'inbound', pick.profile_id from pick
      on conflict (phone10) where not is_trashed do nothing
      returning id, phone10
    ),
    seen as (
      insert into public.calling_sync_seen (lead_id, calling_lead_id, action)
      select pick.vsat_lead_id, ins.id, 'inserted' from ins join pick on pick.p10 = ins.phone10
      on conflict (lead_id) do nothing
      returning lead_id, calling_lead_id
    ),
    ev as (
      insert into public.calling_lead_events (lead_id, kind, after)
      select s.calling_lead_id, 'sync_insert', jsonb_build_object('vsat_lead_id', s.lead_id, 'stage', pick.stage)
        from seen s join pick on pick.vsat_lead_id = s.lead_id
      returning 1
    )
    select (select count(*) from ins), v_events + (select count(*) from ev) into v_inserted, v_events;
  exception when others then
    v_errors := v_errors || 'sync';
    raise warning 'calling__tick sync: % (%)', sqlerrm, sqlstate;
  end;

  -- b. refresh ---------------------------------------------------------------
  begin
    with cl as (
      select l.id, l.is_trashed, l.linked_profile_id, l.created_at, l.assigned_to
        from public.calling_leads l
       where not l.is_trashed or exists (select 1 from public.calling_queue q where q.lead_id = l.id)
    ),
    st as (
      select distinct on (am.lead_id) am.lead_id, vp.stage, vp.status, coalesce(vp.stage_changed_at, vp.created_at) as entered
        from public.application_manager am
        join public.vsat_pipeline vp on vp.application_id = am.application_id
       where am.lead_id in (select cl.linked_profile_id from cl where cl.linked_profile_id is not null)
       order by am.lead_id, vp.created_at desc, vp.application_id desc
    ),
    base as (
      select cl.id as lead_id, cl.is_trashed, cl.assigned_to, (q.lead_id is not null) as has_q,
             q.stage as o_stage, q.pipeline_status as o_status, q.stage_entered_at as o_entered,
             q.closed_reason as o_reason, q.closed_by as o_by, q.closed_at as o_closed_at,
             q.owner as o_owner, q.hold as o_hold, q.next_at as o_next, coalesce(q.attempts, 0) as o_attempts,
             q.callback_at as o_cb, q.callback_by as o_cb_by, coalesce(q.callback_count, 0) as o_cb_n,
             q.lease_owner as o_lease, q.lease_until as o_lease_until, q.rank as o_rank,
             coalesce(q.arrived_at,
                      (select coalesce(lm.created_at, cl.created_at)
                         from public.calling_sync_seen s join public.lead_manager lm on lm.lead_id = s.lead_id
                        where s.calling_lead_id = cl.id and s.action = 'inserted' limit 1),
                      cl.created_at) as arrived,
             case when cl.linked_profile_id is null then 'not_registered' else coalesce(st.stage, 'no_application') end as n_stage,
             st.status as n_status, st.entered as p_entered
        from cl
        left join public.calling_queue q on q.lead_id = cl.id
        left join st on st.lead_id = cl.linked_profile_id
    ),
    b2 as (
      select b.*, r.kind, r.weight,
             (b.has_q and b.o_stage is distinct from b.n_stage) as n_moved,
             coalesce(b.p_entered,
                      case when b.has_q and b.o_stage is not distinct from b.n_stage then b.o_entered
                           when b.has_q then v_now
                           else b.arrived end) as n_entered,
             case when b.o_by in ('caller', 'admin') then b.o_by
                  when r.kind = 'closed' then 'stage' end as n_by,
             case when b.o_by in ('caller', 'admin') then b.o_reason
                  when r.kind = 'closed' then case b.n_stage when 'enrolled' then 'self_converted' else b.n_stage end end as n_reason
        from base b left join public.calling_stage_rules r on r.stage = b.n_stage
    ),
    b3 as (
      select b2.*,
             case when b2.n_by is not null then null
                  when b2.n_moved and b2.o_hold in ('retry', 'backlog') then null
                  else b2.o_hold end as n_hold,
             case when b2.n_by is not null or b2.n_moved then null else b2.o_next end as n_next,
             case when b2.n_moved then 0 else b2.o_attempts end as n_attempts,
             case when b2.n_by is not null then null else b2.o_cb end as n_cb,
             case when b2.n_by is not null then null else b2.o_cb_by end as n_cb_by,
             case when b2.n_by is not null then 0 else b2.o_cb_n end as n_cb_n,
             case when b2.n_by is not null or b2.is_trashed then null else b2.o_lease end as n_lease,
             case when b2.n_by is not null or b2.is_trashed then null else b2.o_lease_until end as n_lease_until
        from b2
    ),
    calc as (
      select b3.*,
             case when b3.n_by is null then null
                  when b3.n_by is not distinct from b3.o_by and b3.n_reason is not distinct from b3.o_reason then b3.o_closed_at
                  else v_now end as n_closed_at,
             sl.level as n_level, sl.rank as n_rank
        from b3
        cross join lateral public.calling__slot(b3.kind, coalesce(b3.n_status = 'on_hold', false), b3.weight,
                                                b3.n_entered, b3.arrived, v_now, b3.n_by is not null, b3.is_trashed,
                                                b3.n_hold, b3.n_cb, b3.n_next, b3.o_rank) sl
    ),
    ins as (
      insert into public.calling_queue (lead_id, stage, pipeline_status, stage_entered_at, arrived_at, level, rank,
                                        closed_reason, closed_by, closed_at, changed_at, owner)
      select c.lead_id, c.n_stage, c.n_status, c.n_entered, c.arrived, c.n_level, c.n_rank,
             c.n_reason, c.n_by, c.n_closed_at, v_now, c.assigned_to
        from calc c where not c.has_q
      on conflict (lead_id) do nothing
      returning lead_id
    ),
    upd as (
      update public.calling_queue q
         set stage = c.n_stage, pipeline_status = c.n_status, stage_entered_at = c.n_entered,
             level = c.n_level, rank = c.n_rank,
             closed_reason = c.n_reason, closed_by = c.n_by, closed_at = c.n_closed_at, changed_at = v_now,
             owner = c.assigned_to, hold = c.n_hold, next_at = c.n_next, attempts = c.n_attempts,
             callback_at = c.n_cb, callback_by = c.n_cb_by, callback_count = c.n_cb_n,
             lease_owner = c.n_lease, lease_until = c.n_lease_until
        from calc c
       where q.lead_id = c.lead_id and c.has_q
         and (q.stage, q.pipeline_status, q.stage_entered_at, q.level, q.rank, q.closed_reason, q.closed_by, q.closed_at,
              q.owner, q.hold, q.next_at, q.attempts, q.callback_at, q.callback_by, q.callback_count, q.lease_owner, q.lease_until)
             is distinct from
             (c.n_stage, c.n_status, c.n_entered, c.n_level, c.n_rank, c.n_reason, c.n_by, c.n_closed_at,
              c.assigned_to, c.n_hold, c.n_next, c.n_attempts, c.n_cb, c.n_cb_by, c.n_cb_n, c.n_lease, c.n_lease_until)
         -- a row a caller / admin / trigger changed after this run read it is left for the next run (no lost update)
         and (q.owner, q.hold, q.next_at, q.attempts, q.callback_at, q.callback_by, q.callback_count,
              q.lease_owner, q.lease_until, q.closed_by, q.closed_reason)
             is not distinct from
             (c.o_owner, c.o_hold, c.o_next, c.o_attempts, c.o_cb, c.o_cb_by, c.o_cb_n,
              c.o_lease, c.o_lease_until, c.o_by, c.o_reason)
      returning q.lead_id
    ),
    done as (
      select lead_id from ins union all select lead_id from upd
    ),
    ev as (
      insert into public.calling_lead_events (lead_id, kind, before, after)
      select c.lead_id, 'stage_change',
             jsonb_build_object('stage', c.o_stage, 'status', c.o_status),
             jsonb_build_object('stage', c.n_stage, 'status', c.n_status)
        from calc c
       where c.has_q and (c.o_stage is distinct from c.n_stage or c.o_status is distinct from c.n_status)
         and c.lead_id in (select lead_id from done)
      union all
      select c.lead_id, 'closed',
             jsonb_build_object('stage', c.o_stage, 'closed_reason', c.o_reason),
             jsonb_build_object('stage', c.n_stage, 'closed_reason', c.n_reason, 'closed_by', 'stage')
        from calc c
       where c.n_by = 'stage' and (c.o_by is distinct from 'stage' or c.o_reason is distinct from c.n_reason)
         and c.lead_id in (select lead_id from done)
      union all
      select c.lead_id, 'reopened',
             jsonb_build_object('closed_reason', c.o_reason),
             jsonb_build_object('stage', c.n_stage)
        from calc c
       where c.has_q and c.o_by = 'stage' and c.n_by is null
         and c.lead_id in (select lead_id from done)
      returning 1
    )
    select (select count(*) from ins), (select count(*) from upd), v_events + (select count(*) from ev)
      into v_qnew, v_qchanged, v_events;
  exception when others then
    v_errors := v_errors || 'refresh';
    raise warning 'calling__tick refresh: % (%)', sqlerrm, sqlstate;
  end;

  -- c. leases that ran out (the lead stays with its owner) ------------------------
  begin
    with old as (
      select q.lead_id, q.lease_owner, q.lease_until
        from public.calling_queue q
       where q.lease_until < v_now
       for update of q skip locked
    ),
    up as (
      update public.calling_queue q set lease_owner = null, lease_until = null
        from old where q.lead_id = old.lead_id
      returning q.lead_id
    ),
    ev as (
      insert into public.calling_lead_events (lead_id, actor, kind, before, after)
      select old.lead_id, (select au.id from auth.users au where au.id = old.lease_owner), 'lease_expired',
             jsonb_build_object('lease_owner', old.lease_owner, 'lease_until', old.lease_until),
             jsonb_build_object('why', 'expired')
        from old
      returning 1
    )
    select (select count(*) from up), v_events + (select count(*) from ev) into v_leases, v_events;
  exception when others then
    v_errors := v_errors || 'leases';
    raise warning 'calling__tick leases: % (%)', sqlerrm, sqlstate;
  end;

  -- d. callbacks past grace, or whose owner is gone → back to the pool, top of L1, admin alert --
  begin
    select callback_grace_min into v_grace from public.calling_settings where id = 1;
    with c as (
      select q.lead_id
        from public.calling_queue q
       where q.callback_at is not null and q.closed_by is null and q.level is not null
         and (q.callback_at + make_interval(mins => v_grace) < v_now
              or q.owner is null
              or not exists (select 1 from public.user_roles ur where ur.user_id = q.owner and ur.role::text = 'caller'))
       for update of q skip locked
    )
    select coalesce(array_agg(x.id), '{}') into v_ids
      from (select l.id from public.calling_leads l where l.id in (select c.lead_id from c)
               for update of l skip locked) x;

    if cardinality(v_ids) > 0 then
      insert into public.calling_lead_events (lead_id, kind, before, after, note, alert)
      select q.lead_id, 'reassign',
             jsonb_build_object('owner', q.owner, 'callback_at', q.callback_at, 'callback_by', q.callback_by),
             jsonb_build_object('owner', null, 'hold', 'priority',
                                'why', case when q.owner is null then 'no_owner'
                                            when not exists (select 1 from public.user_roles ur
                                                              where ur.user_id = q.owner and ur.role::text = 'caller') then 'owner_inactive'
                                            else 'grace' end),
             'callback promised by ' || coalesce(public.calling__user_name(q.callback_by), 'a caller') || ' at '
               || to_char(q.callback_at at time zone 'Asia/Kolkata', 'DD Mon HH24:MI') || ' IST',
             true
        from public.calling_queue q where q.lead_id = any (v_ids);

      update public.calling_leads
         set assigned_to = null, assigned_at = null, assigned_by = null, stage_at_assignment = null
       where id = any (v_ids) and assigned_to is not null;

      update public.calling_queue
         set callback_at = null, callback_by = null, callback_count = 0, hold = 'priority',
             next_at = case when callback_at > v_now then callback_at end,
             lease_owner = null, lease_until = null, owner = null,
             level = 1, rank = extract(epoch from v_now), changed_at = v_now
       where lead_id = any (v_ids);

      v_handed := cardinality(v_ids);
      v_events := v_events + v_handed;
    end if;
  exception when others then
    v_errors := v_errors || 'callbacks';
    raise warning 'calling__tick callbacks: % (%)', sqlerrm, sqlstate;
  end;

  perform set_config('calling.quiet', '', true);
  if v_inserted > 0 or v_handed > 0 then
    begin
      perform realtime.send(jsonb_build_object('at', extract(epoch from clock_timestamp())), 'change', 'calling_leads', true);
    exception when others then
      raise warning 'calling__tick broadcast: % (%)', sqlerrm, sqlstate;
    end;
  end if;

  return jsonb_build_object('ok', cardinality(v_errors) = 0, 'linked', v_linked, 'inserted', v_inserted,
                            'queue_new', v_qnew, 'queue_changed', v_qchanged, 'events', v_events,
                            'leases_expired', v_leases, 'callbacks_handed_back', v_handed,
                            'errors', to_jsonb(v_errors),
                            'ms', round((extract(epoch from clock_timestamp() - v_t0) * 1000)::numeric, 1));
end; $fn$;
revoke all on function public.calling__tick() from public, anon, authenticated;
