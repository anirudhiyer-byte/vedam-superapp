-- Ved chatbot · database tests for migration 0268 — STAGING ONLY
--
-- How to run: apply 0268 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside one function call whose changes are thrown away at the end (ZDONE): nothing stays.
-- Fake data only: @example.invalid e-mails, phones 60000009xx, random tokens. Refuses to run unless
-- app_flags.environment = 'staging'.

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

-- p_role: 'anon' | 'authenticated' | 'service_role'
create or replace function pg_temp.call_as(p_role text, p_uid uuid, p_sql text)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_role = 'authenticated' then
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  else
    perform set_config('request.jwt.claims', json_build_object('role', p_role)::text, true);
  end if;
  execute format('set local role %I', p_role);
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'error', sqlerrm);
end $$;

create or replace function pg_temp.tok() returns text language sql volatile as $$
  select encode(sha256(convert_to(gen_random_uuid()::text, 'UTF8')), 'hex');
$$;

create or replace function pg_temp.vb(p jsonb) returns jsonb language sql as $$
  select pg_temp.call_as('service_role', null, format('select public.ved_chat_begin(%L::jsonb)', p::text));
$$;
create or replace function pg_temp.vf(p jsonb) returns jsonb language sql as $$
  select pg_temp.call_as('service_role', null, format('select public.ved_chat_finish(%L::jsonb)', p::text));
$$;
create or replace function pg_temp.q(p_tok text, p_uid uuid, p_ip text, p_kind text, p_text text) returns jsonb language sql as $$
  select pg_temp.vb(jsonb_strip_nulls(jsonb_build_object('token_hash', p_tok, 'user_id', p_uid, 'ip_hash', p_ip,
                                                         'kind', p_kind, 'text', p_text)));
$$;

