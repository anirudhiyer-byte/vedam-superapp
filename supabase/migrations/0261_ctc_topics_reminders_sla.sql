-- 0261 · Talk to your Counsellor: topics, 24-hour reminders/alerts, admin stats — STAGING FIRST
--
--   • topic on a request: fees | scholarship | vsat_exam | campus | other (owner's decision 5). Optional in the
--     database (older pages send none); the form asks for it. Shown on the lead card note.
--   • 24-hour rule (owner, 18 Dec): a request waiting 24 h (since it was sent or since the student's last reminder)
--       – student: may send a reminder (ctc_send_reminder), again every 24 h; the reminder stays on the SAME request
--         (so "called back within 24 h" stays honest), goes on the lead card as an alert and puts the lead back on top;
--       – counsellors: ctc__sla_sweep (pg_cron every 15 min) raises one alert per 24-hour window in the Calling alerts
--         panel (event 'callback_overdue', alert = true).
--   • ctc_my_request also returns the calling hours (calling_settings), for the "we call between 9 am and 9 pm" line.
--   • ctc_admin_list: oldest first for waiting lists, overdue flag + count, topic, reminders.
--   • ctc_admin_stats: the four success numbers of the review doc.

-- ── 1. columns, index, event kinds ────────────────────────────────────────────
alter table public.counsellor_requests
  add column if not exists topic text check (topic in ('fees', 'scholarship', 'vsat_exam', 'campus', 'other')),
  add column if not exists reminders int not null default 0 check (reminders >= 0),
  add column if not exists last_reminder_at timestamptz,
  add column if not exists sla_alerted_at timestamptz;
create index if not exists counsellor_requests_waiting_since
  on public.counsellor_requests ((coalesce(last_reminder_at, created_at))) where status in ('open', 'no_answer');

alter table public.calling_lead_events drop constraint calling_lead_events_kind_check;
alter table public.calling_lead_events add constraint calling_lead_events_kind_check check (kind = any (array[
  'sync_insert', 'sync_link', 'stage_change', 'closed', 'reopened', 'assign', 'reassign', 'claim', 'lease_expired',
  'disposition', 'callback_set', 'sla_reroute', 'callback_requested', 'callback_reminder', 'callback_overdue']));

-- topic label for notes (private, immutable)
create or replace function public.ctc__topic_label(p text)
returns text language sql immutable set search_path to '' as $fn$
  select case p when 'fees' then 'Fees' when 'scholarship' then 'Scholarship' when 'vsat_exam' then 'VSAT exam'
                when 'campus' then 'Campus' when 'other' then 'Other' end;
$fn$;
revoke all on function public.ctc__topic_label(text) from public, anon, authenticated;

-- ── 2. ask: + topic ───────────────────────────────────────────────────────────
create or replace function public.ctc_request_callback(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_uid uuid := auth.uid();
  v_q text; v_src text; v_topic text; v_id uuid; v_at timestamptz;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;

  -- request shape: "question" (string), optional "source" and "topic" (strings); anything else is refused
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key not in ('question', 'source', 'topic'))
     or jsonb_typeof(p->'question') is distinct from 'string'
     or coalesce(jsonb_typeof(p->'source'), 'string') <> 'string'
     or coalesce(jsonb_typeof(p->'topic'), 'string') <> 'string' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  v_q := btrim(regexp_replace(regexp_replace(p->>'question', '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '', 'g'),
                              '\n{3,}', E'\n\n', 'g'));
  if char_length(v_q) < 10 or char_length(v_q) > 500 then
    return jsonb_build_object('ok', false, 'code', 'QUESTION_LENGTH');
  end if;
  v_src := coalesce(p->>'source', 'vedam_one');
  if v_src not in ('vedam_one', 'vedam_org') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_topic := p->>'topic';
  if v_topic is not null and v_topic not in ('fees', 'scholarship', 'vsat_exam', 'campus', 'other') then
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
    insert into public.counsellor_requests (user_id, question, source, topic)
    values (v_uid, v_q, v_src, v_topic)
    returning id, created_at into v_id, v_at;
  exception when unique_violation then
    select c.id, c.created_at into v_id, v_at
      from public.counsellor_requests c
     where c.user_id = v_uid and c.status in ('open', 'no_answer') limit 1;
    return jsonb_build_object('ok', false, 'code', 'ALREADY_WAITING', 'id', v_id, 'created_at', v_at);
  end;

  insert into public.crm_activity_log (entity_type, entity_id, lead_id, action, label, actor, actor_id, path, metadata)
  values ('lead', v_id::text, v_uid, 'callback_requested', 'Talk to your Counsellor', 'applicant', v_uid,
          '/talk-to-counsellor', jsonb_build_object('source', v_src, 'topic', v_topic));

  return jsonb_build_object('ok', true, 'code', 'OK', 'id', v_id, 'created_at', v_at);
end $fn$;

-- ── 3. my state: + reminder window + calling hours ────────────────────────────
create or replace function public.ctc_my_request()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_lead boolean; r record; s record;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  v_lead := exists (select 1 from public.lead_manager lm where lm.lead_id = v_uid);
  select c.id, c.created_at, c.reminders, c.last_reminder_at into r
    from public.counsellor_requests c
   where c.user_id = v_uid and c.status in ('open', 'no_answer')
   limit 1;
  select to_char(cs.hours_start, 'HH24:MI') as hs, to_char(cs.hours_end, 'HH24:MI') as he into s
    from public.calling_settings cs where cs.id = 1;
  return jsonb_build_object(
    'ok', true, 'code', 'OK', 'is_lead', v_lead,
    'hours', jsonb_build_object('start', coalesce(s.hs, '09:00'), 'end', coalesce(s.he, '21:00')),
    'waiting', case when r.id is null then null
                    else jsonb_build_object('id', r.id, 'created_at', r.created_at, 'reminders', r.reminders,
                                            'reminder_at', coalesce(r.last_reminder_at, r.created_at) + interval '24 hours') end);
end $fn$;

-- ── 4. reminder after 24 hours (student) ──────────────────────────────────────
-- p: { "message": text 10..500 }
create or replace function public.ctc_send_reminder(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_uid uuid := auth.uid(); v_msg text; c public.counsellor_requests; v_next timestamptz; v_now timestamptz := now();
  q public.calling_queue;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key <> 'message')
     or jsonb_typeof(p->'message') is distinct from 'string' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_msg := btrim(regexp_replace(regexp_replace(p->>'message', '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '', 'g'),
                                '\n{3,}', E'\n\n', 'g'));
  if char_length(v_msg) < 10 or char_length(v_msg) > 500 then
    return jsonb_build_object('ok', false, 'code', 'QUESTION_LENGTH');
  end if;
  if not public.pp_rate_hit('ctc:' || v_uid::text, 5, 3600) then
    return jsonb_build_object('ok', false, 'code', 'RATE_LIMITED');
  end if;

  select * into c from public.counsellor_requests
   where user_id = v_uid and status in ('open', 'no_answer') limit 1 for update;
  if c.id is null then return jsonb_build_object('ok', false, 'code', 'NOT_WAITING'); end if;
  v_next := coalesce(c.last_reminder_at, c.created_at) + interval '24 hours';
  if v_now < v_next then
    return jsonb_build_object('ok', false, 'code', 'TOO_SOON', 'reminder_at', v_next);
  end if;

  update public.counsellor_requests
     set reminders = reminders + 1, last_reminder_at = v_now, sla_alerted_at = null, updated_at = v_now
   where id = c.id;

  insert into public.crm_activity_log (entity_type, entity_id, lead_id, action, label, actor, actor_id, path, metadata)
  values ('lead', c.id::text, v_uid, 'callback_reminder', 'Talk to your Counsellor', 'applicant', v_uid,
          '/talk-to-counsellor', jsonb_build_object('reminder', c.reminders + 1));

  -- Calling: alert on the lead card + back on top (not linked yet → link now)
  begin
    if c.calling_lead_id is null then
      perform public.ctc__link_calling(c.id);
      select calling_lead_id into c.calling_lead_id from public.counsellor_requests where id = c.id;
    else
      perform 1 from public.calling_leads l where l.id = c.calling_lead_id for update;
      select * into q from public.calling_queue where lead_id = c.calling_lead_id for update;
      if q.lead_id is not null and q.closed_by is null and q.callback_at is null and q.level is not null then
        update public.calling_queue
           set hold = 'priority', next_at = null, level = 1,
               rank = greatest(coalesce(rank, 0), 1e10 - extract(epoch from c.created_at)), changed_at = v_now
         where lead_id = c.calling_lead_id;
      end if;
    end if;
    if c.calling_lead_id is not null then
      insert into public.calling_lead_events (lead_id, kind, after, note, alert)
      values (c.calling_lead_id, 'callback_reminder', jsonb_build_object('request_id', c.id, 'reminder', c.reminders + 1),
              left('Talk to your Counsellor · reminder after 24 h: ' || v_msg, 1000), true);
    end if;
  exception when others then
    raise warning 'ctc_send_reminder calling % failed: % (%)', c.id, sqlerrm, sqlstate;
  end;

  return jsonb_build_object('ok', true, 'code', 'OK', 'reminders', c.reminders + 1,
                            'reminder_at', v_now + interval '24 hours');
end $fn$;

-- ── 5. link to Calling: topic in the lead card note ───────────────────────────
create or replace function public.ctc__link_calling(p_req uuid)
returns text language plpgsql volatile security definer set search_path to '' as $fn$
declare
  r public.counsellor_requests;
  v_phone text; v_p10 text; v_name text; v_email text;
  v_lead uuid; v_new boolean := false;
  q public.calling_queue;
  v_rank double precision;
  v_now timestamptz := now();
  v_note text;
begin
  select * into r from public.counsellor_requests where id = p_req;
  if r.id is null or r.status not in ('open', 'no_answer') then return 'not_waiting'; end if;
  v_note := left('Talk to your Counsellor' || coalesce(' (' || public.ctc__topic_label(r.topic) || ')', '') || ': ' || r.question, 1000);

  select nullif(btrim(lm.registered_mobile), ''), nullif(btrim(lm.registered_name), ''), nullif(btrim(lm.registered_email), '')
    into v_phone, v_name, v_email
    from public.lead_manager lm where lm.lead_id = r.user_id;
  select coalesce(v_phone, nullif(btrim(p.phone), '')), coalesce(v_name, nullif(btrim(p.full_name), '')),
         coalesce(v_email, nullif(btrim(p.email), ''))
    into v_phone, v_name, v_email
    from public.profiles p where p.id = r.user_id;
  v_p10 := public.phone10(v_phone);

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
    if v_lead is null then
      select l.id into v_lead from public.calling_leads l where l.phone10 = v_p10 and not l.is_trashed;
    else
      v_new := true;
    end if;
  end if;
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
    values (v_lead, 'callback_requested', jsonb_build_object('request_id', r.id, 'source', r.source, 'topic', r.topic, 'queued', false),
            v_note);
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
    null;
  else
    update public.calling_queue
       set hold = 'priority', next_at = null, level = 1, rank = greatest(coalesce(rank, 0), v_rank), changed_at = v_now
     where lead_id = v_lead and level is not null;
  end if;

  insert into public.calling_lead_events (lead_id, kind, after, note)
  values (v_lead, 'callback_requested',
          jsonb_build_object('request_id', r.id, 'source', r.source, 'topic', r.topic, 'queued', true, 'new_lead', v_new),
          v_note);
  update public.counsellor_requests set calling_lead_id = v_lead, calling_skip = null, updated_at = v_now where id = r.id;
  return case when v_new then 'created' else 'linked' end;
end $fn$;
revoke all on function public.ctc__link_calling(uuid) from public, anon, authenticated;

-- ── 6. counsellors: one alert per 24-hour window (pg_cron) ─────────────────────
create or replace function public.ctc__sla_sweep()
returns int language plpgsql volatile security definer set search_path to '' as $fn$
declare c record; v_n int := 0; v_now timestamptz := now();
begin
  for c in
    select r.id, r.user_id, r.calling_lead_id, r.question, r.topic, r.reminders,
           coalesce(r.last_reminder_at, r.created_at) as since
      from public.counsellor_requests r
     where r.status in ('open', 'no_answer') and r.sla_alerted_at is null
       and coalesce(r.last_reminder_at, r.created_at) <= v_now - interval '24 hours'
     order by coalesce(r.last_reminder_at, r.created_at)
     for update skip locked
  loop
    update public.counsellor_requests set sla_alerted_at = v_now where id = c.id;
    insert into public.crm_activity_log (entity_type, entity_id, lead_id, action, label, actor, path, metadata)
    values ('lead', c.id::text, c.user_id, 'callback_overdue', 'Talk to your Counsellor', 'system', '/talk-to-counsellor',
            jsonb_build_object('waiting_since', c.since, 'reminders', c.reminders));
    if c.calling_lead_id is not null then
      insert into public.calling_lead_events (lead_id, kind, after, note, alert)
      values (c.calling_lead_id, 'callback_overdue', jsonb_build_object('request_id', c.id, 'why', 'waiting_24h'),
              left('Talk to your Counsellor' || coalesce(' (' || public.ctc__topic_label(c.topic) || ')', '')
                   || ': waiting over 24 hours, no call yet — ' || c.question, 1000), true);
    end if;
    v_n := v_n + 1;
  end loop;
  return v_n;
end $fn$;
revoke all on function public.ctc__sla_sweep() from public, anon, authenticated;

select cron.unschedule('ctc-sla-sweep') where exists (select 1 from cron.job where jobname = 'ctc-sla-sweep');
select cron.schedule('ctc-sla-sweep', '*/15 * * * *', 'select public.ctc__sla_sweep()');

-- ── 7. admin list: oldest first while waiting, overdue, topic, reminders ──────
create or replace function public.ctc_admin_list(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_status text; v_limit int; v_rows jsonb; v_counts jsonb; v_asc boolean; v_now timestamptz := now();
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
  v_asc := v_status in ('waiting', 'open', 'no_answer');  -- the oldest waiting student first

  select coalesce(jsonb_agg(t.x order by case when v_asc then t.at end asc, case when not v_asc then t.at end desc, t.id), '[]'::jsonb)
    into v_rows
  from (
    select c.created_at as at, c.id, jsonb_build_object(
             'id', c.id, 'created_at', c.created_at, 'updated_at', c.updated_at, 'status', c.status,
             'source', c.source, 'question', c.question, 'note', c.note, 'closed_at', c.closed_at,
             'closed_by', cb.email, 'topic', c.topic, 'reminders', c.reminders, 'last_reminder_at', c.last_reminder_at,
             'overdue', c.status in ('open', 'no_answer') and coalesce(c.last_reminder_at, c.created_at) <= v_now - interval '24 hours',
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
     order by case when v_asc then c.created_at end asc, case when not v_asc then c.created_at end desc
     limit v_limit
  ) t;

  select jsonb_build_object(
           'open', count(*) filter (where status = 'open'),
           'no_answer', count(*) filter (where status = 'no_answer'),
           'called', count(*) filter (where status = 'called'),
           'closed', count(*) filter (where status = 'closed'),
           'overdue', count(*) filter (where status in ('open', 'no_answer')
                                         and coalesce(last_reminder_at, created_at) <= v_now - interval '24 hours'),
           'all', count(*))
    into v_counts from public.counsellor_requests;

  return jsonb_build_object('ok', true, 'code', 'OK', 'rows', v_rows, 'counts', v_counts);
end $fn$;

-- ── 8. admin stats: the review doc's four numbers ─────────────────────────────
-- p: { "days": 7 | 14 | 30 (default 7) }. Days are IST calendar days, today included.
create or replace function public.ctc_admin_stats(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_days int; v_from timestamptz; v_now timestamptz := now(); v_out jsonb;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if not public.is_admin() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' or exists (select 1 from jsonb_each(p) e where e.key <> 'days')
     or (p ? 'days' and (jsonb_typeof(p->'days') <> 'number' or (p->>'days') not in ('7', '14', '30'))) then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_days := coalesce((p->>'days')::int, 7);
  v_from := ((v_now at time zone 'Asia/Kolkata')::date - (v_days - 1))::timestamp at time zone 'Asia/Kolkata';

  with r as (select * from public.counsellor_requests where created_at >= v_from),
  per_day as (
    select d::date as day, (select count(*) from r where (r.created_at at time zone 'Asia/Kolkata')::date = d::date) as n
      from generate_series(v_from at time zone 'Asia/Kolkata', v_now at time zone 'Asia/Kolkata', interval '1 day') d
  ),
  sla as (
    -- counted once a request is 24 h old or already called back
    select count(*) filter (where status = 'called' and closed_at <= created_at + interval '24 hours') as hit,
           count(*) as base
      from r where created_at <= v_now - interval '24 hours' or (status = 'called' and closed_at <= created_at + interval '24 hours')
  ),
  first_ask as (select user_id, min(created_at) as at from r group by user_id)
  select jsonb_build_object(
    'ok', true, 'code', 'OK', 'days', v_days, 'from', v_from,
    'requests', (select count(*) from r),
    'per_day', (select coalesce(jsonb_agg(jsonb_build_object('day', day, 'n', n) order by day), '[]'::jsonb) from per_day),
    'called_24h', (select hit from sla), 'called_24h_base', (select base from sla),
    'new_leads', (select count(*) from public.lead_manager lm
                   where lower(coalesce(lm.lead_source, '')) = 'talk_to_counsellor' and lm.created_at >= v_from),
    'to_application', (select count(*) from first_ask f
                        where exists (select 1 from public.application_manager am
                                       where am.lead_id = f.user_id and am.created_at >= f.at)),
    'students', (select count(*) from first_ask))
  into v_out;
  return v_out;
end $fn$;

-- ── 9. grants ─────────────────────────────────────────────────────────────────
revoke all on function public.ctc_request_callback(jsonb) from public, anon;
revoke all on function public.ctc_my_request() from public, anon;
revoke all on function public.ctc_send_reminder(jsonb) from public, anon;
revoke all on function public.ctc_admin_list(jsonb) from public, anon;
revoke all on function public.ctc_admin_stats(jsonb) from public, anon;
grant execute on function public.ctc_request_callback(jsonb) to authenticated;
grant execute on function public.ctc_my_request() to authenticated;
grant execute on function public.ctc_send_reminder(jsonb) to authenticated;
grant execute on function public.ctc_admin_list(jsonb) to authenticated;
grant execute on function public.ctc_admin_stats(jsonb) to authenticated;
