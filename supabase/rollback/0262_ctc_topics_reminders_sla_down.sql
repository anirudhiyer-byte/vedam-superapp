-- Rollback of 0262_ctc_topics_reminders_sla.sql (topics, 24-hour reminders/alerts, admin stats). STAGING FIRST.
-- Deploy order when rolling back: the web app first (it sends "topic", calls ctc_send_reminder / ctc_admin_stats), then this.
--
-- Data notes
--   • calling_lead_events of kind 'callback_reminder' / 'callback_overdue' are DELETED (the 0260 kind check does not allow them).
--   • counsellor_requests keeps every request; the columns topic, reminders, last_reminder_at, sla_alerted_at go.
--     crm_activity_log rows ('callback_reminder', 'callback_overdue') stay: they are history.

select cron.unschedule('ctc-sla-sweep') where exists (select 1 from cron.job where jobname = 'ctc-sla-sweep');
drop function if exists public.ctc__sla_sweep();
drop function if exists public.ctc_admin_stats(jsonb);
drop function if exists public.ctc_send_reminder(jsonb);

-- ctc_request_callback exactly as in 0258_talk_to_counsellor.sql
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

-- ctc_my_request exactly as in 0258_talk_to_counsellor.sql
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

-- ctc__link_calling exactly as in 0260_ctc_calling_link.sql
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

-- ctc_admin_list exactly as in 0260_ctc_calling_link.sql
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

drop function if exists public.ctc__topic_label(text);

revoke all on function public.ctc_request_callback(jsonb) from public, anon;
revoke all on function public.ctc_my_request() from public, anon;
revoke all on function public.ctc_admin_list(jsonb) from public, anon;
revoke all on function public.ctc__link_calling(uuid) from public, anon, authenticated;
grant execute on function public.ctc_request_callback(jsonb) to authenticated;
grant execute on function public.ctc_my_request() to authenticated;
grant execute on function public.ctc_admin_list(jsonb) to authenticated;

delete from public.calling_lead_events where kind in ('callback_reminder', 'callback_overdue');
alter table public.calling_lead_events drop constraint calling_lead_events_kind_check;
alter table public.calling_lead_events add constraint calling_lead_events_kind_check check (kind = any (array[
  'sync_insert', 'sync_link', 'stage_change', 'closed', 'reopened', 'assign', 'reassign', 'claim', 'lease_expired',
  'disposition', 'callback_set', 'sla_reroute', 'callback_requested']));

drop index if exists public.counsellor_requests_waiting_since;
alter table public.counsellor_requests
  drop column if exists sla_alerted_at, drop column if exists last_reminder_at,
  drop column if exists reminders, drop column if exists topic;
