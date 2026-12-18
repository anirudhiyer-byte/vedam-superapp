-- 0258 · Talk to your Counsellor (Phase 1, in-app MVP) — STAGING FIRST
--
-- A student asks a question and gets a call back. One small table + four SECURITY DEFINER functions.
-- Browsers never touch the table: RLS on, no policies, every read/write through the functions below.
--
--   ctc_my_request()            student: am I a lead? do I already have a request waiting?
--   ctc_request_callback(p)     student: save a question (auth.uid() only; must already be a lead)
--   ctc_admin_list(p)           admin:   the request list (+ counts) for Growth → Calling → Callback Requests
--   ctc_admin_set_status(p)     admin:   mark a request called / no answer / closed (or open again)
--
-- Rules
--   • Who asks comes only from the login (auth.uid()). Name, phone and email are read from lead_manager /
--     profiles at list time, never sent by the browser.
--   • One waiting request per student: status 'open' or 'no_answer' (a caller will try again). Enforced by a
--     partial unique index, so two tabs submitting together still make one row.
--   • At most 5 tries an hour per student (pp_rate_hit, private limiter from 0033).
--   • No link to the Calling CRM yet (Phase 2). No utm_medium is written anywhere here, so nothing goes to Elevate.

-- ── 1. table ──────────────────────────────────────────────────────────────────
create table if not exists public.counsellor_requests (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles (id) on delete cascade,
  question    text not null check (char_length(question) between 10 and 500),
  source      text not null default 'vedam_one' check (source in ('vedam_one', 'vedam_org')),
  status      text not null default 'open' check (status in ('open', 'no_answer', 'called', 'closed')),
  note        text check (note is null or char_length(note) <= 500),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  closed_at   timestamptz,
  closed_by   uuid
);

alter table public.counsellor_requests enable row level security;
revoke all on table public.counsellor_requests from public, anon, authenticated;

-- one waiting request per student (race-safe)
create unique index if not exists counsellor_requests_one_waiting
  on public.counsellor_requests (user_id) where status in ('open', 'no_answer');
-- admin list: newest first inside a status
create index if not exists counsellor_requests_status_created
  on public.counsellor_requests (status, created_at desc);
create index if not exists counsellor_requests_user_created
  on public.counsellor_requests (user_id, created_at desc);

comment on table public.counsellor_requests is
  'Talk to your Counsellor (0258): call-back requests. RLS on, no policies; use the ctc_* functions.';

-- ── 2. student: my state ──────────────────────────────────────────────────────
create or replace function public.ctc_my_request()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_lead boolean; r record;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  v_lead := exists (select 1 from public.lead_manager lm where lm.lead_id = v_uid);
  select c.id, c.created_at into r
    from public.counsellor_requests c
   where c.user_id = v_uid and c.status in ('open', 'no_answer')
   limit 1;
  return jsonb_build_object(
    'ok', true, 'code', 'OK', 'is_lead', v_lead,
    'waiting', case when r.id is null then null
                    else jsonb_build_object('id', r.id, 'created_at', r.created_at) end);
end $fn$;

