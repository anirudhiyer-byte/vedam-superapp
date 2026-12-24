-- VSAT Counselling Evaluation · the "Enrolled" number for the Enrolled card — tests for migration 0278 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- 0. the live function is 0278's, with the same guards as before · A. the count · B. campus filter and campus scope
-- C. the real path (enrollment fee approved → stage Enrolled → the card) and the status · D. other VSATs, the list, leaving
-- the stage · E. nothing else changed · F. access.
--
-- Nothing is left behind: all test data is created inside a block that is rolled back with a private error code at
-- the end. Fake data only (@example.invalid, ZZTEST names).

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

-- a student of VSAT p_date, moved as the system to p_stage (same shape as the 0184 tests)
create or replace function pg_temp.mk_app(p_id text, p_campus text, p_date uuid, p_stage text)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '@example.invalid'); s text;
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage) values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid')
  on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id,
    class10_year, class10_percentage, class10_maths_percentage, class12_year, class12_percentage, class12_maths_percentage,
    marks_physics_12, marks_chemistry_12, marks_maths_12, jee_registered, entrance_percentile, jee_main_maths_percentile,
    exam_percentile, exam_obtained_marks, exam_max_marks, vps_score)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', p_campus, p_date,
    2024, 90, 85, 2026, 80, 70, 70, 70, 70, false, null, null, 80, 40, 50, 8.43);
  update public.application_manager set exam_given = true where application_id = p_id;
  foreach s in array array['vsat_cleared', 'interview_scheduled', 'interviewed', 'pi_cleared'] loop
    perform public.vsat__move(p_id, s, 'active', 'zz test', 'system', null, null);
    exit when s = p_stage;
  end loop;
  return p_id;
end $$;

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

create or replace function pg_temp.rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select to_jsonb(public.%I(%L::jsonb))', p_fn, p::text) $$;

