-- Tests for migration 0218 (STAGING ONLY): the profile analyser sends the VSAT score and section marks with their real
-- maximums ("101 out of 200", "Maths: 35 out of 80; …"), not the old "correct answers out of 50".
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP, AFTER 0218 is applied.
-- The last statement returns one row per test: test | pass | detail.
--
-- A. shape and rights · B. a new-paper student (latest real Wheebox result, mock ignored, pulled-result wrapper) · C. an
-- old-paper student and a student without an exam · D. end to end through vsat_profile_start · E. rollback and re-apply
-- · F. production's body (0085: the fields inline in vsat_profile_start) is patched the same way.
-- Nothing is left behind: everything happens inside a block that is rolled back with a private error code. The texts of
-- 0218, its rollback and 0085's vsat_profile_start below are copied from the files when this file was made (copy them again
-- when one of them changes). Fake data only (@example.invalid, ZZTEST).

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

-- a student at "VSAT cleared" with the given marks and section marks
create or replace function pg_temp.mk_app(p_id text, p_obt numeric, p_max numeric, p_sections jsonb)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '-' || left(md5(random()::text), 6) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
  values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid') on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied,
                                          exam_given, exam_obtained_marks, exam_max_marks, exam_sections)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune',
          p_obt is not null, p_obt, p_max, p_sections);
  perform public.vsat__move(p_id, 'vsat_cleared', 'active', 'zz test', 'system', null, null);
  return p_id;
end $$;

-- a Wheebox result with the given section maximums (Maths, Logical Reasoning, Computer Science, in that order)
create or replace function pg_temp.res(p_app text, p_mock boolean, p_at timestamptz, p_m text, p_l text, p_c text, p_wrap boolean default false)
returns void language plpgsql as $$
declare sw jsonb := jsonb_build_array(
  jsonb_build_object('sectionName', 'Maths', 'markObtainInSection', '35.0', 'maximumMarkInSection', p_m),
  jsonb_build_object('sectionName', 'Logical Reasoning', 'markObtainInSection', '35.0', 'maximumMarkInSection', p_l),
  jsonb_build_object('sectionName', 'Computer Science', 'markObtainInSection', '31.0', 'maximumMarkInSection', p_c));
begin
  insert into public.vsat_exam_results (application_id, wheebox_test_id, is_mock, raw, received_at)
  values (p_app, 'zz-ps', p_mock, case when p_wrap then jsonb_build_object('result', jsonb_build_array(jsonb_build_object('SECTIONWISE', sw)))
                                       else jsonb_build_object('SECTIONWISE', sw) end, p_at);
end $$;

-- one field's value from a field list ([label, value] pairs)
create or replace function pg_temp.fv(p_fields jsonb, p_label text)
returns text language sql as $$ select (select x->>1 from jsonb_array_elements(coalesce(p_fields, '[]'::jsonb)) x where x->>0 = p_label limit 1) $$;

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
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.fmd5(p_sig text)
returns text language sql as $$ select case when to_regprocedure(p_sig) is null then '-' else md5(pg_get_functiondef(to_regprocedure(p_sig))) end $$;

create or replace function pg_temp.run_vsat_0218_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; cou uuid; r jsonb; f jsonb; s text; n int; a1 text; a2 text; a3 text; a4 text;
  up_fields text; up_start text; up_acl text; rb_fields text;
  l21 text := 'VSAT Score (marks obtained, out of the maximum marks)';
  l23 text := 'VSAT section marks (each out of its section maximum)';
  mig text := $zz$-- 0218 · VSAT profile analyser: the VSAT score and section marks with their real maximums — STAGING FIRST
