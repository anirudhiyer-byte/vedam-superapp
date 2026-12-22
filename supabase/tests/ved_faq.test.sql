-- Ved chatbot · database tests for migration 0272 (FAQ list) — STAGING ONLY
--
-- How to run: apply 0272 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside one function call whose changes are thrown away at the end (ZDONE): nothing stays, and the
-- real FAQ rows are not changed. Test rows use ids T-… and FAQ ids far above the real ones.
-- Refuses to run unless app_flags.environment = 'staging'.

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

create or replace function pg_temp.fsave(p_uid uuid, p jsonb) returns jsonb language sql as $$
  select pg_temp.call_as('authenticated', p_uid, format('select public.ved_admin_faq_save(%L::jsonb)', p::text));
$$;
create or replace function pg_temp.fimport(p_uid uuid, p jsonb) returns jsonb language sql as $$
  select pg_temp.call_as('authenticated', p_uid, format('select public.ved_admin_faq_import(%L::jsonb)', p::text));
$$;
create or replace function pg_temp.flist(p_uid uuid, p jsonb) returns jsonb language sql as $$
  select pg_temp.call_as('authenticated', p_uid, format('select public.ved_admin_faq_list(%L::jsonb)', p::text));
$$;
create or replace function pg_temp.chat() returns jsonb language sql as $$
  select pg_temp.call_as('service_role', null, 'select public.ved_faq_for_chat()');
$$;

