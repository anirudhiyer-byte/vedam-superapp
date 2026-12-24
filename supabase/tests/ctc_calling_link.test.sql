-- Talk to your Counsellor Phase 2 · database tests for migration 0260 — STAGING ONLY
--
-- Run after 0258 + 0260 on staging (SQL editor or Supabase MCP). One row per test: test | pass | detail.
-- Everything happens inside one function call and is thrown away at the end (ZDONE), including the
-- calling_next_lead / calling_autofill flags it switches on to run the real calling_dispose. Fake data only.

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

create or replace function pg_temp.mk_lead(p_uid uuid, p_name text, p_phone text)
returns void language sql as $$
  insert into public.lead_manager (lead_id, registered_name, registered_mobile, lead_stage)
  values (p_uid, p_name, p_phone, 'lead') on conflict (lead_id) do nothing;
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

create or replace function pg_temp.ask(p_uid uuid, p_q text) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.ctc_request_callback(%L::jsonb)', jsonb_build_object('question', p_q)::text));
$$;

create or replace function pg_temp.run_ctc2_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  v_admin uuid; v_caller uuid;
  u_new uuid; u_phone uuid; u_closed uuid; u_stage uuid; u_cb uuid; u_nophone uuid; u_d1 uuid; u_d2 uuid; u_d3 uuid; u_plain uuid;
  l_phone uuid; l_closed uuid; l_stage uuid; l_cb uuid; l_plain uuid; l_new uuid; l_d1 uuid; l_d2 uuid; l_d3 uuid;
  r jsonb; v_req uuid; v_req2 uuid; v_n int; v_txt text; v_rank double precision; v_rank2 double precision;
  q public.calling_queue; v_out int;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'STAGING ONLY: app_flags.environment is not staging';
  end if;
  select count(*) into v_out from public.elevate_outbox;

  v_admin  := pg_temp.mk_user('ctc2-admin@example.invalid',  '+916000000900', 'CTC2 Admin');
  v_caller := pg_temp.mk_user('ctc2-caller@example.invalid', '+916000000901', 'CTC2 Caller');
  insert into public.user_roles (user_id, role) values (v_admin, 'admin'), (v_caller, 'caller');

  u_new     := pg_temp.mk_user('ctc2-new@example.invalid',     '+916000000910', 'New Student');
  u_phone   := pg_temp.mk_user('ctc2-phone@example.invalid',   '+916000000911', 'Phone Match');
  u_closed  := pg_temp.mk_user('ctc2-closed@example.invalid',  '+916000000912', 'Caller Closed');
  u_stage   := pg_temp.mk_user('ctc2-stage@example.invalid',   '+916000000913', 'Stage Closed');
  u_cb      := pg_temp.mk_user('ctc2-cb@example.invalid',      '+916000000914', 'Has Callback');
  u_nophone := pg_temp.mk_user('ctc2-nophone@example.invalid', null,            'No Phone');
  u_d1      := pg_temp.mk_user('ctc2-d1@example.invalid',      '+916000000916', 'Dispose One');
  u_d2      := pg_temp.mk_user('ctc2-d2@example.invalid',      '+916000000917', 'Dispose Two');
  u_d3      := pg_temp.mk_user('ctc2-d3@example.invalid',      '+916000000918', 'Dispose Three');
  u_plain   := pg_temp.mk_user('ctc2-plain@example.invalid',   '+916000000919', 'Plain Open');
  perform pg_temp.mk_lead(u_new, 'New Student', '+916000000910');
  perform pg_temp.mk_lead(u_phone, 'Phone Match', '+916000000911');
  perform pg_temp.mk_lead(u_closed, 'Caller Closed', '+916000000912');
  perform pg_temp.mk_lead(u_stage, 'Stage Closed', '+916000000913');
  perform pg_temp.mk_lead(u_cb, 'Has Callback', '+916000000914');
  insert into public.lead_manager (lead_id, registered_name, registered_mobile, lead_stage) values (u_nophone, 'No Phone', null, 'lead');
  perform pg_temp.mk_lead(u_d1, 'Dispose One', '+916000000916');
  perform pg_temp.mk_lead(u_d2, 'Dispose Two', '+916000000917');
  perform pg_temp.mk_lead(u_d3, 'Dispose Three', '+916000000918');
  perform pg_temp.mk_lead(u_plain, 'Plain Open', '+916000000919');

  -- calling leads that already exist (not linked to the login: found by phone)
  insert into public.calling_leads (name, phone, source) values ('Phone Match', '+91 60000 00911', 'csv') returning id into l_phone;
  insert into public.calling_leads (name, phone, source) values ('Caller Closed', '6000000912', 'csv') returning id into l_closed;
  insert into public.calling_queue (lead_id, arrived_at, stage, closed_by, closed_reason, closed_at)
  values (l_closed, now() - interval '3 days', 'no_application', 'caller', 'not_interested:fees', now() - interval '1 day');
  insert into public.calling_leads (name, phone, source) values ('Stage Closed', '6000000913', 'csv') returning id into l_stage;
  insert into public.calling_queue (lead_id, arrived_at, stage, closed_by, closed_reason, closed_at)
  values (l_stage, now() - interval '3 days', 'enrolled', 'stage', 'self_converted', now() - interval '1 day');
  insert into public.calling_leads (name, phone, source, assigned_to) values ('Has Callback', '6000000914', 'csv', v_caller) returning id into l_cb;
  insert into public.calling_queue (lead_id, arrived_at, stage, level, rank, owner, callback_at, callback_by, callback_count)
  values (l_cb, now() - interval '3 days', 'no_application', 0, -extract(epoch from now() + interval '1 day'), v_caller,
          now() + interval '1 day', v_caller, 1);
  insert into public.calling_leads (name, phone, source) values ('Plain Open', '6000000919', 'csv') returning id into l_plain;
  insert into public.calling_queue (lead_id, arrived_at, stage, level, rank)
  values (l_plain, now() - interval '3 days', 'no_application', 3, extract(epoch from now() - interval '3 days'));

  -- ── 1. a student with no calling lead → a new one, at the top ──
  r := pg_temp.ask(u_new, 'Please call me about the fees');
  v_req := (r->>'id')::uuid;
  select calling_lead_id into l_new from public.counsellor_requests where id = v_req;
  select count(*) into v_n from public.calling_leads
   where id = l_new and source = 'inbound' and utm_source = 'talk_to_counsellor' and utm_medium is null
     and linked_profile_id = u_new and phone10 = '6000000910';
  test := '01 no calling lead → new inbound lead (utm_source talk_to_counsellor, no utm_medium, linked to the login)';
  pass := r->>'code' = 'OK' and v_n = 1; detail := r::text; return next;

  select * into q from public.calling_queue where lead_id = l_new;
  select 1e10 - extract(epoch from created_at) into v_rank from public.counsellor_requests where id = v_req;
  test := '02 queue: hold priority, level 1, rank = 1e10 − asked (above every epoch rank)';
  pass := q.hold = 'priority' and q.level = 1 and q.rank = v_rank and q.rank > extract(epoch from now()) * 2;
  detail := format('hold=%s level=%s rank=%s', q.hold, q.level, q.rank); return next;

  select note into v_txt from public.calling_lead_events where lead_id = l_new and kind = 'callback_requested';
  test := '03 the question is on the lead card notes';
  pass := v_txt = 'Talk to your Counsellor: Please call me about the fees'
          and public.calling__lead_card(l_new)->'notes'->0->>'note' = v_txt;
  detail := coalesce(public.calling__lead_card(l_new)->'notes'->0->>'note', 'null'); return next;

  select count(*) into v_n from public.elevate_outbox;
  test := '04 nothing queued for Elevate'; pass := v_n = v_out; detail := (v_n - v_out)::text; return next;

  -- ── 2. found by phone (format differs), not duplicated ──
  r := pg_temp.ask(u_phone, 'Is there a hostel on campus?');
  select count(*) into v_n from public.calling_leads where phone10 = '6000000911' and not is_trashed;
  test := '05 existing lead found by phone: linked, no duplicate, login filled in';
  pass := (select calling_lead_id from public.counsellor_requests where id = (r->>'id')::uuid) = l_phone and v_n = 1
          and (select linked_profile_id from public.calling_leads where id = l_phone) = u_phone;
  detail := r::text || ' leads=' || v_n; return next;

  select * into q from public.calling_queue where lead_id = l_phone;
  test := '06 lead that was never queued gets a priority queue row';
  pass := q.hold = 'priority' and q.level = 1; detail := format('hold=%s level=%s', q.hold, q.level); return next;

  -- ── 3. closed by a caller earlier → opened again ──
  r := pg_temp.ask(u_closed, 'I changed my mind, please call');
  select * into q from public.calling_queue where lead_id = l_closed;
  test := '07 caller-closed lead: opened again at the top (closed fields cleared)';
  pass := q.closed_by is null and q.closed_reason is null and q.hold = 'priority' and q.level = 1
          and exists (select 1 from public.calling_lead_events e where e.lead_id = l_closed and e.kind = 'reopened');
  detail := format('closed_by=%s hold=%s level=%s', q.closed_by, q.hold, q.level); return next;

  -- ── 4. closed by its stage → left closed, marked on the request ──
  r := pg_temp.ask(u_stage, 'Question after enrolling');
  select * into q from public.calling_queue where lead_id = l_stage;
  test := '08 stage-closed lead: queue untouched, request marked stage_closed, still saved (OK)';
  pass := r->>'code' = 'OK' and q.closed_by = 'stage' and q.hold is null
          and (select calling_skip from public.counsellor_requests where id = (r->>'id')::uuid) = 'stage_closed'
          and exists (select 1 from public.calling_lead_events e where e.lead_id = l_stage and e.kind = 'callback_requested');
  detail := r::text; return next;

  -- ── 5. a promised callback stays ──
  r := pg_temp.ask(u_cb, 'Following up on our call');
  select * into q from public.calling_queue where lead_id = l_cb;
  test := '09 lead with a promised callback keeps level 0 and its time';
  pass := q.level = 0 and q.callback_at is not null and q.hold is null
          and (select calling_lead_id from public.counsellor_requests where id = (r->>'id')::uuid) = l_cb;
  detail := format('level=%s hold=%s', q.level, q.hold); return next;

  -- ── 6. no phone anywhere ──
  r := pg_temp.ask(u_nophone, 'I have no phone number saved');
  test := '10 no phone: request saved, calling_skip no_phone, no lead made';
  pass := r->>'code' = 'OK' and (select calling_skip from public.counsellor_requests where id = (r->>'id')::uuid) = 'no_phone'
          and (select calling_lead_id from public.counsellor_requests where id = (r->>'id')::uuid) is null;
  detail := r::text; return next;

  -- ── 7. an open lead in the queue moves to the top; older request ranks higher ──
  update public.counsellor_requests set created_at = now() - interval '2 hours' where id = v_req;  -- u_new asked earlier
  update public.calling_queue set rank = 1e10 - extract(epoch from now() - interval '2 hours') where lead_id = l_new;
  r := pg_temp.ask(u_plain, 'A plain question');
  select rank into v_rank from public.calling_queue where lead_id = l_new;
  select rank into v_rank2 from public.calling_queue where lead_id = l_plain;
  test := '11 open lead → priority level 1; the older request ranks above the newer one';
  pass := (select hold from public.calling_queue where lead_id = l_plain) = 'priority'
          and (select level from public.calling_queue where lead_id = l_plain) = 1 and v_rank > v_rank2;
  detail := format('older=%s newer=%s', v_rank, v_rank2); return next;

  -- ── 8. a real call outcome (calling_dispose as the caller) ──
  update public.app_flags set value = 'on' where key in ('calling_next_lead', 'calling_autofill');
  r := pg_temp.ask(u_d1, 'Outcome connected');
  select calling_lead_id into l_d1 from public.counsellor_requests where id = (r->>'id')::uuid;
  update public.calling_leads set assigned_to = v_caller where id = l_d1;
  r := pg_temp.call_as(v_caller, format('select public.calling_dispose(%L::jsonb)', jsonb_build_object('lead_id', l_d1, 'outcome', 'connected')::text));
  select status, closed_by into v_txt, v_admin from public.counsellor_requests where calling_lead_id = l_d1;
  test := '12 calling_dispose connected → request Called, closed_by = the caller';
  pass := r->>'ok' = 'true' and v_txt = 'called' and v_admin = v_caller; detail := r::text || ' status=' || v_txt; return next;
  select user_id into v_admin from public.user_roles where role::text = 'admin' and user_id in
    (select id from auth.users where email = 'ctc2-admin@example.invalid');

  select count(*) into v_n from public.crm_activity_log where action = 'callback_status' and actor = 'caller' and actor_id = v_caller;
  test := '13 outcome logged in the activity log'; pass := v_n = 1; detail := v_n::text; return next;

  r := pg_temp.ask(u_d2, 'Outcome not connected');
  select calling_lead_id into l_d2 from public.counsellor_requests where id = (r->>'id')::uuid;
  update public.calling_leads set assigned_to = v_caller where id = l_d2;
  r := pg_temp.call_as(v_caller, format('select public.calling_dispose(%L::jsonb)', jsonb_build_object('lead_id', l_d2, 'outcome', 'not_connected')::text));
  select * into q from public.calling_queue where lead_id = l_d2;
  test := '14 not connected → No answer (still waiting), queue moves to retry';
  pass := (select status from public.counsellor_requests where calling_lead_id = l_d2) = 'no_answer' and q.hold = 'retry';
  detail := r::text || format(' hold=%s', q.hold); return next;

  r := pg_temp.ask(u_d3, 'Outcome wrong number');
  select calling_lead_id into l_d3 from public.counsellor_requests where id = (r->>'id')::uuid;
  update public.calling_leads set assigned_to = v_caller where id = l_d3;
  r := pg_temp.call_as(v_caller, format('select public.calling_dispose(%L::jsonb)', jsonb_build_object('lead_id', l_d3, 'outcome', 'wrong_number')::text));
  test := '15 wrong number → Closed';
  pass := (select status from public.counsellor_requests where calling_lead_id = l_d3) = 'closed'; detail := r::text; return next;

  insert into public.calling_lead_events (lead_id, kind, actor, after) values (l_plain, 'disposition', v_caller, '{"outcome":"bogus"}');
  test := '16 an unknown outcome changes nothing';
  pass := (select status from public.counsellor_requests where calling_lead_id = l_plain) = 'open'; detail := ''; return next;

  -- ── 9. admin actions ──
  r := pg_temp.call_as(v_admin, format('select public.ctc_admin_set_status(%L::jsonb)',
         jsonb_build_object('id', (select id from public.counsellor_requests where calling_lead_id = l_plain), 'status', 'called')::text));
  select * into q from public.calling_queue where lead_id = l_plain;
  test := '17 admin marks Called → priority off, level recomputed from the stage';
  pass := r->>'code' = 'OK' and q.hold is null and q.level = 5 and q.rank < 1e10;  -- fresh, arrived 3 days ago → level 5
  detail := r::text || format(' hold=%s level=%s', q.hold, q.level); return next;

  r := pg_temp.call_as(v_admin, format('select public.ctc_admin_set_status(%L::jsonb)',
         jsonb_build_object('id', (select id from public.counsellor_requests where calling_lead_id = l_plain), 'status', 'open')::text));
  select * into q from public.calling_queue where lead_id = l_plain;
  test := '18 admin re-opens → priority back at level 1';
  pass := r->>'code' = 'OK' and q.hold = 'priority' and q.level = 1; detail := r::text; return next;

  r := pg_temp.call_as(v_admin, 'select public.ctc_admin_list(''{"status":"all"}''::jsonb)');
  select count(*) into v_n from jsonb_array_elements(r->'rows') x
   where (x->'calling'->>'linked')::boolean and x->'calling'->>'hold' = 'priority' and (x->'calling'->>'level')::int = 1;
  test := '19 admin list shows where each request stands in Calling';
  pass := r->>'ok' = 'true' and v_n >= 2
          and exists (select 1 from jsonb_array_elements(r->'rows') x where x->'calling'->>'skip' = 'no_phone')
          and exists (select 1 from jsonb_array_elements(r->'rows') x where x->'calling'->>'skip' = 'stage_closed');
  detail := v_n::text; return next;

  -- ── 10. private helpers ──
  select count(*) into v_n from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname in ('ctc__link_calling', 'ctc__unprioritise', 'ctc__on_request_insert',
                                                 'ctc__on_request_status', 'ctc__on_disposition')
     and p.prosecdef and p.proconfig @> array['search_path=""']
     and not has_function_privilege('anon', p.oid, 'execute')
     and not has_function_privilege('authenticated', p.oid, 'execute');
  test := '20 five private helpers: SECURITY DEFINER, empty search_path, no browser access';
  pass := v_n = 5; detail := v_n::text; return next;

  r := pg_temp.call_as(u_new, format('select to_jsonb(public.ctc__link_calling(%L::uuid))', v_req));
  test := '21 a student cannot call the private link helper'; pass := r->>'sqlstate' = '42501'; detail := r::text; return next;

  select count(*) into v_n from public.elevate_outbox;
  test := '22 still nothing for Elevate after every step'; pass := v_n = v_out; detail := (v_n - v_out)::text; return next;

  raise exception 'ZDONE';
exception when others then
  if sqlerrm <> 'ZDONE' then
    test := 'ZZ unexpected error'; pass := false; detail := sqlstate || ' ' || sqlerrm; return next;
  end if;
end $$;

select * from pg_temp.run_ctc2_tests() order by test;