--
-- Problem (10 Dec 2026, Joyjeet's counselling profile): the AI wrote "the score is recorded as 101 out of 50, which is
-- impossible". The student data said "VSAT Obtained Score (correct answers out of 50)" — the old 50-question VSAT — but
-- the current VSAT is in marks out of 200 (101 / 200 = 50.5 %, sections 35 + 35 + 31). The data was right; the label was not.
--
-- Change (the AI's student data only; nothing stored changes):
--   field 21  "VSAT Score (marks obtained, out of the maximum marks)"  →  "101 out of 200" (exam_obtained_marks out of
--             exam_max_marks; just the marks when the maximum is unknown)
--   field 23  "VSAT section marks (each out of its section maximum)"   →  "Maths: 35 out of 80; Logical Reasoning: …"
--             the marks saved on the application (exam_sections), each with its maximum from the student's latest real
--             (not mock) Wheebox result (SECTIONWISE maximumMarkInSection, as the drawer shows since 0212), in the exam's
--             order; a section without a known maximum shows its marks only. Before: the raw exam_sections JSON.
--   vsat__profile_sections(app)  NEW · private helper for field 23 (closed to browsers).
-- The field list lives in vsat__profile_fields (staging, 0191) or inline in vsat_profile_start (production, 0085). Each of
-- the two that holds the old lines is patched in place: both lines must occur exactly once in it, otherwise nothing is
-- applied. At the end no function may still hold the old "out of 50" label. Running this file again changes nothing.
-- The AI instructions get the matching rule in src/lib/vsat/profile-prompt.ts (same release).
--
-- Release A note: 0173 / 0191 restate these functions with the old lines, so 0218 runs after them (it is numbered after).
-- Security: the helper is SECURITY DEFINER, search_path '', STABLE (no writes), revoked from public / anon / authenticated.
-- The patched functions keep their grants (create or replace).
-- Rollback: supabase/rollback/0218_vsat_profile_vsat_scale_down.sql
-- Tests:    supabase/tests/vsat_profile_vsat_scale.test.sql

-- ═════════════ 1. section marks with their maximums (private) ═════════════

create or replace function public.vsat__profile_sections(p_app text)
returns text language sql stable security definer set search_path to '' as $$
  with es as (
    -- the section marks saved on the application (what the tables and the drawer show)
    select e.key, btrim(e.value #>> '{}') val
      from public.application_manager am
     cross join lateral jsonb_each(case when jsonb_typeof(am.exam_sections) = 'object' then am.exam_sections else '{}'::jsonb end) e
     where am.application_id = p_app and jsonb_typeof(e.value) in ('number', 'string') and btrim(e.value #>> '{}') <> ''
  ), sw as (
    -- the latest real result that has the section list (a pulled result is wrapped as {result: [{...}]})
    select s.a
      from public.vsat_exam_results x
     cross join lateral (select case when jsonb_typeof(x.raw->'result') = 'array' then x.raw->'result'->0 else x.raw end r) rt
     cross join lateral (select rt.r->'SECTIONWISE' a) s
     where x.application_id = p_app and not x.is_mock and jsonb_typeof(s.a) = 'array'
     order by x.received_at desc nulls last
     limit 1
  ), mx as (
    select distinct on (btrim(w.e->>'sectionName')) btrim(w.e->>'sectionName') name, btrim(w.e->>'maximumMarkInSection') mx, w.o ord
      from sw cross join lateral jsonb_array_elements(sw.a) with ordinality w(e, o)
     where jsonb_typeof(w.e) = 'object' and btrim(coalesce(w.e->>'sectionName', '')) <> ''
     order by btrim(w.e->>'sectionName'), w.o
  )
  select string_agg(es.key || ': ' || regexp_replace(es.val, '\.0+$', '')
                    || case when mx.mx ~ '^\d+(\.\d+)?$' then ' out of ' || regexp_replace(mx.mx, '\.0+$', '') else '' end,
                    '; ' order by coalesce(mx.ord, 1000000), es.key)
    from es left join mx on mx.name = es.key
$$;
revoke all on function public.vsat__profile_sections(text) from public, anon, authenticated;

-- ═════════════ 2. the two field lines (patched in place) ═════════════

create or replace function pg_temp.vsat_0218_patch(p_fn text, p_pairs text[][])
returns text language plpgsql as $$
declare fn regprocedure := to_regprocedure(p_fn); d text; m text; i int; n int; hits int := 0;
begin
  if fn is null then return format('%s: not here, skipped', p_fn); end if;
  d := pg_get_functiondef(fn);
  m := md5(d);
  for i in 1 .. array_length(p_pairs, 1) loop
    if position(p_pairs[i][1] in d) > 0 then hits := hits + 1; end if;
  end loop;
  if hits = 0 then
    if position(p_pairs[1][2] in d) > 0 and position(p_pairs[2][2] in d) > 0 then
      return format('%s: already shows the real maximums (md5 %s), left alone', p_fn, m);
    end if;
    return format('%s: has no VSAT score fields, left alone', p_fn);
  end if;
  for i in 1 .. array_length(p_pairs, 1) loop
    n := (length(d) - length(replace(d, p_pairs[i][1], ''))) / length(p_pairs[i][1]);
    if n <> 1 then raise exception '0218: % (md5 %) — line % found % times (must be once)', p_fn, m, i, n; end if;
    d := replace(d, p_pairs[i][1], p_pairs[i][2]);
  end loop;
  execute d;
  return format('%s: patched (md5 %s → %s)', p_fn, m, md5(pg_get_functiondef(fn)));
end $$;

do $fields$
declare
  pairs text[][] := array[
    array[$o$(21, 'VSAT Obtained Score (correct answers out of 50)', am.exam_obtained_marks::text),$o$,
          $n$(21, 'VSAT Score (marks obtained, out of the maximum marks)', case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),$n$],
    array[$o$(23, 'VSAT section scores and time taken', case when am.exam_sections is not null and am.exam_sections::text not in ('null', '{}', '[]') then am.exam_sections::text end),$o$,
          $n$(23, 'VSAT section marks (each out of its section maximum)', public.vsat__profile_sections(am.application_id)),$n$]];
  left_old int;
begin
  raise notice '%', pg_temp.vsat_0218_patch('public.vsat__profile_fields(text)', pairs);
  raise notice '%', pg_temp.vsat_0218_patch('public.vsat_profile_start(text)', pairs);
  select count(*) into left_old from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
     and pg_get_functiondef(p.oid) like '%VSAT Obtained Score (correct answers out of 50)%';
  if left_old > 0 then raise exception '0218: % function(s) still send the old "out of 50" label', left_old; end if;
  if not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
                    and pg_get_functiondef(p.oid) like '%VSAT Score (marks obtained, out of the maximum marks)%') then
    raise exception '0218: no profile field function found to patch';
  end if;
end $fields$;

drop function pg_temp.vsat_0218_patch(text, text[][]);
$zz$;
  rb text := $zz$-- Rollback of 0218 (VSAT profile analyser: the VSAT score and section marks with their real maximums)
--
-- Puts the two old field lines back ("VSAT Obtained Score (correct answers out of 50)" and the raw section JSON) in
-- whichever function holds the new ones (vsat__profile_fields on staging, vsat_profile_start on production), then drops
-- the private helper vsat__profile_sections. Each new line must occur exactly once, otherwise nothing is changed. Grants
-- stay as they are (create or replace). Nothing stored changes. Running this file twice changes nothing the second time.

create or replace function pg_temp.vsat_0218_unpatch(p_fn text, p_pairs text[][])
returns text language plpgsql as $$
declare fn regprocedure := to_regprocedure(p_fn); d text; m text; i int; n int; hits int := 0;
begin
  if fn is null then return format('%s: not here, skipped', p_fn); end if;
  d := pg_get_functiondef(fn);
  m := md5(d);
  for i in 1 .. array_length(p_pairs, 1) loop
    if position(p_pairs[i][2] in d) > 0 then hits := hits + 1; end if;
  end loop;
  if hits = 0 then return format('%s: has no 0218 lines (md5 %s), left alone', p_fn, m); end if;
  for i in 1 .. array_length(p_pairs, 1) loop
    n := (length(d) - length(replace(d, p_pairs[i][2], ''))) / length(p_pairs[i][2]);
    if n <> 1 then raise exception '0218 rollback: % (md5 %) — line % found % times (must be once)', p_fn, m, i, n; end if;
    d := replace(d, p_pairs[i][2], p_pairs[i][1]);
  end loop;
  execute d;
  return format('%s: put back (md5 %s → %s)', p_fn, m, md5(pg_get_functiondef(fn)));
end $$;

do $fields$
declare
  pairs text[][] := array[
    array[$o$(21, 'VSAT Obtained Score (correct answers out of 50)', am.exam_obtained_marks::text),$o$,
          $n$(21, 'VSAT Score (marks obtained, out of the maximum marks)', case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),$n$],
    array[$o$(23, 'VSAT section scores and time taken', case when am.exam_sections is not null and am.exam_sections::text not in ('null', '{}', '[]') then am.exam_sections::text end),$o$,
          $n$(23, 'VSAT section marks (each out of its section maximum)', public.vsat__profile_sections(am.application_id)),$n$]];
begin
  raise notice '%', pg_temp.vsat_0218_unpatch('public.vsat__profile_fields(text)', pairs);
  raise notice '%', pg_temp.vsat_0218_unpatch('public.vsat_profile_start(text)', pairs);
end $fields$;

drop function pg_temp.vsat_0218_unpatch(text, text[][]);

drop function if exists public.vsat__profile_sections(text);
$zz$;
  prod_start text := $zz$create or replace function public.vsat_profile_start(p_application_id text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  vp public.vsat_pipeline; am public.application_manager; ia public.interview_assignments; ca public.counselling_assignments;
  v_campus text; run uuid; f jsonb; iv_name text; vsat_pct numeric;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if p_application_id is null or char_length(p_application_id) > 64 then raise exception 'BAD_VALUE: application_id' using errcode = '22023'; end if;
  select * into vp from public.vsat_pipeline where application_id = p_application_id;
  if not found then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  select * into am from public.application_manager where application_id = p_application_id;
  v_campus := public.vsat__campus_key(am.campus_applied);
  if not public.vsat__can_manage(v_campus) and not public.vsat__is_assigned('counsellor', p_application_id, vp.attempt_no) then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  select * into ca from public.counselling_assignments c
   where c.application_id = p_application_id and c.attempt_no = vp.attempt_no order by c.created_at desc limit 1;
  if not found then raise exception 'NEEDS_COUNSELLOR' using errcode = '22023'; end if;

  -- limits: 30 runs per user per hour; one run per student at a time (2 minutes)
  if (select count(*) from public.vsat_profile_runs r where r.user_id = auth.uid() and r.created_at > now() - interval '1 hour') >= 30 then
    raise exception 'RATE_LIMITED' using errcode = '54000';
  end if;
  if exists (select 1 from public.vsat_profile_runs r where r.application_id = p_application_id and r.status = 'started'
               and r.created_at > now() - interval '2 minutes') then
    raise exception 'IN_PROGRESS' using errcode = '55006';
  end if;

  select * into ia from public.interview_assignments a
   where a.application_id = p_application_id and a.attempt_no = vp.attempt_no order by a.created_at desc limit 1;
  select coalesce(p.full_name, p.email) into iv_name from public.profiles p where p.id = ia.interviewer_id;
  vsat_pct := case when am.exam_max_marks > 0 then round(am.exam_obtained_marks / am.exam_max_marks * 100, 2) end;

  -- the sheet's fields (first + last name as one, country left out: not stored; labels as in the sheet, scales added
  -- where the sheet notes them); empty ones are skipped. No email, phone or address.
  select coalesce(jsonb_agg(jsonb_build_array(x.label, x.val) order by x.n), '[]'::jsonb) into f
    from (values
      (1,  'Name', am.registered_name),
      (2,  'Gender', am.gender),
      (3,  'DOB', am.date_of_birth::text),
      (4,  'Campus Preference', am.campus_applied),
      (5,  'State', am.state),
      (6,  'City', am.city),
      (7,  'Year Of Passing 10th Class', am.class10_year::text),
      (8,  'Class 10th Percentage', am.class10_percentage::text),
      (9,  'Math Score In Xth/SSC', am.class10_maths_percentage::text),
      (10, 'Year Of Passing 12th Class', am.class12_year::text),
      (11, 'Score / Slabs (12th)', am.class12_percentage::text),
      (12, 'Math Score In XIIth', am.class12_maths_percentage::text),
      (13, 'PCM marks in 12th (Physics / Chemistry / Maths)',
           case when coalesce(am.marks_physics_12, am.marks_chemistry_12, am.marks_maths_12) is not null
                then concat_ws(' / ', am.marks_physics_12, am.marks_chemistry_12, am.marks_maths_12) end),
      (14, 'Registered For JEE Mains', case am.jee_registered when true then 'Yes' when false then 'No' end),
      (15, 'When Did You Appear For JEE Mains', am.jee_appeared_when::text),
      (16, 'JEE Mains Percentile', coalesce(ia.jee_pct, case when am.jee_registered then am.entrance_percentile end)::text),
      (17, 'JEE Mains Maths Percentile', coalesce(ia.jee_maths_pct, case when am.jee_registered then am.jee_main_maths_percentile end)::text),
      (18, 'Studied Computer Science', case am.studied_cs when true then 'Yes' when false then 'No' end),
      (19, 'Computer Science Experience', am.cs_experience::text),
      (20, 'VPS (out of 10)', am.vps_score::text),
      (21, 'VSAT Obtained Score (correct answers out of 50)', am.exam_obtained_marks::text),
      (22, 'VSAT Percentage', vsat_pct::text),
      (23, 'VSAT section scores and time taken', case when am.exam_sections is not null and am.exam_sections::text not in ('null', '{}', '[]') then am.exam_sections::text end),
      (24, 'Interview Score (out of 5)', ia.weighted_avg::text),
      (25, 'Interviewer Name', iv_name),
      (26, 'Fathers Occupation', am.father_occupation),
      (27, 'Mothers Occupation', am.mother_occupation),
      (28, 'Communication & Behavioural Skills (out of 5)', ia.rubric_behavioural::text),
      (29, 'Behavioural & Communication — Remarks', ia.remarks->>'communication'),
      (30, 'Guesstimate & Logical Reasoning (out of 5)', ia.rubric_math::text),
      (31, 'Cheating seen while solving questions', case ia.cheating_seen when true then 'Yes' when false then 'No' end),
      (32, 'Passion & Motivation for Computer Science (out of 5)', ia.rubric_passion::text),
      (33, 'Passion & Motivation for CS — Remarks', ia.remarks->>'passion'),
      (34, 'Achievements & Extracurricular Activities (out of 5)', ia.rubric_achievements::text),
      (35, 'National-level certificate asked to be shared', case ia.cert_asked when true then 'Yes' when false then 'No' end),
      (36, 'Achievement & Extracurricular — Remarks', ia.remarks->>'achievements'),
      (37, 'Why This Program? (out of 5)', ia.rubric_why_program::text),
      (38, 'Why This Program — Remarks', ia.remarks->>'why_program'),
      (39, 'Guesstimate & Logical Reasoning — Remarks', ia.remarks->>'logic'),
      (40, 'Financial Capability (High: ₹15L+ a year; Medium: ₹6–15L; Low: under ₹6L)', initcap(ia.financial_capability)),
      (41, 'Why? (Financial explanation)', ia.financial_reason),
      (42, 'Why should Vedam accept your application and what could the batch learn from you?', ia.why_accept),
      (43, 'Scholarship Awarded (%)', coalesce(ca.actual_pct, ca.scholarship_pct)::text),
      (44, 'Final Verdict', coalesce(ia.interviewer_verdict, ia.result))
    ) x(n, label, val)
   where x.val is not null and btrim(x.val) <> '';

  insert into public.vsat_profile_runs (application_id, attempt_no, user_id) values (p_application_id, vp.attempt_no, auth.uid())
  returning id into run;
  return jsonb_build_object('run_id', run, 'fields', f);
end $$;$zz$;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    up_fields := pg_temp.fmd5('public.vsat__profile_fields(text)'); up_start := pg_temp.fmd5('public.vsat_profile_start(text)');
    select coalesce(array_to_string(p.proacl, ','), 'default') into up_acl from pg_proc p where p.oid = 'public.vsat__profile_fields(text)'::regprocedure;
    adm := pg_temp.mk_user('zz-18-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    cou := pg_temp.mk_user('zz-18-cou-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (cou, 'counsellor', null);

    -- ── A. shape and rights ──
    select has_function_privilege('anon', p.oid, 'execute')::text || '/' || has_function_privilege('authenticated', p.oid, 'execute')::text
           || '/' || p.prosecdef::text || '/' || p.provolatile::text || '/' || coalesce(array_to_string(p.proconfig, ','), '-') into s
      from pg_proc p where p.oid = 'public.vsat__profile_sections(text)'::regprocedure;
    t_name := t_name || text 'A1 the new helper is closed to browsers: definer, stable, empty search_path'; t_det := t_det || (coalesce(s, '-'));
    t_pass := t_pass || (s = 'false/false/true/s/search_path=""');
    select count(*) into n from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
       and pg_get_functiondef(p.oid) like '%VSAT Obtained Score (correct answers out of 50)%';
    t_name := t_name || text 'A2 no function still sends the old "correct answers out of 50" label'; t_det := t_det || (n::text);
    t_pass := t_pass || (n = 0);

    -- ── B. a new-paper student (marks out of 200) ──
    a1 := pg_temp.mk_app('ZZT-18-A1', 101, 200, '{"Maths": 35, "Logical Reasoning": 35, "Computer Science": 31}');
    perform pg_temp.res(a1, false, now() - interval '3 days', '70.0', '70.0', '60.0');   -- an older real result
    perform pg_temp.res(a1, false, now() - interval '1 day', '80.0', '60.0', '60.0');    -- the latest real result
    perform pg_temp.res(a1, true, now(), '5.0', '5.0', '5.0');                           -- a newer mock: never used
    f := public.vsat__profile_fields(a1);
    t_name := t_name || text 'B1 the VSAT score goes as marks out of the paper''s maximum'; t_det := t_det || (coalesce(pg_temp.fv(f, l21), '-'));
    t_pass := t_pass || (pg_temp.fv(f, l21) = '101 out of 200');
    t_name := t_name || text 'B2 each section goes with its maximum from the latest real result, in the exam''s order (mock and older ignored)';
    t_det := t_det || (coalesce(pg_temp.fv(f, l23), '-'));
    t_pass := t_pass || (pg_temp.fv(f, l23) = 'Maths: 35 out of 80; Logical Reasoning: 35 out of 60; Computer Science: 31 out of 60');
    t_name := t_name || text 'B3 the old label and the raw section JSON are gone from the field list';
    t_det := t_det || (left(f::text, 160));
    t_pass := t_pass || (f::text not like '%correct answers out of 50%' and f::text not like '%"Maths": 35%');
    a2 := pg_temp.mk_app('ZZT-18-A2', 120.50, 200.00, '{"Maths": "40.0", "Logical Reasoning": 45.5, "Computer Science": 35}');
    perform pg_temp.res(a2, false, now() - interval '1 day', '80.0', '60.0', '60.0', true);
    f := public.vsat__profile_fields(a2);
    t_name := t_name || text 'B4 a pulled result ({result: [...]}) works; "40.0" shows as 40, 120.50 / 200.00 as 120.5 out of 200';
    t_det := t_det || (coalesce(pg_temp.fv(f, l21), '-') || ' | ' || coalesce(pg_temp.fv(f, l23), '-'));
    t_pass := t_pass || (pg_temp.fv(f, l21) = '120.5 out of 200'
                         and pg_temp.fv(f, l23) = 'Maths: 40 out of 80; Logical Reasoning: 45.5 out of 60; Computer Science: 35 out of 60');

    -- ── C. an old-paper student, and one without an exam ──
    a3 := pg_temp.mk_app('ZZT-18-A3', 20, 50, '{"Maths": 8, "Logical Reasoning": 7, "Computer Science": 5}');
    f := public.vsat__profile_fields(a3);
    t_name := t_name || text 'C1 an old 50-mark paper with no Wheebox section list: 20 out of 50, marks only (A–Z)';
    t_det := t_det || (coalesce(pg_temp.fv(f, l21), '-') || ' | ' || coalesce(pg_temp.fv(f, l23), '-'));
    t_pass := t_pass || (pg_temp.fv(f, l21) = '20 out of 50' and pg_temp.fv(f, l23) = 'Computer Science: 5; Logical Reasoning: 7; Maths: 8');
    a4 := pg_temp.mk_app('ZZT-18-A4', null, null, null);
    f := public.vsat__profile_fields(a4);
    t_name := t_name || text 'C2 no exam yet: neither field is sent (empty fields are skipped, as before)';
    t_det := t_det || (coalesce(pg_temp.fv(f, l21), '-') || ' | ' || coalesce(pg_temp.fv(f, l23), '-'));
    t_pass := t_pass || (pg_temp.fv(f, l21) is null and pg_temp.fv(f, l23) is null);

    -- ── D. end to end through vsat_profile_start (what the AI route calls) ──
    perform public.vsat__move(a1, 'counselling_scheduled', 'active', 'zz test', 'system', null, null);
    insert into public.counselling_assignments (application_id, attempt_no, counsellor_id, slot_datetime)
    values (a1, 1, cou, date_trunc('minute', now()) + interval '2 days');
    r := pg_temp.call_as(adm, format('select public.vsat_profile_start(%L)', a1));
    t_name := t_name || text 'D1 vsat_profile_start (as an admin) hands the AI "101 out of 200" and the section maximums';
    t_det := t_det || (coalesce(pg_temp.fv(r->'fields', l21), left(r::text, 160)) || ' | ' || coalesce(pg_temp.fv(r->'fields', l23), '-'));
    t_pass := t_pass || (pg_temp.fv(r->'fields', l21) = '101 out of 200' and pg_temp.fv(r->'fields', l23) like 'Maths: 35 out of 80;%');

    -- ── E. rollback and re-apply ──
    execute rb;
    rb_fields := pg_temp.fmd5('public.vsat__profile_fields(text)');
    t_name := t_name || text 'E1 the rollback puts staging''s field list back exactly (md5 962d8139…) and drops the helper';
    t_det := t_det || (rb_fields || ' | helper ' || pg_temp.fmd5('public.vsat__profile_sections(text)'));
    t_pass := t_pass || (rb_fields = '962d8139f273e3f97120b364c7fc07ff' and to_regprocedure('public.vsat__profile_sections(text)') is null);
    select coalesce(array_to_string(p.proacl, ','), 'default') into s from pg_proc p where p.oid = 'public.vsat__profile_fields(text)'::regprocedure;
    t_name := t_name || text 'E2 ...with the same rights, and vsat_profile_start untouched'; t_det := t_det || (s || ' | ' || pg_temp.fmd5('public.vsat_profile_start(text)'));
    t_pass := t_pass || (s = up_acl and pg_temp.fmd5('public.vsat_profile_start(text)') = up_start);
    execute rb;
    t_name := t_name || text 'E3 running the rollback again changes nothing'; t_det := t_det || (pg_temp.fmd5('public.vsat__profile_fields(text)'));
    t_pass := t_pass || (pg_temp.fmd5('public.vsat__profile_fields(text)') = rb_fields);
    execute mig;
    t_name := t_name || text 'E4 0218 again: the field list is exactly as before the rollback'; t_det := t_det || (pg_temp.fmd5('public.vsat__profile_fields(text)'));
    t_pass := t_pass || (pg_temp.fmd5('public.vsat__profile_fields(text)') = up_fields);
    execute mig;
    t_name := t_name || text 'E5 running 0218 again changes nothing'; t_det := t_det || (pg_temp.fmd5('public.vsat__profile_fields(text)') || ' | ' || pg_temp.fmd5('public.vsat_profile_start(text)'));
    t_pass := t_pass || (pg_temp.fmd5('public.vsat__profile_fields(text)') = up_fields and pg_temp.fmd5('public.vsat_profile_start(text)') = up_start);

    -- ── F. production's body: the field list inline in vsat_profile_start (0085) ──
    execute rb;
    execute prod_start;
    t_name := t_name || text 'F0 setup: vsat_profile_start is now 0085''s body, with the old label inline';
    s := pg_get_functiondef('public.vsat_profile_start(text)'::regprocedure); t_det := t_det || (md5(s));
    t_pass := t_pass || (s like '%VSAT Obtained Score (correct answers out of 50)%');
    execute mig;
    s := pg_get_functiondef('public.vsat_profile_start(text)'::regprocedure);
    t_name := t_name || text 'F1 0218 patches production''s inline field list too'; t_det := t_det || (md5(s));
    t_pass := t_pass || (s not like '%correct answers out of 50%' and s like '%' || l21 || '%' and s like '%public.vsat__profile_sections(am.application_id)%');
    update public.vsat_profile_runs set status = 'done' where application_id = a1;
    r := pg_temp.call_as(adm, format('select public.vsat_profile_start(%L)', a1));
    t_name := t_name || text 'F2 ...and production''s vsat_profile_start then hands the AI the same values';
    t_det := t_det || (coalesce(pg_temp.fv(r->'fields', l21), left(r::text, 160)) || ' | ' || coalesce(pg_temp.fv(r->'fields', l23), '-'));
    t_pass := t_pass || (pg_temp.fv(r->'fields', l21) = '101 out of 200'
                         and pg_temp.fv(r->'fields', l23) = 'Maths: 35 out of 80; Logical Reasoning: 35 out of 60; Computer Science: 31 out of 60');
    execute rb;
    s := pg_get_functiondef('public.vsat_profile_start(text)'::regprocedure);
    t_name := t_name || text 'F3 the rollback puts production''s body back (old label inline again, helper gone)'; t_det := t_det || (md5(s));
    t_pass := t_pass || (s like '%VSAT Obtained Score (correct answers out of 50)%' and to_regprocedure('public.vsat__profile_sections(text)') is null);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 220) as detail from pg_temp.run_vsat_0218_tests();