create or replace function pg_temp.run_ved_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  v_admin uuid; v_stu uuid; v_other uuid; v_busy uuid;
  t1 text; t2 text; t3 text; t4 text; t5 text; ip1 text; ip2 text;
  r jsonb; r2 jsonb; v_m1 bigint; v_m2 bigint; v_n int; v_txt text; v_calls int; v_id bigint; i int;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'STAGING ONLY: app_flags.environment is not staging';
  end if;

  v_admin := pg_temp.mk_user('ved-admin@example.invalid', '+916000000901', 'Ved Admin');
  v_stu   := pg_temp.mk_user('ved-student@example.invalid', '+916000000902', 'Ved Student');
  v_other := pg_temp.mk_user('ved-other@example.invalid', '+916000000903', 'Ved Other');
  v_busy  := pg_temp.mk_user('ved-busy@example.invalid', '+916000000904', 'Ved Busy');
  insert into public.user_roles (user_id, role) values (v_admin, 'admin');
  t1 := pg_temp.tok(); t2 := pg_temp.tok(); t3 := pg_temp.tok(); t4 := pg_temp.tok(); t5 := pg_temp.tok();
  ip1 := pg_temp.tok(); ip2 := pg_temp.tok();

  -- ── access ──
  r := pg_temp.call_as('anon', null, format('select public.ved_chat_begin(%L::jsonb)', jsonb_build_object('token_hash', t1, 'kind', 'question', 'text', 'hi')::text));
  test := '01 anon cannot call ved_chat_begin'; pass := r->>'sqlstate' = '42501'; detail := r::text; return next;

  r := pg_temp.call_as('authenticated', v_stu, format('select public.ved_chat_begin(%L::jsonb)', jsonb_build_object('token_hash', t1, 'kind', 'question', 'text', 'hi')::text));
  test := '02 a logged-in browser cannot call ved_chat_begin'; pass := r->>'sqlstate' = '42501'; detail := r::text; return next;

  r := pg_temp.call_as('authenticated', v_stu, format('select public.ved_chat_finish(%L::jsonb)', jsonb_build_object('message_id', 1, 'kind', 'answer', 'text', 'x', 'faq_id', 'FAQ-001')::text));
  test := '03 a logged-in browser cannot write a reply'; pass := r->>'sqlstate' = '42501'; detail := r::text; return next;

  r := pg_temp.call_as('authenticated', v_stu, 'select to_jsonb(count(*)) from public.ved_messages');
  r2 := pg_temp.call_as('service_role', null, 'select to_jsonb(count(*)) from public.ved_sessions');
  test := '04 tables closed to browsers and to service_role (functions only)';
  pass := r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501'; detail := r::text || ' ' || r2::text; return next;

  -- ── switch ──
  update public.app_flags set value = 'off' where key = 'ved_chat';
  r := pg_temp.q(t1, null, ip1, 'question', 'What is VSAT?');
  test := '05 switched off: visitor gets OFF'; pass := r->>'code' = 'OFF'; detail := r::text; return next;

  r := pg_temp.q(t4, v_admin, null, 'greeting', 'hi');
  test := '06 switched off: an admin can still chat'; pass := r->>'code' = 'OK'; detail := r::text; return next;

  update public.app_flags set value = 'on' where key = 'ved_chat';

  -- ── request shape ──
  r := pg_temp.vb(jsonb_build_object('token_hash', t1, 'kind', 'question', 'text', 'x', 'free_used', false));
  test := '07 unknown key refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.vb(jsonb_build_object('token_hash', 'abc', 'kind', 'question', 'text', 'x'));
  r2 := pg_temp.vb(jsonb_build_object('token_hash', t1, 'kind', 'answer', 'text', 'x'));
  test := '08 bad token / student cannot send a Ved kind'; pass := r->>'code' = 'BAD_REQUEST' and r2->>'code' = 'BAD_REQUEST';
  detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.q(t1, null, ip1, 'question', '   ');
  r2 := pg_temp.q(t1, null, ip1, 'question', repeat('a', 501));
  test := '09 empty / 501-character text refused'; pass := r->>'code' = 'TEXT_LENGTH' and r2->>'code' = 'TEXT_LENGTH';
  detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.vb(jsonb_build_object('token_hash', t1, 'user_id', gen_random_uuid(), 'kind', 'question', 'text', 'x'));
  test := '10 unknown user id refused'; pass := r->>'code' = 'NOT_LOGGED_IN'; detail := r::text; return next;

  -- ── the free question and the account gate ──
  r := pg_temp.q(t1, null, ip1, 'question', E'What is VSAT?\x01');
  v_m1 := (r->>'message_id')::bigint;
  test := '11 first question is free (control characters removed)';
  pass := r->>'code' = 'OK' and (r->>'free')::boolean and r->>'text' = 'What is VSAT?' and r->'history' = '[]'::jsonb;
  detail := r::text; return next;

  r := pg_temp.vf(jsonb_build_object('message_id', v_m1, 'kind', 'answer', 'text', 'VSAT is the entrance test.'));
  test := '12 an answer without faq_id is refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.vf(jsonb_build_object('message_id', v_m1, 'kind', 'answer', 'text', 'VSAT is the entrance test.', 'faq_id', 'FAQ-001',
                                     'model', 'claude-haiku-5-5', 'usage', jsonb_build_object('input_tokens', 150, 'output_tokens', 40, 'cache_read_tokens', 4000)));
  r2 := pg_temp.vf(jsonb_build_object('message_id', v_m1, 'kind', 'answer', 'text', 'again', 'faq_id', 'FAQ-001'));
  test := '13 reply stored once; second reply ALREADY_DONE'; pass := r->>'code' = 'OK' and r2->>'code' = 'ALREADY_DONE';
  detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.q(t1, null, ip1, 'question', 'Is JEE needed?');
  v_m2 := (r->>'message_id')::bigint;
  select pending_message_id into v_id from public.ved_sessions where token_hash = t1;
  test := '14 second question asks for an account and is kept as pending';
  pass := r->>'code' = 'SIGNUP_REQUIRED' and v_id = v_m2; detail := r::text; return next;

  r := pg_temp.q(t1, null, ip1, 'greeting', 'thanks');
  test := '15 a greeting does not hit the gate'; pass := r->>'code' = 'OK' and r->>'kind' = 'greeting'; detail := r::text; return next;

  r := pg_temp.vb(jsonb_build_object('token_hash', t1, 'resume', true));
  test := '16 resume while still logged out → SIGNUP_REQUIRED'; pass := r->>'code' = 'SIGNUP_REQUIRED'; detail := r::text; return next;

  r := pg_temp.vb(jsonb_build_object('token_hash', t1, 'resume', true, 'text', 'smuggled'));
  test := '17 resume refuses a new text'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.vb(jsonb_build_object('token_hash', t1, 'user_id', v_stu, 'ip_hash', ip1, 'resume', true));
  select pending_message_id, user_id::text into v_id, v_txt from public.ved_sessions where token_hash = t1;
  test := '18 after login the pending question is answered (window joins the student, history = Q1 + A1)';
  pass := r->>'code' = 'OK' and (r->>'message_id')::bigint = v_m2 and r->>'text' = 'Is JEE needed?' and v_id is null
          and v_txt = v_stu::text and jsonb_array_length(r->'history') = 2 and r->'history'->0->>'role' = 'student'
          and r->'history'->1->>'text' = 'VSAT is the entrance test.';
  detail := r::text; return next;

  r := pg_temp.vb(jsonb_build_object('token_hash', t1, 'user_id', v_stu, 'resume', true));
  test := '19 resume twice → NOTHING_PENDING'; pass := r->>'code' = 'NOTHING_PENDING'; detail := r::text; return next;

  r := pg_temp.q(t1, v_other, ip1, 'question', 'Hostel?');
  r2 := pg_temp.q(t1, null, ip1, 'question', 'Hostel?');
  test := '20 another user / a logged-out visitor cannot use the student''s window';
  pass := r->>'code' = 'SESSION_MISMATCH' and r2->>'code' = 'SESSION_MISMATCH'; detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.q(t1, v_stu, ip1, 'question', 'Where is the Pune campus?');
  test := '21 logged-in student asks freely'; pass := r->>'code' = 'OK' and not (r->>'free')::boolean; detail := r::text; return next;

  -- ── replies must fit ──
  r := pg_temp.vf(jsonb_build_object('message_id', (r->>'message_id')::bigint, 'kind', 'fees', 'text', 'See the fee page.'));
  test := '22 a fees reply on a normal question is refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.vf(jsonb_build_object('message_id', v_m2, 'kind', 'unanswered', 'text', 'I do not have this yet.', 'usage', jsonb_build_object('tokens', 5)));
  test := '23 unknown usage key refused'; pass := r->>'code' = 'BAD_REQUEST'; detail := r::text; return next;

  r := pg_temp.vf(jsonb_build_object('message_id', v_m2, 'kind', 'unanswered', 'text', 'I do not have this yet.'));
  select count(*) into v_n from public.ved_unanswered where message_id = v_m2 and question = 'Is JEE needed?' and status = 'new';
  test := '24 unanswered reply adds one row to the admin list'; pass := r->>'code' = 'OK' and v_n = 1; detail := r::text; return next;

  r := pg_temp.vf(jsonb_build_object('message_id', 999999999999, 'kind', 'error', 'text', 'x'));
  test := '25 reply to a message that does not exist'; pass := r->>'code' = 'NOT_FOUND'; detail := r::text; return next;

  -- ── abuse and cool-down ──
  r := pg_temp.q(t2, null, ip2, 'abuse', 'some bad words');
  r2 := pg_temp.q(t2, null, ip2, 'abuse', 'more bad words');
  test := '26 strikes 1 and 2: no cool-down yet, text not stored';
  pass := r->>'code' = 'ABUSE' and r->'cooled_until' = 'null'::jsonb and r2->'cooled_until' = 'null'::jsonb
          and not exists (select 1 from public.ved_messages m join public.ved_sessions s on s.id = m.session_id
                           where s.token_hash = t2 and m.text <> '[filtered]');
  detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.q(t2, null, ip2, 'abuse', 'third time');
  r2 := pg_temp.q(t2, null, ip2, 'question', 'What is VSAT?');
  test := '27 third strike starts a 10-minute cool-down that blocks the next message';
  pass := r->>'code' = 'ABUSE' and (r->>'cooled_until')::timestamptz between now() + interval '9 minutes' and now() + interval '11 minutes'
          and r2->>'code' = 'COOL_DOWN';
  detail := r::text || ' ' || r2::text; return next;

  -- ── limits ──
  for i in 1..5 loop
    r := pg_temp.q(pg_temp.tok(), null, ip2, 'fees', 'fees?');
    exit when r->>'code' <> 'OK';
  end loop;
  r2 := pg_temp.q(pg_temp.tok(), null, ip2, 'fees', 'fees?');
  test := '28 five free questions per IP per day, the sixth asks for an account';
  pass := r->>'code' = 'OK' and r2->>'code' = 'SIGNUP_REQUIRED'; detail := r::text || ' ' || r2::text; return next;

  for i in 1..20 loop
    r := pg_temp.q(t3, null, null, 'greeting', 'hello');
    exit when r->>'code' <> 'OK';
  end loop;
  r2 := pg_temp.q(t3, null, null, 'greeting', 'hello');
  test := '29 twenty messages an hour per window, the 21st is limited';
  pass := r->>'code' = 'OK' and r2->>'code' = 'RATE_LIMITED'; detail := r::text || ' ' || r2::text; return next;

  v_n := 0;
  for i in 1..30 loop
    r := pg_temp.q(case when i <= 15 then t5 else pg_temp.tok() end, v_busy, null, 'fees', 'fees?');
    if r->>'code' = 'SESSION_MISMATCH' then exit; end if;
    if r->>'code' = 'OK' then v_n := v_n + 1; end if;
  end loop;
  r2 := pg_temp.q(pg_temp.tok(), v_busy, null, 'fees', 'fees?');
  test := '30 thirty questions a day per student, the 31st is DAILY_LIMIT';
  pass := v_n = 30 and r2->>'code' = 'DAILY_LIMIT'; detail := 'ok=' || v_n || ' ' || r2::text; return next;

  select calls into v_calls from public.ved_ai_usage where day = (now() at time zone 'Asia/Kolkata')::date;
  update public.app_flags set value = v_calls::text where key = 'ved_daily_ai_calls';
  r := pg_temp.q(pg_temp.tok(), v_stu, null, 'question', 'One more question?');
  r2 := pg_temp.q(pg_temp.tok(), v_stu, null, 'fees', 'And the fees?');
  test := '31 daily AI cap reached → BUDGET; fees links (no AI) still work';
  pass := r->>'code' = 'BUDGET' and r2->>'code' = 'OK'; detail := r::text || ' ' || r2::text; return next;

  select input_tokens, cache_read_tokens into v_n, v_calls from public.ved_ai_usage where day = (now() at time zone 'Asia/Kolkata')::date;
  test := '32 token usage added to today''s row'; pass := v_n >= 150 and v_calls >= 4000; detail := v_n || ' / ' || v_calls; return next;

  -- ── admin list ──
  r := pg_temp.call_as('authenticated', v_stu, 'select public.ved_admin_unanswered_list(''{}''::jsonb)');
  r2 := pg_temp.call_as('anon', null, 'select public.ved_admin_unanswered_list(''{}''::jsonb)');
  test := '33 admin list: student FORBIDDEN, anon refused'; pass := r->>'code' = 'FORBIDDEN' and r2->>'sqlstate' = '42501';
  detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.call_as('authenticated', v_admin, 'select public.ved_admin_unanswered_list(''{"status":"new"}''::jsonb)');
  select id into v_id from public.ved_unanswered where message_id = v_m2;
  test := '34 admin sees the unanswered question';
  pass := r->>'code' = 'OK' and exists (select 1 from jsonb_array_elements(r->'rows') x where (x->>'id')::bigint = v_id and x->>'question' = 'Is JEE needed?');
  detail := left(r::text, 300); return next;

  r := pg_temp.call_as('authenticated', v_admin, format('select public.ved_admin_unanswered_set(%L::jsonb)', jsonb_build_object('id', v_id, 'status', 'added_to_faq', 'note', 'FAQ-078')::text));
  select status || '|' || coalesce(note, '') || '|' || coalesce(handled_by::text, '') into v_txt from public.ved_unanswered where id = v_id;
  test := '35 admin marks it added to the FAQ'; pass := r->>'code' = 'OK' and v_txt = 'added_to_faq|FAQ-078|' || v_admin::text;
  detail := r::text || ' ' || v_txt; return next;

  r := pg_temp.call_as('authenticated', v_admin, format('select public.ved_admin_unanswered_set(%L::jsonb)', jsonb_build_object('id', v_id, 'status', 'done')::text));
  r2 := pg_temp.call_as('authenticated', v_stu, format('select public.ved_admin_unanswered_set(%L::jsonb)', jsonb_build_object('id', v_id, 'status', 'ignored')::text));
  test := '36 bad status refused; student cannot change it'; pass := r->>'code' = 'BAD_REQUEST' and r2->>'code' = 'FORBIDDEN';
  detail := r::text || ' ' || r2::text; return next;

  -- ── clean-up ──
  update public.ved_sessions set last_at = now() - interval '91 days' where token_hash = t2;
  update public.ved_unanswered set handled_at = now() - interval '91 days' where id = v_id;
  insert into public.ved_unanswered (question, created_at) values ('old but still new', now() - interval '200 days');
  r := pg_temp.call_as('service_role', null, 'select public.ved__cleanup()');
  r2 := (select public.ved__cleanup());
  test := '37 clean-up: service_role refused; cron run removes old windows and handled questions, keeps new ones';
  pass := r->>'sqlstate' = '42501'
          and not exists (select 1 from public.ved_sessions where token_hash = t2)
          and not exists (select 1 from public.ved_unanswered where id = v_id)
          and exists (select 1 from public.ved_unanswered where question = 'old but still new');
  detail := r::text || ' ' || r2::text; return next;

  -- ── catalog ──
  select count(*) into v_n from pg_proc pr join pg_namespace n on n.oid = pr.pronamespace
   where n.nspname = 'public' and pr.proname in ('ved_chat_begin', 'ved_chat_finish')
     and pr.prosecdef and pr.proconfig @> array['search_path=""']
     and not has_function_privilege('anon', pr.oid, 'execute')
     and not has_function_privilege('authenticated', pr.oid, 'execute')
     and has_function_privilege('service_role', pr.oid, 'execute');
  test := '38 chat functions: SECURITY DEFINER, empty search_path, service_role only'; pass := v_n = 2; detail := v_n::text; return next;

  select count(*) into v_n from pg_proc pr join pg_namespace n on n.oid = pr.pronamespace
   where n.nspname = 'public' and pr.proname in ('ved_admin_unanswered_list', 'ved_admin_unanswered_set')
     and pr.prosecdef and pr.proconfig @> array['search_path=""']
     and not has_function_privilege('anon', pr.oid, 'execute')
     and has_function_privilege('authenticated', pr.oid, 'execute');
  test := '39 admin functions: SECURITY DEFINER, empty search_path, anon refused'; pass := v_n = 2; detail := v_n::text; return next;

  select count(*) into v_n from pg_class c
   where c.relnamespace = 'public'::regnamespace
     and c.relname in ('ved_sessions', 'ved_messages', 'ved_unanswered', 'ved_ai_usage') and c.relrowsecurity
     and not exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname);
  test := '40 four tables: RLS on, no policies'; pass := v_n = 4; detail := v_n::text; return next;

  select count(*) into v_n from cron.job where jobname = 'ved-cleanup';
  test := '41 daily clean-up is scheduled'; pass := v_n = 1; detail := v_n::text; return next;

  raise exception 'ZDONE';
exception when others then
  if sqlerrm <> 'ZDONE' then
    test := 'ZZ unexpected error'; pass := false; detail := sqlstate || ' ' || sqlerrm; return next;
  end if;
end $$;

-- rows returned before ZDONE are kept; every write inside the function is rolled back by it
select * from pg_temp.run_ved_tests() order by test;
