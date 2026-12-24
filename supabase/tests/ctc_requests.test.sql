-- Talk to your Counsellor · database tests for migration 0258 — STAGING ONLY
--
-- How to run: apply 0258 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside one function call whose changes are thrown away at the end (ZDONE): nothing stays.
-- Fake data only: @example.invalid e-mails, phones 60000008xx. Refuses to run unless app_flags.environment = 'staging'.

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

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    set local role anon;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate);
end $$;

create or replace function pg_temp.ask(p_uid uuid, p_body jsonb) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.ctc_request_callback(%L::jsonb)', p_body::text));
$$;
create or replace function pg_temp.mine(p_uid uuid) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, 'select public.ctc_my_request()');
$$;
create or replace function pg_temp.alist(p_uid uuid, p_body jsonb) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.ctc_admin_list(%L::jsonb)', p_body::text));
$$;
create or replace function pg_temp.aset(p_uid uuid, p_body jsonb) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.ctc_admin_set_status(%L::jsonb)', p_body::text));
$$;

create or replace function pg_temp.run_ctc_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  v_admin uuid; v_lead uuid; v_other uuid; v_stranger uuid; v_burst uuid;
  r jsonb; r2 jsonb; v_req uuid; v_req2 uuid; v_n int; v_txt text;
  q text := 'What is the fee for the Pune campus?';
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'STAGING ONLY: app_flags.environment is not staging';
  end if;

  v_admin    := pg_temp.mk_user('ctc-admin@example.invalid', '+916000000801', 'CTC Admin');
  v_lead     := pg_temp.mk_user('ctc-lead@example.invalid', '+916000000802', 'Profile Name');
  v_other    := pg_temp.mk_user('ctc-other@example.invalid', '+916000000803', 'Other Lead');
  v_stranger := pg_temp.mk_user('ctc-stranger@example.invalid', '+916000000804', 'Not A Lead');
  v_burst    := pg_temp.mk_user('ctc-burst@example.invalid', '+916000000805', 'Burst Lead');
  insert into public.user_roles (user_id, role) values (v_admin, 'admin');
  perform pg_temp.mk_lead(v_lead, 'Lead Name', '+916000000802');
  perform pg_temp.mk_lead(v_other, 'Other Lead', '+916000000803');
  perform pg_temp.mk_lead(v_burst, 'Burst Lead', '+916000000805');

  -- ── access ──
  r := pg_temp.call_as(null, format('select public.ctc_request_callback(%L::jsonb)', jsonb_build_object('question', q)::text), true);
  test := '01 anon cannot ask'; pass := r->>'sqlstate' = '42501'; detail := r::text; return next;

  r := pg_temp.call_as(null, 'select public.ctc_my_request()', true);
  test := '02 anon cannot read state'; pass := r->>'sqlstate' = '42501'; detail := r::text; return next;

  r := pg_temp.call_as(v_lead, 'select to_jsonb(count(*)) from public.counsellor_requests');
  test := '03 table not readable by a logged-in user'; pass := r->>'sqlstate' = '42501'; detail := r::text; return next;

  r := pg_temp.call_as(v_lead, format('insert into public.counsellor_requests (user_id, question) values (%L, %L) returning to_jsonb(id)', v_other, q));
  test := '04 table not writable by a logged-in user'; pass := r->>'sqlstate' = '42501'; detail := r::text; return next;

  -- ── student state ──
  r := pg_temp.mine(v_stranger);
  test := '05 non-lead: is_lead false, nothing waiting';
  pass := r->>'ok' = 'true' and r->>'is_lead' = 'false' and r->'waiting' = 'null'::jsonb; detail := r::text; return next;

  r := pg_temp.ask(v_stranger, jsonb_build_object('question', q));
  test := '06 non-lead cannot ask (NOT_A_LEAD)'; pass := r->>'code' = 'NOT_A_LEAD'; detail := r::text; return next;

  -- ── input checks ──
  r := pg_temp.ask(v_lead, jsonb_build_object('question', q, 'user_id', v_other));
  test := '07 unknown key (user_id) refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.ask(v_lead, jsonb_build_object('question', q, 'status', 'called'));
  test := '08 protected field (status) refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.ask(v_lead, jsonb_build_object('question', 12345678901));
  test := '09 question not text refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.ask(v_lead, '"just a string"'::jsonb);
  test := '10 body not an object refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.ask(v_lead, jsonb_build_object('question', '   short   '));
  test := '11 question under 10 characters refused'; pass := r->>'code' = 'QUESTION_LENGTH'; detail := r::text; return next;

  r := pg_temp.ask(v_lead, jsonb_build_object('question', repeat('a', 501)));
  test := '12 question over 500 characters refused'; pass := r->>'code' = 'QUESTION_LENGTH'; detail := r::text; return next;

  r := pg_temp.ask(v_lead, jsonb_build_object('question', q, 'source', 'evil.example'));
  test := '13 unknown source refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  select count(*) into v_n from public.counsellor_requests where user_id in (v_lead, v_stranger);
  test := '14 refused calls wrote nothing'; pass := v_n = 0; detail := v_n::text; return next;

  -- ── happy path ──
  r := pg_temp.ask(v_lead, jsonb_build_object('question', E'  Fees?\u0007 Hostel?\n\n\n\nScholarship please  ', 'source', 'vedam_org'));
  v_req := (r->>'id')::uuid;
  test := '15 lead can ask (OK)'; pass := r->>'code' = 'OK' and v_req is not null; detail := r::text; return next;

  select question into v_txt from public.counsellor_requests where id = v_req;
  test := '16 question stored clean (control chars out, blank lines squeezed, trimmed)';
  pass := v_txt = E'Fees? Hostel?\n\nScholarship please'; detail := v_txt; return next;

  select count(*) into v_n from public.counsellor_requests
   where id = v_req and user_id = v_lead and status = 'open' and source = 'vedam_org';
  test := '17 row belongs to the caller, open, source kept'; pass := v_n = 1; detail := v_n::text; return next;

  select count(*) into v_n from public.crm_activity_log
   where entity_id = v_req::text and lead_id = v_lead and action = 'callback_requested';
  test := '18 activity log written'; pass := v_n = 1; detail := v_n::text; return next;

  r := pg_temp.ask(v_lead, jsonb_build_object('question', 'A second question for you'));
  test := '19 second request while waiting → ALREADY_WAITING (same id)';
  pass := r->>'code' = 'ALREADY_WAITING' and (r->>'id')::uuid = v_req; detail := r::text; return next;

  r := pg_temp.mine(v_lead);
  test := '20 my state shows the waiting request';
  pass := r->>'is_lead' = 'true' and (r->'waiting'->>'id')::uuid = v_req; detail := r::text; return next;

  r := pg_temp.mine(v_other);
  test := '21 another student does not see it'; pass := r->'waiting' = 'null'::jsonb; detail := r::text; return next;

  -- ── rate limit ──
  for i in 1..5 loop r := pg_temp.ask(v_burst, jsonb_build_object('question', q)); end loop;
  r := pg_temp.ask(v_burst, jsonb_build_object('question', q));
  select count(*) into v_n from public.counsellor_requests where user_id = v_burst;
  test := '22 6th try in an hour → RATE_LIMITED, still one row';
  pass := r->>'code' = 'RATE_LIMITED' and v_n = 1; detail := r::text || ' rows=' || v_n; return next;

  -- ── admin list ──
  r := pg_temp.alist(v_lead, '{}'::jsonb);
  test := '23 student cannot list (FORBIDDEN)'; pass := r->>'code' = 'FORBIDDEN'; detail := r::text; return next;

  r := pg_temp.alist(v_admin, '{}'::jsonb);
  select x into r2 from jsonb_array_elements(r->'rows') x where (x->>'id')::uuid = v_req;
  test := '24 admin list: waiting row with name + phone from lead_manager';
  pass := r->>'ok' = 'true' and r2->>'name' = 'Lead Name' and r2->>'phone' = '+916000000802'
          and r2->>'email' = 'ctc-lead@example.invalid' and r2->>'lead_stage' = 'lead';
  detail := coalesce(r2::text, r::text); return next;

  r := pg_temp.alist(v_admin, '{"status":"anything"}'::jsonb);
  test := '25 admin list: bad status refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.alist(v_admin, '{"limit":"5"}'::jsonb);
  test := '26 admin list: limit as text refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.alist(v_admin, '{"status":"called"}'::jsonb);
  select count(*) into v_n from jsonb_array_elements(r->'rows') x where (x->>'id')::uuid = v_req;
  test := '27 admin list: status filter (called) leaves the open row out'; pass := v_n = 0; detail := v_n::text; return next;

  -- ── admin outcome ──
  r := pg_temp.aset(v_lead, jsonb_build_object('id', v_req, 'status', 'called'));
  test := '28 student cannot set status (FORBIDDEN)'; pass := r->>'code' = 'FORBIDDEN'; detail := r::text; return next;

  r := pg_temp.aset(v_admin, jsonb_build_object('id', 'not-a-uuid', 'status', 'called'));
  test := '29 bad id refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.aset(v_admin, jsonb_build_object('id', gen_random_uuid(), 'status', 'called'));
  test := '30 unknown id → NOT_FOUND'; pass := r->>'code' = 'NOT_FOUND'; detail := r::text; return next;

  r := pg_temp.aset(v_admin, jsonb_build_object('id', v_req, 'status', 'done'));
  test := '31 unknown status refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.aset(v_admin, jsonb_build_object('id', v_req, 'status', 'no_answer', 'note', 'Phone switched off'));
  select count(*) into v_n from public.counsellor_requests
   where id = v_req and status = 'no_answer' and note = 'Phone switched off' and closed_at is null;
  test := '32 no answer: still waiting, note kept'; pass := r->>'code' = 'OK' and v_n = 1; detail := r::text; return next;

  r := pg_temp.ask(v_lead, jsonb_build_object('question', 'Can I ask again please?'));
  test := '33 student still waiting after no answer → ALREADY_WAITING'; pass := r->>'code' = 'ALREADY_WAITING'; detail := r::text; return next;

  r := pg_temp.aset(v_admin, jsonb_build_object('id', v_req, 'status', 'called'));
  select count(*) into v_n from public.counsellor_requests
   where id = v_req and status = 'called' and closed_at is not null and closed_by = v_admin and note = 'Phone switched off';
  test := '34 called: closed_at + closed_by set, note untouched'; pass := r->>'code' = 'OK' and v_n = 1; detail := r::text; return next;

  select count(*) into v_n from public.crm_activity_log
   where entity_id = v_req::text and action = 'callback_status' and actor_id = v_admin;
  test := '35 outcome changes logged'; pass := v_n = 2; detail := v_n::text; return next;

  r := pg_temp.ask(v_lead, jsonb_build_object('question', 'One more question after the call'));
  v_req2 := (r->>'id')::uuid;
  test := '36 after the call the student can ask again'; pass := r->>'code' = 'OK' and v_req2 <> v_req; detail := r::text; return next;

  r := pg_temp.aset(v_admin, jsonb_build_object('id', v_req, 'status', 'open'));
  select status into v_txt from public.counsellor_requests where id = v_req;
  test := '37 re-opening while another waits → ALREADY_WAITING, unchanged';
  pass := r->>'code' = 'ALREADY_WAITING' and v_txt = 'called'; detail := r::text || ' status=' || v_txt; return next;

  -- ── catalog ──
  select count(*) into v_n from pg_proc pr join pg_namespace n on n.oid = pr.pronamespace
   where n.nspname = 'public' and pr.proname in ('ctc_my_request', 'ctc_request_callback', 'ctc_admin_list', 'ctc_admin_set_status')
     and pr.prosecdef and pr.proconfig @> array['search_path=""']
     and not has_function_privilege('anon', pr.oid, 'execute')
     and has_function_privilege('authenticated', pr.oid, 'execute');
  test := '38 four functions: SECURITY DEFINER, empty search_path, anon refused, authenticated allowed';
  pass := v_n = 4; detail := v_n::text; return next;

  select count(*) into v_n from pg_class c
   where c.oid = 'public.counsellor_requests'::regclass and c.relrowsecurity
     and not exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = 'counsellor_requests');
  test := '39 RLS on, no policies'; pass := v_n = 1; detail := v_n::text; return next;

  raise exception 'ZDONE';
exception when others then
  if sqlerrm <> 'ZDONE' then
    test := 'ZZ unexpected error'; pass := false; detail := sqlstate || ' ' || sqlerrm; return next;
  end if;
end $$;

-- rows returned before ZDONE are kept; every write inside the function is rolled back by it
select * from pg_temp.run_ctc_tests() order by test;
