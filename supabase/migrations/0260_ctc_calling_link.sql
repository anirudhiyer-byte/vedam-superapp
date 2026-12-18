-- 0260 · Talk to your Counsellor, Phase 2: requests go to the Calling CRM — STAGING FIRST
--
-- What it does
--   1. A new request finds the student's calling lead (by login, then by phone) or creates one
--      (source 'inbound', utm_source 'talk_to_counsellor', NEVER utm_medium → nothing goes to Elevate), puts it at the
--      top of the calling queue (hold 'priority', level 1, oldest request first, above every other level-1 lead) and
--      writes the question on the lead card ("Talk to your Counsellor: …", event kind 'callback_requested').
--      A lead a caller/admin closed is opened again (the student asked for the call). A lead closed by its VSAT stage
--      (enrolled, offer lapsed, …) is NOT: calling__tick closes it again every run, so the request stays in the admin
--      list with calling_skip = 'stage_closed'. A lead with a callback time already promised keeps it.
--   2. A caller's outcome (calling_dispose → calling_lead_events 'disposition') updates the waiting request:
--      connected / interested / not_interested / callback → called · not_connected → no_answer (the usual retry rules
--      call again) · wrong_number / dnd → closed. calling_dispose itself is not changed.
--   3. An admin closing a request (Called / Close) takes the priority off the lead; re-opening puts it back.
--   4. ctc_admin_list also returns where each request stands in Calling.
--
-- Safety
--   • Linking never blocks the student: any error → request saved, calling_skip = 'error', a warning in the log.
--   • Private helpers (ctc__*) are not callable by browsers. The flags calling_autofill / calling_next_lead are NOT
--     touched: with them off the lead and its priority are ready, callers see it once the owner switches them on.
--   • No change to calling_dispose, calling__tick, calling_next_lead or the Elevate trigger.

-- ── 1. columns + event kind ───────────────────────────────────────────────────
alter table public.counsellor_requests
  add column if not exists calling_lead_id uuid references public.calling_leads (id) on delete set null,
  add column if not exists calling_skip text check (calling_skip in ('no_phone', 'stage_closed', 'error'));
create index if not exists counsellor_requests_calling_lead
  on public.counsellor_requests (calling_lead_id) where calling_lead_id is not null;

alter table public.calling_lead_events drop constraint calling_lead_events_kind_check;
alter table public.calling_lead_events add constraint calling_lead_events_kind_check check (kind = any (array[
  'sync_insert', 'sync_link', 'stage_change', 'closed', 'reopened', 'assign', 'reassign', 'claim', 'lease_expired',
  'disposition', 'callback_set', 'sla_reroute', 'callback_requested']));

-- ── 2. link one request to Calling (private) ──────────────────────────────────
-- Rank inside level 1 is "higher first" (calling_next_lead orders rank desc). 1e10 − epoch(asked) is above every
-- other level-1 rank (those are epoch seconds, ~1.8e9) and puts the oldest request first.
create or replace function public.ctc__link_calling(p_req uuid)
returns text language plpgsql volatile security definer set search_path to '' as $fn$
declare
  r public.counsellor_requests;
  v_phone text; v_p10 text; v_name text; v_email text;
  v_lead uuid; v_new boolean := false;
  q public.calling_queue;
  v_rank double precision;
  v_now timestamptz := now();
