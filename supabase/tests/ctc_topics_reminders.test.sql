-- Talk to your Counsellor · database tests for migration 0261 (topics, 24-hour reminders/alerts, admin stats) — STAGING ONLY
-- Run after 0258 + 0260 + 0261. One row per test; everything is rolled back at the end (ZDONE). Fake data only.

create or replace function pg_temp.mk_user(p_email text, p_phone text, p_name text default null)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, phone, aud, role, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
  values (v, p_email, p_phone, 'authenticated', 'authenticated', now(), now(), '{}'::jsonb);
  insert into public.profiles (id, email, phone, full_name) values (v, p_email, p_phone, p_name)
  on conflict (id) do update set email = excluded.email, phone = excluded.phone, full_name = excluded.full_name;
  return v;
end $$;
create or replace function pg_temp.mk_lead(p_uid uuid, p_name text, p_phone text, p_src text default null)
returns void language sql as $$
  insert into public.lead_manager (lead_id, registered_name, registered_mobile, lead_stage, lead_source)
  values (p_uid, p_name, p_phone, 'lead', p_src) on conflict (lead_id) do nothing;
$$;
create or replace function pg_temp.call_as(p_uid uuid, p_sql text)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  set local role authenticated;
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'msg', sqlerrm);
end $$;
create or replace function pg_temp.ask(p_uid uuid, p jsonb) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.ctc_request_callback(%L::jsonb)', p::text));
$$;
create or replace function pg_temp.remind(p_uid uuid, p jsonb) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.ctc_send_reminder(%L::jsonb)', p::text));
$$;
create or replace function pg_temp.age(p_req uuid, p_hours int) returns void language sql as $$
  update public.counsellor_requests set created_at = created_at - make_interval(hours => p_hours) where id = p_req;
$$;