-- ── 3. student: ask for a call back ───────────────────────────────────────────
create or replace function public.ctc_request_callback(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_uid uuid := auth.uid();
  v_q text; v_src text; v_id uuid; v_at timestamptz;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;

  -- request shape: only "question" (string) and optional "source" (string); anything else is refused
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key not in ('question', 'source'))
     or jsonb_typeof(p->'question') is distinct from 'string'
     or coalesce(jsonb_typeof(p->'source'), 'string') <> 'string' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  -- plain text: control characters out, runs of spaces/new lines kept short, trimmed
  v_q := btrim(regexp_replace(regexp_replace(p->>'question', '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '', 'g'),
                              '\n{3,}', E'\n\n', 'g'));
  if char_length(v_q) < 10 or char_length(v_q) > 500 then
    return jsonb_build_object('ok', false, 'code', 'QUESTION_LENGTH');
  end if;
  v_src := coalesce(p->>'source', 'vedam_one');
  if v_src not in ('vedam_one', 'vedam_org') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  if not public.pp_rate_hit('ctc:' || v_uid::text, 5, 3600) then
    return jsonb_build_object('ok', false, 'code', 'RATE_LIMITED');
  end if;

  if not exists (select 1 from public.lead_manager lm where lm.lead_id = v_uid) then
    return jsonb_build_object('ok', false, 'code', 'NOT_A_LEAD');
  end if;

  select c.id, c.created_at into v_id, v_at
    from public.counsellor_requests c
   where c.user_id = v_uid and c.status in ('open', 'no_answer') limit 1;
  if v_id is not null then
    return jsonb_build_object('ok', false, 'code', 'ALREADY_WAITING', 'id', v_id, 'created_at', v_at);
  end if;

  begin
    insert into public.counsellor_requests (user_id, question, source)
    values (v_uid, v_q, v_src)
    returning id, created_at into v_id, v_at;
  exception when unique_violation then
    -- a second tab won the race
    select c.id, c.created_at into v_id, v_at
      from public.counsellor_requests c
     where c.user_id = v_uid and c.status in ('open', 'no_answer') limit 1;
    return jsonb_build_object('ok', false, 'code', 'ALREADY_WAITING', 'id', v_id, 'created_at', v_at);
  end;

  insert into public.crm_activity_log (entity_type, entity_id, lead_id, action, label, actor, actor_id, path, metadata)
  values ('lead', v_id::text, v_uid, 'callback_requested', 'Talk to your Counsellor', 'applicant', v_uid,
          '/talk-to-counsellor', jsonb_build_object('source', v_src));

  return jsonb_build_object('ok', true, 'code', 'OK', 'id', v_id, 'created_at', v_at);
end $fn$;

-- ── 4. admin: list ────────────────────────────────────────────────────────────
-- p: { "status": "waiting" | "open" | "no_answer" | "called" | "closed" | "all" (default "waiting"),
--      "limit": 1..2000 (default 500) }
create or replace function public.ctc_admin_list(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_status text; v_limit int; v_rows jsonb; v_counts jsonb;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if not public.is_admin() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;

  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key not in ('status', 'limit'))
     or coalesce(jsonb_typeof(p->'status'), 'string') <> 'string'
     or coalesce(jsonb_typeof(p->'limit'), 'number') <> 'number' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_status := coalesce(p->>'status', 'waiting');
  if v_status not in ('waiting', 'open', 'no_answer', 'called', 'closed', 'all') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  if p ? 'limit' and (p->>'limit') !~ '^[0-9]{1,4}$' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_limit := least(greatest(coalesce((p->>'limit')::int, 500), 1), 2000);

  select coalesce(jsonb_agg(t.x order by t.at desc, t.id), '[]'::jsonb) into v_rows
  from (
    select c.created_at as at, c.id, jsonb_build_object(
             'id', c.id, 'created_at', c.created_at, 'updated_at', c.updated_at, 'status', c.status,
             'source', c.source, 'question', c.question, 'note', c.note, 'closed_at', c.closed_at,
             'closed_by', cb.email,
             'name', coalesce(nullif(lm.registered_name, ''), pr.full_name),
             'phone', coalesce(nullif(lm.registered_mobile, ''), pr.phone),
             'email', coalesce(nullif(lm.registered_email, ''), pr.email),
             'lead_stage', lm.lead_stage) as x
      from public.counsellor_requests c
      left join public.lead_manager lm on lm.lead_id = c.user_id
      left join public.profiles pr on pr.id = c.user_id
      left join public.profiles cb on cb.id = c.closed_by
     where case v_status when 'all' then true
                         when 'waiting' then c.status in ('open', 'no_answer')
                         else c.status = v_status end
     order by c.created_at desc
     limit v_limit
  ) t;

  select jsonb_build_object(
           'open', count(*) filter (where status = 'open'),
           'no_answer', count(*) filter (where status = 'no_answer'),
           'called', count(*) filter (where status = 'called'),
           'closed', count(*) filter (where status = 'closed'),
           'all', count(*))
    into v_counts from public.counsellor_requests;

  return jsonb_build_object('ok', true, 'code', 'OK', 'rows', v_rows, 'counts', v_counts);
end $fn$;

-- ── 5. admin: set the outcome ─────────────────────────────────────────────────
-- p: { "id": uuid, "status": "open" | "no_answer" | "called" | "closed", "note"?: text (≤ 500) }
create or replace function public.ctc_admin_set_status(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_id uuid; v_status text; v_note text; v_old text; v_lead uuid;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if not public.is_admin() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;

  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key not in ('id', 'status', 'note'))
     or jsonb_typeof(p->'id') is distinct from 'string'
     or jsonb_typeof(p->'status') is distinct from 'string'
     or coalesce(jsonb_typeof(p->'note'), 'string') not in ('string', 'null')
     or (p->>'id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
     or (p->>'status') not in ('open', 'no_answer', 'called', 'closed') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_id := (p->>'id')::uuid;
  v_status := p->>'status';
  v_note := nullif(btrim(p->>'note'), '');
  if v_note is not null and char_length(v_note) > 500 then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  select c.status, c.user_id into v_old, v_lead from public.counsellor_requests c where c.id = v_id for update;
  if v_old is null then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;

  begin
    update public.counsellor_requests c
       set status = v_status,
           note = case when p ? 'note' then v_note else c.note end,
           updated_at = now(),
           closed_at = case when v_status in ('called', 'closed') then now() else null end,
           closed_by = case when v_status in ('called', 'closed') then v_uid else null end
     where c.id = v_id;
  exception when unique_violation then
    -- re-opening while the student already has another request waiting
    return jsonb_build_object('ok', false, 'code', 'ALREADY_WAITING');
  end;

  insert into public.crm_activity_log (entity_type, entity_id, lead_id, action, label, from_value, to_value, actor, actor_id, path)
  values ('lead', v_id::text, v_lead, 'callback_status', 'Talk to your Counsellor', v_old, v_status, 'admin', v_uid,
          '/admin/vsat#calling-callbacks');

  return jsonb_build_object('ok', true, 'code', 'OK', 'id', v_id, 'status', v_status);
end $fn$;

-- ── 6. grants ─────────────────────────────────────────────────────────────────
revoke all on function public.ctc_my_request() from public, anon;
revoke all on function public.ctc_request_callback(jsonb) from public, anon;
revoke all on function public.ctc_admin_list(jsonb) from public, anon;
revoke all on function public.ctc_admin_set_status(jsonb) from public, anon;
grant execute on function public.ctc_my_request() to authenticated;
grant execute on function public.ctc_request_callback(jsonb) to authenticated;
grant execute on function public.ctc_admin_list(jsonb) to authenticated;
grant execute on function public.ctc_admin_set_status(jsonb) to authenticated;
