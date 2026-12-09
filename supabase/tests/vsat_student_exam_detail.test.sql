-- Tests for migration 0212 (STAGING ONLY): vsat_student_exam_detail — section-wise marks and time taken for the drawer.
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
-- Nothing is left behind: all test data is created inside a block that is rolled back with a private error code.
-- Fake data only (@example.invalid, ZZTEST names).

create or replace function pg_temp.mk_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- a student at "VSAT cleared" with the given exam_sections; returns the student's own user id
create or replace function pg_temp.mk_app(p_id text, p_sections jsonb)
returns uuid language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '-' || left(md5(random()::text), 6) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
  values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid') on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied,
                                          exam_given, exam_sections)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune', true, p_sections);
  perform public.vsat__move(p_id, 'vsat_cleared', 'active', 'zz test', 'system', null, null);
  return u;
end $$;

create or replace function pg_temp.res(p_app text, p_mock boolean, p_at timestamptz, p_raw jsonb)
returns void language sql as $$
  insert into public.vsat_exam_results (application_id, wheebox_test_id, is_mock, raw, received_at) values (p_app, 'zz-ed', p_mock, p_raw, p_at)
$$;

create or replace function pg_temp.ov(p_start text, p_end text)
returns jsonb language sql as $$ select jsonb_build_object('OVERALL', jsonb_build_object('test_start_time', p_start, 'test_end_time', p_end)) $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_role text default 'authenticated')
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_role = 'anon' then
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
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.detail(p_by uuid, p_app text)
returns jsonb language sql as $$
  select pg_temp.call_as(p_by, format('select public.vsat_student_exam_detail(%L)', p_app))
$$;