begin
  select * into r from public.counsellor_requests where id = p_req;
  if r.id is null or r.status not in ('open', 'no_answer') then return 'not_waiting'; end if;

  select nullif(btrim(lm.registered_mobile), ''), nullif(btrim(lm.registered_name), ''), nullif(btrim(lm.registered_email), '')
    into v_phone, v_name, v_email
    from public.lead_manager lm where lm.lead_id = r.user_id;
  select coalesce(v_phone, nullif(btrim(p.phone), '')), coalesce(v_name, nullif(btrim(p.full_name), '')),
         coalesce(v_email, nullif(btrim(p.email), ''))
    into v_phone, v_name, v_email
    from public.profiles p where p.id = r.user_id;
  v_p10 := public.phone10(v_phone);

  -- the student's live calling lead: by login first, then by phone
  select l.id into v_lead from public.calling_leads l
   where l.linked_profile_id = r.user_id and not l.is_trashed order by l.created_at limit 1;
  if v_lead is null and v_p10 ~ '^[0-9]{10}$' then
    select l.id into v_lead from public.calling_leads l where l.phone10 = v_p10 and not l.is_trashed;
  end if;
  if v_lead is null then
    if v_p10 is null or v_p10 !~ '^[0-9]{10}$' then
      update public.counsellor_requests set calling_skip = 'no_phone', updated_at = v_now where id = r.id;
      return 'no_phone';
    end if;
    insert into public.calling_leads (name, phone, email, source, linked_profile_id, utm_source)
    values (v_name, v_phone, v_email, 'inbound', r.user_id, 'talk_to_counsellor')
    on conflict (phone10) where not is_trashed do nothing
    returning id into v_lead;
    if v_lead is null then  -- someone else added this phone a moment ago
      select l.id into v_lead from public.calling_leads l where l.phone10 = v_p10 and not l.is_trashed;
    else
      v_new := true;
    end if;
  end if;
  -- lock order as calling_dispose: calling_leads → calling_queue
  perform 1 from public.calling_leads l where l.id = v_lead for update;
  update public.calling_leads set linked_profile_id = r.user_id where id = v_lead and linked_profile_id is null;

  v_rank := 1e10 - extract(epoch from r.created_at);
  select * into q from public.calling_queue where lead_id = v_lead for update;

  if q.lead_id is null then
    insert into public.calling_queue (lead_id, arrived_at, hold, level, rank, changed_at, owner)
    select v_lead, v_now, 'priority', 1, v_rank, v_now, l.assigned_to from public.calling_leads l where l.id = v_lead;
  elsif q.closed_by = 'stage' then
    update public.counsellor_requests set calling_lead_id = v_lead, calling_skip = 'stage_closed', updated_at = v_now
     where id = r.id;
    insert into public.calling_lead_events (lead_id, kind, after, note)
    values (v_lead, 'callback_requested', jsonb_build_object('request_id', r.id, 'source', r.source, 'queued', false),
            left('Talk to your Counsellor: ' || r.question, 1000));
    return 'stage_closed';
  elsif q.closed_by in ('caller', 'admin') then
    update public.calling_queue
       set closed_by = null, closed_reason = null, closed_at = null,
           hold = 'priority', next_at = null, level = 1, rank = v_rank, changed_at = v_now
     where lead_id = v_lead;
    insert into public.calling_lead_events (lead_id, kind, before, after)
    values (v_lead, 'reopened', jsonb_build_object('closed_reason', q.closed_reason, 'closed_by', q.closed_by),
            jsonb_build_object('why', 'callback_requested', 'request_id', r.id));
  elsif q.callback_at is not null then
    null;  -- a caller already promised a time (level 0, above everything): keep it
  else
    update public.calling_queue
       set hold = 'priority', next_at = null, level = 1, rank = greatest(coalesce(rank, 0), v_rank), changed_at = v_now
     where lead_id = v_lead and level is not null;
  end if;

  insert into public.calling_lead_events (lead_id, kind, after, note)
  values (v_lead, 'callback_requested',
          jsonb_build_object('request_id', r.id, 'source', r.source, 'queued', true, 'new_lead', v_new),
          left('Talk to your Counsellor: ' || r.question, 1000));
  update public.counsellor_requests set calling_lead_id = v_lead, calling_skip = null, updated_at = v_now where id = r.id;
  return case when v_new then 'created' else 'linked' end;
end $fn$;

-- take the priority off a lead when none of its requests is waiting any more (private)
create or replace function public.ctc__unprioritise(p_lead uuid)
returns void language plpgsql volatile security definer set search_path to '' as $fn$
declare q public.calling_queue; r public.calling_stage_rules; sl record;
begin
  if p_lead is null then return; end if;
  if exists (select 1 from public.counsellor_requests c
              where c.calling_lead_id = p_lead and c.status in ('open', 'no_answer')) then return; end if;
  perform 1 from public.calling_leads l where l.id = p_lead for update;
  select * into q from public.calling_queue where lead_id = p_lead for update;
  if q.lead_id is null or q.hold is distinct from 'priority' or q.closed_by is not null then return; end if;
  select * into r from public.calling_stage_rules where stage = q.stage;
  select * into sl from public.calling__slot(coalesce(r.kind, 'fresh'), coalesce(q.pipeline_status = 'on_hold', false),
                                             coalesce(r.weight, 0), q.stage_entered_at, q.arrived_at, now(), false, false,
                                             null, q.callback_at, q.next_at, null);
  update public.calling_queue set hold = null, level = sl.level, rank = sl.rank, changed_at = now() where lead_id = p_lead;
end $fn$;

revoke all on function public.ctc__link_calling(uuid) from public, anon, authenticated;
revoke all on function public.ctc__unprioritise(uuid) from public, anon, authenticated;

-- ── 3. triggers ───────────────────────────────────────────────────────────────
-- new request → Calling (never blocks the request)
create or replace function public.ctc__on_request_insert()
returns trigger language plpgsql security definer set search_path to '' as $fn$
begin
  begin
    perform public.ctc__link_calling(new.id);
  exception when others then
    raise warning 'ctc__link_calling % failed: % (%)', new.id, sqlerrm, sqlstate;
    update public.counsellor_requests set calling_skip = 'error' where id = new.id;
  end;
  return null;