create or replace function pg_temp.run_vsat_counselling_enrolled_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; adm_pune uuid; c1 uuid; d uuid; d2 uuid;
  p1 text; p2 text; p3 text; p4 text; g1 text; v1 text; x1 text;
  r jsonb; r0 jsonb; s text; n int;
  pune text := 'Ajeenkya DY Patil University — Pune'; ggn text := 'Sushant University — Gurugram';
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zztest-0278-adm@example.invalid');
    adm_pune := pg_temp.mk_user('zztest-0278-admpune@example.invalid');
    c1 := pg_temp.mk_user('zztest-0278-cou1@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (adm, 'admissions', null), (adm_pune, 'admissions', 'pune'), (c1, 'counsellor', null);
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
    values ('ZZTEST 0278 VSAT', 'zz-0278', current_date, now(), now() + interval '2 hours') returning id into d;
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
    values ('ZZTEST 0278 OTHER VSAT', 'zz-0278b', current_date, now(), now() + interval '2 hours') returning id into d2;
    p1 := pg_temp.mk_app('ZZT-0278-P1', pune, d, 'pi_cleared');
    p2 := pg_temp.mk_app('ZZT-0278-P2', pune, d, 'pi_cleared');
    p3 := pg_temp.mk_app('ZZT-0278-P3', pune, d, 'pi_cleared');
    p4 := pg_temp.mk_app('ZZT-0278-P4', pune, d, 'pi_cleared');
    g1 := pg_temp.mk_app('ZZT-0278-G1', ggn, d, 'pi_cleared');
    v1 := pg_temp.mk_app('ZZT-0278-V1', pune, d, 'vsat_cleared');   -- has not reached counselling
    x1 := pg_temp.mk_app('ZZT-0278-X1', pune, d2, 'pi_cleared');   -- another VSAT

    -- ── 0. the function ──
    t_name := t_name || text '0 the live function is the 0278 one: security definer, empty search_path, stable, signed-in only (not anon)';
    select string_agg(x.why, ', ') into s
      from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
      cross join lateral (values
        (case when position('0278' in pg_get_functiondef(p.oid)) = 0 then 'not the 0278 body' end),
        (case when not p.prosecdef then 'not security definer' end),
        (case when p.proconfig is distinct from array['search_path=""'] then 'search_path not empty' end),
        (case when p.provolatile <> 's' then 'not stable' end),
        (case when has_function_privilege('anon', p.oid, 'execute') then 'anon can run it' end),
        (case when not has_function_privilege('authenticated', p.oid, 'execute') then 'signed-in users cannot run it' end)) x(why)
     where ns.nspname = 'public' and p.proname = 'vsat_counselling_analysis' and x.why is not null;
    t_det := t_det || coalesce(s, 'ok'); t_pass := t_pass || (s is null);

    -- ── A. the count ──
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d)));
    r0 := r;
    t_name := t_name || text 'A nobody has enrolled yet: Enrolled is 0 (a number, not empty); 5 students reached counselling';
    t_det := t_det || left((r - 'list')::text, 300);
    t_pass := t_pass || coalesce(jsonb_typeof(r->'enrolled') = 'number' and (r->>'enrolled')::int = 0 and (r->>'students')::int = 5, false);

    perform public.vsat__move(p1, 'enrolled', 'active', 'zz test', 'system', null, null);
    perform public.vsat__move(g1, 'enrolled', 'active', 'zz test', 'system', null, null);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d)));
    t_name := t_name || text 'A two students at stage Enrolled (one Pune, one Gurugram): Enrolled is 2; Reached counselling stays 5';
    t_det := t_det || format('enrolled %s, students %s', r->>'enrolled', r->>'students');
    t_pass := t_pass || coalesce((r->>'enrolled')::int = 2 and (r->>'students')::int = 5, false);

    -- ── B. campus filter and campus scope ──
    s := '';
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d, 'campus', 'pune')));
    s := s || format('pune %s of %s', r->>'enrolled', r->>'students') || ' | ';
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d, 'campus', 'gurugram')));
    s := s || format('gurugram %s of %s', r->>'enrolled', r->>'students');
    t_name := t_name || text 'B the campus filter: Pune 1 enrolled of 4, Gurugram 1 enrolled of 1';
    t_det := t_det || s; t_pass := t_pass || (s = 'pune 1 of 4 | gurugram 1 of 1');
    r := pg_temp.call_as(adm_pune, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d)));
    t_name := t_name || text 'B a Pune-only admissions member gets Pune''s enrolled student only (1 of 4), not Gurugram''s';
    t_det := t_det || format('enrolled %s, students %s', r->>'enrolled', r->>'students');
    t_pass := t_pass || coalesce((r->>'enrolled')::int = 1 and (r->>'students')::int = 4, false);

    -- ── C. the real path, and the status ──
    update public.application_manager set enrollment_stage = 'approved' where application_id = p2;
    select vp.stage into s from public.vsat_pipeline vp where vp.application_id = p2;
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d)));
    t_name := t_name || text 'C enrollment fee approved → the system moves the student to Enrolled → the card counts them (3)';
    t_det := t_det || format('stage %s, enrolled %s', s, r->>'enrolled');
    t_pass := t_pass || coalesce(s = 'enrolled' and (r->>'enrolled')::int = 3, false);

    perform public.vsat__move(p1, 'enrolled', 'on_hold', 'zz test', 'system', null, null);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d)));
    t_name := t_name || text 'C an enrolled student put on hold still counts (the fee is paid; the status is not looked at)';
    t_det := t_det || format('enrolled %s, students %s', r->>'enrolled', r->>'students');
    t_pass := t_pass || coalesce((r->>'enrolled')::int = 3 and (r->>'students')::int = 5, false);

    -- ── D. other VSATs, the list, leaving the stage ──
    perform public.vsat__move(x1, 'enrolled', 'active', 'zz test', 'system', null, null);
    s := '';
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d)));
    s := s || format('this VSAT %s', r->>'enrolled') || ' | ';
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d2)));
    s := s || format('other VSAT %s of %s', r->>'enrolled', r->>'students');
    t_name := t_name || text 'D another VSAT''s enrolled student is not counted here (still 3); that VSAT shows its own (1 of 1)';
    t_det := t_det || s; t_pass := t_pass || (s = 'this VSAT 3 | other VSAT 1 of 1');

    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d)));
    select count(*) into n from jsonb_array_elements(r->'list') e where e->>'stage' = 'enrolled';
    t_name := t_name || text 'D the card equals the Students list (rows whose stage is Enrolled), and is never more than Reached counselling';
    t_det := t_det || format('card %s, list rows %s, students %s', r->>'enrolled', n, r->>'students');
    t_pass := t_pass || coalesce((r->>'enrolled')::int = n and (r->>'enrolled')::int <= (r->>'students')::int
                                 and not exists (select 1 from jsonb_array_elements(r->'list') e where e->>'application_id' = v1), false);

    perform public.vsat__move(g1, 'offer_cancelled', 'active', 'zz test', 'system', null, null);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d)));
    t_name := t_name || text 'D a student moved off Enrolled (offer cancelled) leaves the count (2) but stays in Reached counselling (5)';
    t_det := t_det || format('enrolled %s, students %s', r->>'enrolled', r->>'students');
    t_pass := t_pass || coalesce((r->>'enrolled')::int = 2 and (r->>'students')::int = 5, false);

    -- ── E. nothing else changed ──
    select string_agg(k, ',' order by k) into s from jsonb_object_keys(r) k;
    t_name := t_name || text 'E the answer has the 13 keys it always had plus "enrolled", nothing else';
    t_det := t_det || coalesce(s, 'none');
    t_pass := t_pass || (s = 'arpu,booked,campus,campuses,counselled,enrolled,exam_date_id,feedback,list,mode,scholarship,status,students,vsat');
    t_name := t_name || text 'E every other number is the same as before anyone enrolled (only "enrolled" and the list''s stages moved)';
    t_det := t_det || left((r - 'list')::text, 300);
    t_pass := t_pass || coalesce((r - 'enrolled' - 'list') = (r0 - 'enrolled' - 'list'), false);

    -- ── F. access ──
    r := pg_temp.call_as(c1, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d)));
    t_name := t_name || text 'F a counsellor is refused'; t_det := t_det || r::text; t_pass := t_pass || coalesce(r->>'message' = 'FORBIDDEN', false);
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d)), 'anon');
    t_name := t_name || text 'F signed out → refused'; t_det := t_det || r::text; t_pass := t_pass || coalesce(r->>'sqlstate' = '42501', false);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_analysis', jsonb_build_object('exam_date_id', d, 'enrolled', 99)));
    t_name := t_name || text 'F the number cannot be sent in from the browser (unknown key refused)';
    t_det := t_det || r::text; t_pass := t_pass || coalesce(r->>'message' = 'UNKNOWN_KEY: enrolled', false);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_vsat_counselling_enrolled_tests();