create or replace function pg_temp.run_ved_faq_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  v_admin uuid; v_stu uuid; r jsonb; r2 jsonb; v_n int; v_txt text; v_id text; v_id2 text; v_before int;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'STAGING ONLY: app_flags.environment is not staging';
  end if;
  v_admin := pg_temp.mk_user('vedfaq-admin@example.invalid', '+916000000961', 'Ved FAQ Admin');
  v_stu   := pg_temp.mk_user('vedfaq-student@example.invalid', '+916000000962', 'Ved FAQ Student');
  insert into public.user_roles (user_id, role) values (v_admin, 'admin');
  select count(*) into v_before from public.ved_faq;

  -- ── access ──
  r := pg_temp.call_as('anon', null, 'select public.ved_faq_for_chat()');
  r2 := pg_temp.call_as('authenticated', v_stu, 'select public.ved_faq_for_chat()');
  test := '01 ved_faq_for_chat: anon and logged-in browsers refused'; pass := r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501';
  detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.call_as('authenticated', v_admin, 'select to_jsonb(count(*)) from public.ved_faq');
  r2 := pg_temp.call_as('service_role', null, 'select to_jsonb(count(*)) from public.ved_faq');
  test := '02 table closed to browsers (even an admin) and to service_role: functions only';
  pass := r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501'; detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.call_as('anon', null, 'select public.ved_admin_faq_list(''{}''::jsonb)');
  r2 := pg_temp.flist(v_stu, '{}');
  test := '03 admin list: anon refused, student FORBIDDEN'; pass := r->>'sqlstate' = '42501' and r2->>'code' = 'FORBIDDEN';
  detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.fsave(v_stu, jsonb_build_object('question', 'Can a student add a FAQ?', 'answer', 'No.'));
  r2 := pg_temp.fimport(v_stu, jsonb_build_object('rows', jsonb_build_array(jsonb_build_object('id', 'T-1', 'question', 'q', 'answer', 'a'))));
  test := '04 a student cannot save or import'; pass := r->>'code' = 'FORBIDDEN' and r2->>'code' = 'FORBIDDEN'
    and (select count(*) from public.ved_faq) = v_before; detail := r::text || ' ' || r2::text; return next;

  -- ── add ──
  r := pg_temp.fsave(v_admin, jsonb_build_object('question', E'  Is there a   swimming pool?\x01 ', 'answer', E'Not\nyet.', 'stage', 'Campus'));
  v_id := r->>'id';
  select question || '|' || answer || '|' || stage || '|' || active || '|' || (updated_by = v_admin) into v_txt from public.ved_faq where id = v_id;
  test := '05 admin adds a FAQ: next FAQ-NNN id, text cleaned, active, who saved it';
  pass := r->>'code' = 'OK' and (r->>'created')::boolean and v_id ~ '^FAQ-[0-9]{3,}$'
          and v_id = 'FAQ-' || lpad(((select coalesce(max(public.ved__faq_sort(id)), 0) from public.ved_faq where id <> v_id) + 1)::text, 3, '0')
          and v_txt = 'Is there a swimming pool?|Not yet.|Campus|true|true';
  detail := r::text || ' ' || coalesce(v_txt, 'null'); return next;

  r := pg_temp.fsave(v_admin, jsonb_build_object('question', 'A draft with no answer yet?'));
  v_id2 := r->>'id';
  test := '06 a second add gets the following id; no answer = a draft';
  pass := r->>'code' = 'OK' and public.ved__faq_sort(v_id2) = public.ved__faq_sort(v_id) + 1
          and (select answer = '' and active from public.ved_faq where id = v_id2); detail := r::text; return next;

  -- ── what Ved gets ──
  r := pg_temp.chat();
  test := '07 Ved gets the answered FAQ, not the draft';
  pass := exists (select 1 from jsonb_array_elements(r) x where x->>'id' = v_id and x->>'answer' = 'Not yet.' and x->>'question' = 'Is there a swimming pool?')
          and not exists (select 1 from jsonb_array_elements(r) x where x->>'id' = v_id2);
  detail := left(r::text, 160); return next;

  select string_agg(x->>'id', ',' order by ord) into v_txt from jsonb_array_elements(r) with ordinality as t(x, ord);
  test := '08 the list is in FAQ number order, and only id / stage / question / answer go out';
  pass := v_txt = (select string_agg(id, ',' order by sort, id) from public.ved_faq where active and answer <> '')
          and not exists (select 1 from jsonb_array_elements(r) x, jsonb_object_keys(x) k where k not in ('id', 'stage', 'question', 'answer'));
  detail := left(coalesce(v_txt, 'null'), 120); return next;

  -- ── change / hide ──
  r := pg_temp.fsave(v_admin, jsonb_build_object('id', v_id, 'question', 'Is there a swimming pool on campus?'));
  select question || '|' || answer || '|' || stage into v_txt from public.ved_faq where id = v_id;
  test := '09 changing only the question keeps the answer and the stage';
  pass := r->>'code' = 'OK' and not (r->>'created')::boolean and v_txt = 'Is there a swimming pool on campus?|Not yet.|Campus';
  detail := r::text || ' ' || v_txt; return next;

  r := pg_temp.fsave(v_admin, jsonb_build_object('id', v_id, 'question', 'Is there a swimming pool on campus?', 'active', false));
  r2 := pg_temp.chat();
  test := '10 a hidden FAQ is not given to Ved, and is not deleted';
  pass := r->>'code' = 'OK' and not exists (select 1 from jsonb_array_elements(r2) x where x->>'id' = v_id)
          and exists (select 1 from public.ved_faq where id = v_id and not active); detail := r::text; return next;

  r := pg_temp.fsave(v_admin, jsonb_build_object('id', 'FAQ-999999', 'question', 'No such row?'));
  test := '11 saving an id that does not exist → NOT_FOUND (no row is made)';
  pass := r->>'code' = 'NOT_FOUND' and not exists (select 1 from public.ved_faq where id = 'FAQ-999999'); detail := r::text; return next;

  -- ── bad requests ──
  r := pg_temp.fsave(v_admin, jsonb_build_object('question', 'q?', 'updated_by', v_stu));
  r2 := pg_temp.fsave(v_admin, jsonb_build_object('question', 5));
  test := '12 unknown key / wrong type refused'; pass := r->>'code' = 'BAD_REQUEST' and r2->>'code' = 'BAD_REQUEST';
  detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.fsave(v_admin, jsonb_build_object('question', '   '));
  r2 := pg_temp.fsave(v_admin, jsonb_build_object('question', repeat('q', 301)));
  test := '13 empty / 301-character question refused'; pass := r->>'code' = 'QUESTION_LENGTH' and r2->>'code' = 'QUESTION_LENGTH';
  detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.fsave(v_admin, jsonb_build_object('question', 'q?', 'answer', repeat('a', 1501)));
  r2 := pg_temp.fsave(v_admin, jsonb_build_object('id', 'fees', 'question', 'q?'));
  test := '14 1501-character answer refused; the reserved ids NONE / FEES refused';
  pass := r->>'code' = 'ANSWER_LENGTH' and r2->>'code' = 'BAD_REQUEST'
          and pg_temp.fsave(v_admin, jsonb_build_object('id', 'NONE', 'question', 'q?'))->>'code' = 'BAD_REQUEST'
          and pg_temp.fsave(v_admin, jsonb_build_object('id', 'bad id!', 'question', 'q?'))->>'code' = 'BAD_REQUEST';
  detail := r::text || ' ' || r2::text; return next;

  r := pg_temp.flist(v_admin, jsonb_build_object('filter', 'everything'));
  r2 := pg_temp.flist(v_admin, jsonb_build_object('filter', 'all', 'limit', 5));
  test := '15 list: unknown filter / unknown key refused'; pass := r->>'code' = 'BAD_REQUEST' and r2->>'code' = 'BAD_REQUEST';
  detail := r::text || ' ' || r2::text; return next;

  -- ── list ──
  r := pg_temp.flist(v_admin, '{}');
  test := '16 admin list: every row, counts add up, who changed a row';
  pass := r->>'code' = 'OK' and jsonb_array_length(r->'rows') = v_before + 2
          and (r->'counts'->>'all')::int = (r->'counts'->>'live')::int + (r->'counts'->>'draft')::int + (r->'counts'->>'hidden')::int
          and exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' = v_id and x->>'updated_by' = 'vedfaq-admin@example.invalid' and (x->>'active')::boolean = false);
  detail := (r->'counts')::text; return next;

  r := pg_temp.flist(v_admin, jsonb_build_object('filter', 'draft'));
  r2 := pg_temp.flist(v_admin, jsonb_build_object('filter', 'hidden'));
  test := '17 filters: the draft is under draft, the hidden one under hidden';
  pass := exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'id' = v_id2)
          and not exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'answer' <> '')
          and exists (select 1 from jsonb_array_elements(r2->'rows') x where x->>'id' = v_id)
          and not exists (select 1 from jsonb_array_elements(r2->'rows') x where (x->>'active')::boolean);
  detail := jsonb_array_length(r->'rows') || ' drafts, ' || jsonb_array_length(r2->'rows') || ' hidden'; return next;

  -- ── import ──
  r := pg_temp.fimport(v_admin, jsonb_build_object('rows', jsonb_build_array(
         jsonb_build_object('id', 'T-NEW-1', 'question', 'New from the sheet?', 'answer', 'Yes.', 'stage', 'General'),
         jsonb_build_object('id', v_id2, 'question', 'A draft with no answer yet?', 'answer', 'Now it has one.'),
         jsonb_build_object('id', v_id, 'question', 'Is there a swimming pool on campus?', 'answer', '', 'stage', 'Campus'),
         jsonb_build_object('id', 'NONE', 'question', 'reserved', 'answer', 'x'),
         jsonb_build_object('id', 'bad id!', 'question', 'bad', 'answer', 'x'),
         jsonb_build_object('id', 'T-NOQ', 'question', '  ', 'answer', 'x'),
         jsonb_build_object('id', 'T-LONG', 'question', 'q?', 'answer', repeat('a', 1501)),
         jsonb_build_object('id', 7, 'question', 'q?'),
         'not an object')));
  test := '18 import: 1 added, 1 updated, 1 unchanged, 6 skipped (bad ids, no question, too long, wrong types)';
  pass := r->>'code' = 'OK' and (r->>'added')::int = 1 and (r->>'updated')::int = 1 and (r->>'unchanged')::int = 1 and (r->>'skipped')::int = 6;
  detail := r::text; return next;

  select answer || '|' || active into v_txt from public.ved_faq where id = v_id;
  test := '19 import: an empty answer cell does not wipe the stored answer, and a hidden row stays hidden';
  pass := v_txt = 'Not yet.|false'; detail := v_txt; return next;

  select answer || '|' || (updated_by = v_admin) into v_txt from public.ved_faq where id = v_id2;
  test := '20 import: the draft got its answer and is now given to Ved';
  pass := v_txt = 'Now it has one.|true' and exists (select 1 from jsonb_array_elements(pg_temp.chat()) x where x->>'id' = v_id2);
  detail := v_txt; return next;

  r := pg_temp.fimport(v_admin, jsonb_build_object('rows', '[]'::jsonb));
  r2 := pg_temp.fimport(v_admin, jsonb_build_object('rows', (select jsonb_agg(jsonb_build_object('id', 'T-' || g, 'question', 'q?')) from generate_series(1, 401) g)));
  test := '21 import: no rows / 401 rows / unknown key refused';
  pass := r->>'code' = 'BAD_REQUEST' and r2->>'code' = 'BAD_REQUEST'
          and pg_temp.fimport(v_admin, jsonb_build_object('rows', jsonb_build_array(jsonb_build_object('id', 'T-9', 'question', 'q?')), 'replace', true))->>'code' = 'BAD_REQUEST';
  detail := r::text || ' ' || r2::text; return next;

  -- ── catalog ──
  select count(*) into v_n from pg_proc pr join pg_namespace n on n.oid = pr.pronamespace
   where n.nspname = 'public' and pr.proname in ('ved_admin_faq_list', 'ved_admin_faq_save', 'ved_admin_faq_import')
     and pr.prosecdef and pr.proconfig @> array['search_path=""']
     and not has_function_privilege('anon', pr.oid, 'execute') and has_function_privilege('authenticated', pr.oid, 'execute');
  test := '22 admin functions: SECURITY DEFINER, empty search_path, anon refused'; pass := v_n = 3; detail := v_n::text; return next;

  select count(*) into v_n from pg_proc pr join pg_namespace n on n.oid = pr.pronamespace
   where n.nspname = 'public' and pr.proname = 'ved_faq_for_chat' and pr.prosecdef and pr.proconfig @> array['search_path=""']
     and not has_function_privilege('anon', pr.oid, 'execute') and not has_function_privilege('authenticated', pr.oid, 'execute')
     and has_function_privilege('service_role', pr.oid, 'execute');
  test := '23 ved_faq_for_chat: SECURITY DEFINER, empty search_path, service_role only'; pass := v_n = 1; detail := v_n::text; return next;

  select count(*) into v_n from pg_class c
   where c.oid = 'public.ved_faq'::regclass and c.relrowsecurity
     and not exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = 'ved_faq');
  test := '24 ved_faq: RLS on, no policies'; pass := v_n = 1; detail := v_n::text; return next;

  test := '25 the site FAQ table public.faqs is untouched (same columns, same two policies)';
  pass := (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'faqs') = 8
          and (select count(*) from pg_policies where schemaname = 'public' and tablename = 'faqs') = 2;
  detail := 'ok'; return next;

  raise exception 'ZDONE';
exception when others then
  if sqlerrm <> 'ZDONE' then
    test := 'ZZ unexpected error'; pass := false; detail := sqlstate || ' ' || sqlerrm; return next;
  end if;
end $$;

-- rows returned before ZDONE are kept; every write inside the function is rolled back by it
select * from pg_temp.run_ved_faq_tests() order by test;