create or replace function pg_temp.run_vsat_student_exam_detail_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; cou uuid; cou2 uuid; stu uuid; r jsonb; s text; n int;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    adm := pg_temp.mk_user('zz-ed-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    cou := pg_temp.mk_user('zz-ed-cou-' || left(md5(random()::text), 6) || '@example.invalid');
    cou2 := pg_temp.mk_user('zz-ed-cou2-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (cou, 'counsellor', null), (cou2, 'counsellor', null);

    -- 1. a full result, plus an older real one and a newer mock one that must be ignored
    stu := pg_temp.mk_app('ZZT-ED-FULL', '{"Maths": "19.0", "Computer Science": 12, "Logical Reasoning": "17.0"}');
    perform pg_temp.res('ZZT-ED-FULL', false, now() - interval '3 days', pg_temp.ov('2026-12-01 09:00:00', '2026-12-01 09:30:00'));
    perform pg_temp.res('ZZT-ED-FULL', false, now() - interval '1 day', pg_temp.ov('2026-12-05 10:00:00', '2026-12-05 11:12:30')
      || jsonb_build_object('SECTIONWISE', jsonb_build_array(
           jsonb_build_object('sectionName', 'Logical Reasoning', 'markObtainInSection', '17.0', 'maximumMarkInSection', '20.0'),
           jsonb_build_object('sectionName', 'Maths', 'markObtainInSection', '19.0', 'maximumMarkInSection', '40.0'),
           jsonb_build_object('sectionName', 'Computer Science', 'markObtainInSection', '12.0', 'maximumMarkInSection', '40.0'))));
    perform pg_temp.res('ZZT-ED-FULL', true, now(), pg_temp.ov('2026-12-06 10:00:00', '2026-12-06 10:05:00'));
    insert into public.counselling_assignments (application_id, attempt_no, counsellor_id, slot_datetime) values ('ZZT-ED-FULL', 1, cou, now() + interval '1 day');

    r := pg_temp.detail(adm, 'ZZT-ED-FULL');
    t_name := t_name || text 'A1 time taken = end − start of the latest real result (mock and older ones ignored)';
    t_det := t_det || coalesce(r->>'time_taken', left(r::text, 120)); t_pass := t_pass || (r->>'time_taken' = '01:12:30');
    t_name := t_name || text 'A2 sections in the exam''s order, marks as saved, with each section''s maximum';
    s := (select string_agg((e->>'name') || '=' || (e->>'marks') || '/' || coalesce(e->>'max', '-'), ', ' order by o) from jsonb_array_elements(r->'sections') with ordinality x(e, o));
    t_det := t_det || coalesce(s, left(r::text, 120));
    t_pass := t_pass || (s = 'Logical Reasoning=17.0/20.0, Maths=19.0/40.0, Computer Science=12/40.0');

    -- 2. split hits: the newest real row has only SECTIONWISE, an older one has OVERALL
    perform pg_temp.mk_app('ZZT-ED-SPLIT', '{"Maths": "5.0"}');
    perform pg_temp.res('ZZT-ED-SPLIT', false, now() - interval '2 hours', pg_temp.ov('2026-12-05 10:00:00', '2026-12-05 10:45:05'));
    perform pg_temp.res('ZZT-ED-SPLIT', false, now() - interval '1 hour',
      jsonb_build_object('SECTIONWISE', jsonb_build_array(jsonb_build_object('sectionName', 'Maths', 'markObtainInSection', '5.0', 'maximumMarkInSection', '10.0'))));
    r := pg_temp.detail(adm, 'ZZT-ED-SPLIT');
    t_name := t_name || text 'B1 OVERALL and SECTIONWISE in separate hits: both found';
    t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r->>'time_taken' = '00:45:05' and r->'sections'->0->>'max' = '10.0' and jsonb_array_length(r->'sections') = 1);

    -- 3. a pulled result, wrapped as {result: [{...}]}
    perform pg_temp.mk_app('ZZT-ED-WRAP', '{"CS": "3.0"}');
    perform pg_temp.res('ZZT-ED-WRAP', false, now(), jsonb_build_object('status', 'success', 'result', jsonb_build_array(
      pg_temp.ov('2026-12-05 14:00:00', '2026-12-05 15:59:59') || jsonb_build_object('SECTIONWISE', jsonb_build_array(
        jsonb_build_object('sectionName', 'CS', 'markObtainInSection', '3.0', 'maximumMarkInSection', '5.0'))))));
    r := pg_temp.detail(adm, 'ZZT-ED-WRAP');
    t_name := t_name || text 'B2 a pulled (wrapped) result is read too';
    t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r->>'time_taken' = '01:59:59' and r->'sections'->0->>'max' = '5.0');

    -- 4. no Wheebox result at all: the saved marks still show, no maximum, no time
    perform pg_temp.mk_app('ZZT-ED-NORAW', '{"Maths": 7, "Bad": {"x": 1}}');
    r := pg_temp.detail(adm, 'ZZT-ED-NORAW');
    t_name := t_name || text 'C1 no stored result: marks from the application, max and time empty, a non-number mark is left empty';
    s := (select string_agg((e->>'name') || '=' || coalesce(e->>'marks', '-') || '/' || coalesce(e->>'max', '-'), ', ' order by e->>'name') from jsonb_array_elements(r->'sections') e);
    t_det := t_det || (coalesce(s, '') || ' time=' || coalesce(r->>'time_taken', 'null'));
    t_pass := t_pass || (s = 'Bad=-/-, Maths=7/-' and r->'time_taken' = 'null'::jsonb);

    -- 5. bad times: end before start, and a time that is not a real date
    perform pg_temp.mk_app('ZZT-ED-BADT', null);
    perform pg_temp.res('ZZT-ED-BADT', false, now() - interval '1 hour', pg_temp.ov('2026-12-05 11:00:00', '2026-12-05 10:00:00'));
    r := pg_temp.detail(adm, 'ZZT-ED-BADT');
    s := coalesce(r->>'time_taken', 'null') || ' sections=' || coalesce((r->'sections')::text, 'x');
    perform pg_temp.res('ZZT-ED-BADT', false, now(), pg_temp.ov('2026-13-45 10:00:00', '2026-12-05 10:00:00'));
    r := pg_temp.detail(adm, 'ZZT-ED-BADT');
    s := s || ' | ' || case when r ? 'sqlstate' then 'ERROR ' || (r->>'message') else coalesce(r->>'time_taken', 'null') end;
    t_name := t_name || text 'C2 end before start → no time; an impossible date → no time (no error); no sections → empty list';
    t_det := t_det || s; t_pass := t_pass || (s = 'null sections=[] | null');

    -- 6. access
    r := pg_temp.detail(cou, 'ZZT-ED-FULL');
    t_name := t_name || text 'D1 the assigned counsellor sees it'; t_det := t_det || left(r::text, 80); t_pass := t_pass || (r->>'time_taken' = '01:12:30');
    r := pg_temp.detail(cou2, 'ZZT-ED-FULL');
    t_name := t_name || text 'D2 a counsellor not assigned to the student cannot'; t_det := t_det || left(r::text, 80); t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.detail(stu, 'ZZT-ED-FULL');
    t_name := t_name || text 'D3 the student cannot'; t_det := t_det || left(r::text, 80); t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(null, format('select public.vsat_student_exam_detail(%L)', 'ZZT-ED-FULL'), 'anon');
    t_name := t_name || text 'D4 not callable without login'; t_det := t_det || left(r::text, 80); t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(adm, 'select public.vsat_student_exam_detail(null)');
    s := r->>'message';
    r := pg_temp.call_as(adm, format('select public.vsat_student_exam_detail(%L)', repeat('x', 65)));
    s := s || ' | ' || (r->>'message');
    r := pg_temp.detail(adm, 'ZZT-ED-NOBODY');
    s := s || ' | ' || (r->>'message');
    t_name := t_name || text 'D5 empty / too long id refused; unknown student = FORBIDDEN (nothing leaks)'; t_det := t_det || s;
    t_pass := t_pass || (s = 'BAD_VALUE: application_id | BAD_VALUE: application_id | FORBIDDEN');

    -- 7. security shape
    select has_function_privilege('anon', p.oid, 'execute')::text || '/' || has_function_privilege('authenticated', p.oid, 'execute')::text
           || '/' || p.prosecdef::text || '/' || p.provolatile::text || '/' || coalesce(array_to_string(p.proconfig, ','), '-') into s
      from pg_proc p where p.oid = 'public.vsat_student_exam_detail(text)'::regprocedure;
    t_name := t_name || text 'E1 no anon, signed-in yes, definer, read-only (stable), empty search_path'; t_det := t_det || s;
    t_pass := t_pass || (s = 'false/true/true/s/search_path=""');
    select count(*) into n from pg_indexes where schemaname = 'public' and indexname = 'vsat_exam_results_app_idx';
    t_name := t_name || text 'E2 the per-student index exists'; t_det := t_det || n::text; t_pass := t_pass || (n = 1);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, left(detail, 160) as detail from pg_temp.run_vsat_student_exam_detail_tests();