create or replace function pg_temp.run_ctc3_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  v_admin uuid; u_a uuid; u_b uuid; u_c uuid; u_d uuid; u_new uuid;
  r jsonb; r0 jsonb; v_a uuid; v_b uuid; v_c uuid; v_lead uuid; v_n int; v_txt text; v_at timestamptz;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'STAGING ONLY: app_flags.environment is not staging';
  end if;
  v_admin := pg_temp.mk_user('ctc3-admin@example.invalid', '+916000000700', 'CTC3 Admin');
  insert into public.user_roles (user_id, role) values (v_admin, 'admin');
  u_a := pg_temp.mk_user('ctc3-a@example.invalid', '+916000000701', 'Student A');
  u_b := pg_temp.mk_user('ctc3-b@example.invalid', '+916000000702', 'Student B');
  u_c := pg_temp.mk_user('ctc3-c@example.invalid', '+916000000703', 'Student C');
  u_d := pg_temp.mk_user('ctc3-d@example.invalid', '+916000000704', 'Student D');
  perform pg_temp.mk_lead(u_a, 'Student A', '+916000000701');
  perform pg_temp.mk_lead(u_b, 'Student B', '+916000000702');
  perform pg_temp.mk_lead(u_c, 'Student C', '+916000000703');
  perform pg_temp.mk_lead(u_d, 'Student D', '+916000000704');
  r0 := pg_temp.call_as(v_admin, 'select public.ctc_admin_stats(''{"days":7}''::jsonb)');

  -- ── topics ──
  r := pg_temp.ask(u_a, '{"question":"What scholarships can I get?","topic":"scholarship"}');
  v_a := (r->>'id')::uuid;
  test := '01 topic saved with the request';
  pass := r->>'code' = 'OK' and (select topic from public.counsellor_requests where id = v_a) = 'scholarship'; detail := r::text; return next;

  select calling_lead_id into v_lead from public.counsellor_requests where id = v_a;
  select note into v_txt from public.calling_lead_events where lead_id = v_lead and kind = 'callback_requested' order by id desc limit 1;
  test := '02 lead card note carries the topic';
  pass := v_txt = 'Talk to your Counsellor (Scholarship): What scholarships can I get?'; detail := coalesce(v_txt, 'null'); return next;

  r := pg_temp.ask(u_b, '{"question":"Tell me about fees please","topic":"hostel"}');
  test := '03 unknown topic refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;
  r := pg_temp.ask(u_b, '{"question":"Tell me about fees please","topic":7}');
  test := '04 topic not text refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;
  r := pg_temp.ask(u_b, '{"question":"Tell me about fees please"}');
  v_b := (r->>'id')::uuid;
  test := '05 no topic still accepted (older pages)';
  pass := r->>'code' = 'OK' and (select topic from public.counsellor_requests where id = v_b) is null; detail := r::text; return next;

  -- ── my state: hours + reminder time ──
  r := pg_temp.call_as(u_a, 'select public.ctc_my_request()');
  select created_at into v_at from public.counsellor_requests where id = v_a;
  test := '06 my state: calling hours from settings + reminder allowed 24 h after asking';
  pass := r->'hours'->>'start' = (select to_char(hours_start, 'HH24:MI') from public.calling_settings where id = 1)
          and r->'hours'->>'end' = (select to_char(hours_end, 'HH24:MI') from public.calling_settings where id = 1)
          and (r->'waiting'->>'reminder_at')::timestamptz = v_at + interval '24 hours'
          and (r->'waiting'->>'reminders')::int = 0;
  detail := r::text; return next;

  -- ── reminders ──
  r := pg_temp.remind(u_a, '{"message":"Nobody has called me yet"}');
  test := '07 reminder before 24 h → TOO_SOON with the time it opens, nothing changed';
  pass := r->>'code' = 'TOO_SOON' and (r->>'reminder_at')::timestamptz = v_at + interval '24 hours'
          and (select reminders from public.counsellor_requests where id = v_a) = 0;
  detail := r::text; return next;

  r := pg_temp.remind(u_a, '{"message":"short"}');
  test := '08 reminder under 10 characters refused'; pass := r->>'code' = 'QUESTION_LENGTH'; detail := r::text; return next;
  r := pg_temp.remind(u_a, '{"message":"Nobody has called me yet","request_id":"x"}');
  test := '09 reminder with an unknown key refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;
  r := pg_temp.remind(u_c, '{"message":"Nobody has called me yet"}');
  test := '10 reminder without a waiting request → NOT_WAITING'; pass := r->>'code' = 'NOT_WAITING'; detail := r::text; return next;

  -- 25 hours later; the lead was meanwhile left by the caller at a low level
  perform pg_temp.age(v_a, 25);
  update public.calling_queue set hold = null, level = 5, rank = 1 where lead_id = v_lead;
  r := pg_temp.remind(u_a, '{"message":"Nobody has called me yet, please call"}');
  test := '11 after 24 h the reminder is accepted (same request, count 1)';
  pass := r->>'code' = 'OK' and (r->>'reminders')::int = 1
          and (select reminders from public.counsellor_requests where id = v_a) = 1
          and (select count(*) from public.counsellor_requests where user_id = u_a) = 1;
  detail := r::text; return next;

  test := '12 reminder puts the lead back on top and raises a Calling alert with the message';
  pass := (select hold from public.calling_queue where lead_id = v_lead) = 'priority'
          and (select level from public.calling_queue where lead_id = v_lead) = 1
          and exists (select 1 from public.calling_lead_events e where e.lead_id = v_lead and e.kind = 'callback_reminder' and e.alert
                       and e.note = 'Talk to your Counsellor · reminder after 24 h: Nobody has called me yet, please call');
  detail := (select format('hold=%s level=%s', hold, level) from public.calling_queue where lead_id = v_lead); return next;

  r := pg_temp.remind(u_a, '{"message":"Second reminder right away"}');
  test := '13 next reminder only 24 h after the last one';
  pass := r->>'code' = 'TOO_SOON'; detail := r::text; return next;

  test := '14 reminder logged in the activity log';
  pass := exists (select 1 from public.crm_activity_log where entity_id = v_a::text and action = 'callback_reminder'); detail := ''; return next;

  -- ── counsellor alert (sweep) ──
  perform pg_temp.age(v_b, 30);       -- B waited 30 h, never reminded
  r := to_jsonb(public.ctc__sla_sweep());
  test := '15 sweep alerts the request waiting over 24 h (and not the one just reminded)';
  pass := (select sla_alerted_at from public.counsellor_requests where id = v_b) is not null
          and (select sla_alerted_at from public.counsellor_requests where id = v_a) is null;
  detail := 'swept=' || r::text; return next;

  select calling_lead_id into v_lead from public.counsellor_requests where id = v_b;
  test := '16 overdue alert is in the Calling alerts panel (admin)';
  r := pg_temp.call_as(v_admin, 'select public.calling_alerts(''{"limit":200}''::jsonb)');
  pass := exists (select 1 from jsonb_array_elements(r->'rows') x
                   where (x->>'lead_id')::uuid = v_lead and x->>'kind' = 'callback_overdue'
                     and x->>'note' like 'Talk to your Counsellor: waiting over 24 hours, no call yet — %');
  detail := coalesce((select x::text from jsonb_array_elements(r->'rows') x where (x->>'lead_id')::uuid = v_lead limit 1), r::text); return next;

  v_n := public.ctc__sla_sweep();
  test := '17 a second sweep does not repeat the same alert';
  pass := (select count(*) from public.calling_lead_events where lead_id = v_lead and kind = 'callback_overdue') = 1;
  detail := 'swept=' || v_n; return next;

  r := pg_temp.remind(u_b, '{"message":"Still waiting for a call"}');
  update public.counsellor_requests set last_reminder_at = now() - interval '25 hours' where id = v_b;
  perform public.ctc__sla_sweep();
  test := '18 after a reminder a new 24-hour window can alert again';
  pass := (select count(*) from public.calling_lead_events where lead_id = v_lead and kind = 'callback_overdue') = 2;
  detail := r::text; return next;

  r := pg_temp.call_as(u_a, 'select to_jsonb(public.ctc__sla_sweep())');
  test := '19 a student cannot run the sweep'; pass := r->>'sqlstate' = '42501'; detail := r::text; return next;

  -- ── admin list ──
  r := pg_temp.call_as(v_admin, 'select public.ctc_admin_list(''{"status":"waiting"}''::jsonb)');
  test := '20 waiting list: oldest first';
  pass := (select bool_and(a <= b) from (
             select (x->>'created_at')::timestamptz a, lead((x->>'created_at')::timestamptz) over (order by o) b
               from jsonb_array_elements(r->'rows') with ordinality t(x, o)) s where b is not null);
  detail := jsonb_array_length(r->'rows')::text || ' rows'; return next;

  test := '21 overdue flag + count, topic and reminders in the list';
  pass := exists (select 1 from jsonb_array_elements(r->'rows') x where (x->>'id')::uuid = v_b and (x->>'overdue')::boolean)
          and exists (select 1 from jsonb_array_elements(r->'rows') x where (x->>'id')::uuid = v_a
                       and not (x->>'overdue')::boolean and x->>'topic' = 'scholarship' and (x->>'reminders')::int = 1)
          and (r->'counts'->>'overdue')::int >= 1;
  detail := r->'counts'::text; return next;

  update public.counsellor_requests set status = 'called', closed_at = created_at + interval '2 hours' where id = v_a;
  r := pg_temp.call_as(v_admin, 'select public.ctc_admin_list(''{"status":"all"}''::jsonb)');
  test := '22 all list: newest first';
  pass := (select bool_and(a >= b) from (
             select (x->>'created_at')::timestamptz a, lead((x->>'created_at')::timestamptz) over (order by o) b
               from jsonb_array_elements(r->'rows') with ordinality t(x, o)) s where b is not null);
  detail := jsonb_array_length(r->'rows')::text || ' rows'; return next;

  -- ── stats ──
  u_new := pg_temp.mk_user('ctc3-new@example.invalid', '+916000000705', 'Button Lead');
  perform pg_temp.mk_lead(u_new, 'Button Lead', '+916000000705', 'talk_to_counsellor');
  r := pg_temp.ask(u_new, '{"question":"How do I apply for VSAT?","topic":"vsat_exam"}');
  insert into public.application_manager (application_id, lead_id, created_at) values ('CTC3-TEST-APP', u_new, now() + interval '1 minute');
  r := pg_temp.call_as(v_admin, 'select public.ctc_admin_stats(''{"days":7}''::jsonb)');
  test := '23 stats: requests, called within 24 h, new leads from the button, went on to apply';
  pass := r->>'ok' = 'true'
          and (r->>'requests')::int - (r0->>'requests')::int = 3
          and (r->>'called_24h')::int - (r0->>'called_24h')::int = 1
          and (r->>'called_24h_base')::int - (r0->>'called_24h_base')::int = 2
          and (r->>'new_leads')::int - (r0->>'new_leads')::int = 1
          and (r->>'to_application')::int - (r0->>'to_application')::int = 1
          and jsonb_array_length(r->'per_day') = 7;
  detail := format('before=%s after=%s', r0 - 'per_day', r - 'per_day'); return next;

  r := pg_temp.call_as(u_a, 'select public.ctc_admin_stats(''{}''::jsonb)');
  test := '24 stats: students cannot read them'; pass := r->>'code' = 'FORBIDDEN'; detail := r::text; return next;
  r := pg_temp.call_as(v_admin, 'select public.ctc_admin_stats(''{"days":365}''::jsonb)');
  test := '25 stats: only 7 / 14 / 30 days'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  -- ── catalog ──
  select count(*) into v_n from cron.job where jobname = 'ctc-sla-sweep' and schedule = '*/15 * * * *' and active;
  test := '26 sweep scheduled every 15 minutes'; pass := v_n = 1; detail := v_n::text; return next;

  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname in ('ctc_send_reminder', 'ctc_admin_stats', 'ctc_request_callback', 'ctc_my_request', 'ctc_admin_list')
     and p.prosecdef and p.proconfig @> array['search_path=""']
     and not has_function_privilege('anon', p.oid, 'execute') and has_function_privilege('authenticated', p.oid, 'execute');
  test := '27 five public functions: SECURITY DEFINER, empty search_path, anon refused'; pass := v_n = 5; detail := v_n::text; return next;

  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname in ('ctc__sla_sweep', 'ctc__link_calling', 'ctc__topic_label')
     and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('authenticated', p.oid, 'execute');
  test := '28 private helpers closed to browsers'; pass := v_n = 3; detail := v_n::text; return next;

  raise exception 'ZDONE';
exception when others then
  if sqlerrm <> 'ZDONE' then
    test := 'ZZ unexpected error'; pass := false; detail := sqlstate || ' ' || sqlerrm; return next;
  end if;
end $$;

select * from pg_temp.run_ctc3_tests() order by test;