end $fn$;
drop trigger if exists trg_ctc_request_calling on public.counsellor_requests;
create trigger trg_ctc_request_calling after insert on public.counsellor_requests
  for each row execute function public.ctc__on_request_insert();

-- status changed (admin or a call outcome) → priority off when resolved, back on when re-opened
create or replace function public.ctc__on_request_status()
returns trigger language plpgsql security definer set search_path to '' as $fn$
begin
  begin
    if new.status in ('called', 'closed') and old.status in ('open', 'no_answer') then
      perform public.ctc__unprioritise(new.calling_lead_id);
    elsif new.status in ('open', 'no_answer') and old.status in ('called', 'closed') then
      perform public.ctc__link_calling(new.id);
    end if;
  exception when others then
    raise warning 'ctc__on_request_status % failed: % (%)', new.id, sqlerrm, sqlstate;
  end;
  return null;
end $fn$;
drop trigger if exists trg_ctc_request_status on public.counsellor_requests;
create trigger trg_ctc_request_status after update of status on public.counsellor_requests
  for each row when (old.status is distinct from new.status) execute function public.ctc__on_request_status();

-- a caller's outcome → the waiting request
create or replace function public.ctc__on_disposition()
returns trigger language plpgsql security definer set search_path to '' as $fn$
declare v_out text := new.after->>'outcome'; v_to text; c record;
begin
  v_to := case
    when v_out in ('connected', 'interested', 'not_interested', 'callback') then 'called'
    when v_out = 'not_connected' then 'no_answer'
    when v_out in ('wrong_number', 'dnd') then 'closed' end;
  if v_to is null then return null; end if;
  begin
    for c in select id, status, user_id from public.counsellor_requests
              where calling_lead_id = new.lead_id and status in ('open', 'no_answer') for update loop
      if c.status = v_to then continue; end if;
      update public.counsellor_requests
         set status = v_to, updated_at = now(),
             closed_at = case when v_to in ('called', 'closed') then now() end,
             closed_by = case when v_to in ('called', 'closed') then new.actor end
       where id = c.id;
      insert into public.crm_activity_log (entity_type, entity_id, lead_id, action, label, from_value, to_value, actor, actor_id, path, metadata)
      values ('lead', c.id::text, c.user_id, 'callback_status', 'Talk to your Counsellor', c.status, v_to, 'caller', new.actor,
              '/caller', jsonb_build_object('outcome', v_out, 'calling_lead_id', new.lead_id));
    end loop;
  exception when others then
    raise warning 'ctc__on_disposition % failed: % (%)', new.lead_id, sqlerrm, sqlstate;
  end;
  return null;
end $fn$;
drop trigger if exists trg_ctc_disposition on public.calling_lead_events;
create trigger trg_ctc_disposition after insert on public.calling_lead_events
  for each row when (new.kind = 'disposition') execute function public.ctc__on_disposition();

revoke all on function public.ctc__on_request_insert() from public, anon, authenticated;
revoke all on function public.ctc__on_request_status() from public, anon, authenticated;
revoke all on function public.ctc__on_disposition() from public, anon, authenticated;

-- ── 4. admin list: + where the request stands in Calling ──────────────────────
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
             'lead_stage', lm.lead_stage,
             'calling', case
               when c.calling_lead_id is null then jsonb_build_object('linked', false, 'skip', c.calling_skip)
               else jsonb_build_object('linked', true, 'skip', c.calling_skip, 'level', cq.level, 'hold', cq.hold,
                                       'callback_at', cq.callback_at, 'closed_reason', cq.closed_reason,
                                       'caller', public.calling__user_name(cl.assigned_to),
                                       'last_outcome', cl.disposition, 'last_called_at', cl.last_called_at) end) as x
      from public.counsellor_requests c
      left join public.lead_manager lm on lm.lead_id = c.user_id
      left join public.profiles pr on pr.id = c.user_id
      left join public.profiles cb on cb.id = c.closed_by
      left join public.calling_leads cl on cl.id = c.calling_lead_id
      left join public.calling_queue cq on cq.lead_id = c.calling_lead_id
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
revoke all on function public.ctc_admin_list(jsonb) from public, anon;
grant execute on function public.ctc_admin_list(jsonb) to authenticated;

-- ── 5. requests already waiting → Calling ─────────────────────────────────────
do $$
declare r record;
begin
  for r in select id from public.counsellor_requests
            where status in ('open', 'no_answer') and calling_lead_id is null order by created_at loop
    begin
      perform public.ctc__link_calling(r.id);
    exception when others then
      raise warning 'backfill ctc__link_calling % failed: % (%)', r.id, sqlerrm, sqlstate;
    end;
  end loop;
end $$;
