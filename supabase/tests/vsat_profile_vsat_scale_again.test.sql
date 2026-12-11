-- Tests for migration 0220 (STAGING ONLY): the AI profile's VSAT score with its real maximum is put back after Release A
-- restates the profile fields (0191's body); bodies with 0218's lines are left alone, and the rollback takes out only
-- 0220's lines.
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP, AFTER 0220 is applied.
-- The last statement returns one row per test: test | pass | detail. Everything is rolled back at the end (private error
-- code). The texts of 0220, its rollback and 0191's vsat__profile_fields below are copied from the files when this file was
-- made (copy them again when one changes). Fake data only (@example.invalid, ZZTEST).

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

create or replace function pg_temp.mk_app(p_id text, p_pctl numeric, p_obt numeric, p_max numeric, p_sections jsonb)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '-' || left(md5(random()::text), 6) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
  values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid') on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied,
                                          exam_given, exam_percentile, exam_obtained_marks, exam_max_marks, exam_sections)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune',
          true, p_pctl, p_obt, p_max, p_sections);
  perform public.vsat__move(p_id, 'vsat_cleared', 'active', 'zz test', 'system', null, null);
  return p_id;
end $$;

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

create or replace function pg_temp.fdef(p_sig text)
returns text language sql as $$ select pg_get_functiondef(to_regprocedure(p_sig)) $$;

create or replace function pg_temp.fv(p_fields jsonb, p_label text)
returns text language sql as $$ select (select x->>1 from jsonb_array_elements(coalesce(p_fields, '[]'::jsonb)) x where x->>0 = p_label limit 1) $$;

create or replace function pg_temp.run_vsat_0220_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  f jsonb; s text; a1 text; up text; up_start text; up_helper text; m191 text; m_new text;
  pf text := 'public.vsat__profile_fields(text)';
  l21 text := 'VSAT Score (marks obtained, out of the maximum marks)';
  l23 text := 'VSAT section marks (each out of its section maximum)';
  mig text := $zz$-- 0220 · Release A: the AI profile's VSAT score with its real maximum, again after 0173 / 0191 — STAGING FIRST
--
-- 0218 (production and staging, 10 Dec 2026) made the profile analyser send "101 out of 200" and each section with its
-- maximum, instead of "correct answers out of 50". Release A's 0173 and 0191 restate the profile functions
-- (vsat_profile_start, then vsat__profile_fields) with the old lines, and 0218 cannot run again (it is in production's
-- history). 0220 makes the same two changes on whichever function holds the old lines:
--   field 21  "VSAT Score (marks obtained, out of the maximum marks)"  →  "101 out of 200"
--   field 23  "VSAT section marks (each out of its section maximum)"   →  "Maths: 35 out of 100; …" (vsat__profile_sections)
-- A function that already has 0218's (or 0220's) lines is left alone — so on staging and on production before Release A
-- this changes nothing. Both old lines must occur exactly once in a function it patches, otherwise nothing is applied.
-- The new lines carry a "0220" mark, so the rollback takes out only what 0220 put in (never 0218's lines).
-- vsat__profile_sections is restated word for word as 0218 wrote it (same md5), so 0220 also works where 0218 never ran.
-- Order in Release A: after 0191. Security: the helper stays closed to browsers; patched functions keep their grants.
-- Rollback: supabase/rollback/0220_vsat_profile_vsat_scale_again_down.sql
-- Tests:    supabase/tests/vsat_profile_vsat_scale_again.test.sql

-- ═════════════ 1. the helper, exactly as 0218 wrote it ═════════════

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

-- ═════════════ 2. the two field lines (patched in place where the old ones are) ═════════════

create or replace function pg_temp.vsat_0220_patch(p_fn text, p_old text[], p_new text[], p_done text[])
returns text language plpgsql as $$
declare fn regprocedure := to_regprocedure(p_fn); d text; m text; i int; n int;
begin
  if fn is null then return format('%s: not here, skipped', p_fn); end if;
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position(p_old[1] in d) = 0 and position(p_old[2] in d) = 0 then
    if (position(p_done[1] in d) > 0 and position(p_done[2] in d) > 0) or (position(p_new[1] in d) > 0 and position(p_new[2] in d) > 0) then
      return format('%s: already shows the real maximums (md5 %s), left alone', p_fn, m);
    end if;
    return format('%s: has no VSAT score fields, left alone', p_fn);
  end if;
  for i in 1 .. 2 loop
    n := (length(d) - length(replace(d, p_old[i], ''))) / length(p_old[i]);
    if n <> 1 then raise exception '0220: % (md5 %) — line % found % times (must be once)', p_fn, m, i, n; end if;
    d := replace(d, p_old[i], p_new[i]);
  end loop;
  execute d;
  return format('%s: patched (md5 %s → %s)', p_fn, m, md5(pg_get_functiondef(fn)));
end $$;

do $fields$
declare
  old_l text[] := array[$o$(21, 'VSAT Obtained Score (correct answers out of 50)', am.exam_obtained_marks::text),$o$, $o$(23, 'VSAT section scores and time taken', case when am.exam_sections is not null and am.exam_sections::text not in ('null', '{}', '[]') then am.exam_sections::text end),$o$];
  new_l text[] := array[$n$(21, 'VSAT Score (marks obtained, out of the maximum marks)', /* 0220 */ case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),$n$, $n$(23, 'VSAT section marks (each out of its section maximum)', /* 0220 */ public.vsat__profile_sections(am.application_id)),$n$];
  done_l text[] := array[$d$(21, 'VSAT Score (marks obtained, out of the maximum marks)', case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),$d$, $d$(23, 'VSAT section marks (each out of its section maximum)', public.vsat__profile_sections(am.application_id)),$d$];   -- 0218's lines
  left_old int;
begin
  raise notice '%', pg_temp.vsat_0220_patch('public.vsat__profile_fields(text)', old_l, new_l, done_l);
  raise notice '%', pg_temp.vsat_0220_patch('public.vsat_profile_start(text)', old_l, new_l, done_l);
  select count(*) into left_old from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
     and pg_get_functiondef(p.oid) like '%VSAT Obtained Score (correct answers out of 50)%';
  if left_old > 0 then raise exception '0220: % function(s) still send the old "out of 50" label', left_old; end if;
  if not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
                    and pg_get_functiondef(p.oid) like '%VSAT Score (marks obtained, out of the maximum marks)%') then
    raise exception '0220: no profile field function found with the VSAT score';
  end if;
end $fields$;

drop function pg_temp.vsat_0220_patch(text, text[], text[], text[]);
$zz$;
  rb text := $zz$-- Rollback of 0220 (Release A: the AI profile's VSAT score with its real maximum, again after 0173 / 0191)
--
-- Takes out only the two lines 0220 put in (they carry the "0220" mark), back to the old lines of the restated function.
-- A function 0220 left alone (0218's lines on staging, or production before Release A) has no 0220 lines, so nothing
-- changes there. vsat__profile_sections stays: 0218 created it and production uses it. Each 0220 line must occur exactly
-- once, otherwise nothing changes. Grants unchanged. Running it twice changes nothing.

create or replace function pg_temp.vsat_0220_unpatch(p_fn text, p_old text[], p_new text[])
returns text language plpgsql as $$
declare fn regprocedure := to_regprocedure(p_fn); d text; m text; i int; n int;
begin
  if fn is null then return format('%s: not here, skipped', p_fn); end if;
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position(p_new[1] in d) = 0 and position(p_new[2] in d) = 0 then return format('%s: has no 0220 lines (md5 %s), left alone', p_fn, m); end if;
  for i in 1 .. 2 loop
    n := (length(d) - length(replace(d, p_new[i], ''))) / length(p_new[i]);
    if n <> 1 then raise exception '0220 down: % (md5 %) — 0220 line % found % times (must be once)', p_fn, m, i, n; end if;
    d := replace(d, p_new[i], p_old[i]);
  end loop;
  execute d;
  return format('%s: put back (md5 %s → %s)', p_fn, m, md5(pg_get_functiondef(fn)));
end $$;

do $fields$
declare
  old_l text[] := array[$o$(21, 'VSAT Obtained Score (correct answers out of 50)', am.exam_obtained_marks::text),$o$, $o$(23, 'VSAT section scores and time taken', case when am.exam_sections is not null and am.exam_sections::text not in ('null', '{}', '[]') then am.exam_sections::text end),$o$];
  new_l text[] := array[$n$(21, 'VSAT Score (marks obtained, out of the maximum marks)', /* 0220 */ case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0 then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),$n$, $n$(23, 'VSAT section marks (each out of its section maximum)', /* 0220 */ public.vsat__profile_sections(am.application_id)),$n$];
begin
  raise notice '%', pg_temp.vsat_0220_unpatch('public.vsat__profile_fields(text)', old_l, new_l);
  raise notice '%', pg_temp.vsat_0220_unpatch('public.vsat_profile_start(text)', old_l, new_l);
end $fields$;

drop function pg_temp.vsat_0220_unpatch(text, text[], text[]);
$zz$;
  fields191 text := $zz$create or replace function public.vsat__profile_fields(p_app text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  vp public.vsat_pipeline; am public.application_manager; ia public.interview_assignments; ca public.counselling_assignments;
  f jsonb; iv_name text; vsat_pct numeric;
begin
  select * into vp from public.vsat_pipeline where application_id = p_app;
  select * into am from public.application_manager where application_id = p_app;
  select * into ca from public.counselling_assignments c
   where c.application_id = p_app and c.attempt_no = vp.attempt_no order by c.created_at desc limit 1;
  select * into ia from public.interview_assignments a
   where a.application_id = p_app and a.attempt_no = vp.attempt_no order by a.created_at desc limit 1;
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
      -- vsat_interview_evaluation: the verdict from Interview Evaluation; an older form keeps its interviewer / sheet verdict
      (44, 'Final Verdict', coalesce(ia.verdict, ia.interviewer_verdict, case when ia.calc_verdict is null then ia.result end))
    ) x(n, label, val)
   where x.val is not null and btrim(x.val) <> '';
  return f;
end $$;$zz$;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    up := pg_temp.fmd5(pf); up_start := pg_temp.fmd5('public.vsat_profile_start(text)'); up_helper := pg_temp.fmd5('public.vsat__profile_sections(text)');
    a1 := pg_temp.mk_app('ZZT-20-A1', 64.75, 101, 200, '{"Maths": 35, "Logical Reasoning": 35, "Computer Science Questions": 31}');
    insert into public.vsat_exam_results (application_id, wheebox_test_id, is_mock, raw, received_at)
    values (a1, 'zz-20', false, jsonb_build_object('SECTIONWISE', jsonb_build_array(
      jsonb_build_object('sectionName', 'Maths', 'maximumMarkInSection', '100.0'),
      jsonb_build_object('sectionName', 'Logical Reasoning', 'maximumMarkInSection', '64.0'),
      jsonb_build_object('sectionName', 'Computer Science Questions', 'maximumMarkInSection', '36.0'))), now() - interval '1 day');

    -- A. staging's own functions (0218's lines since 10 Dec)
    execute mig;
    t_name := t_name || text 'A1 with 0218''s lines in place, 0220 changes nothing (fields, start, helper)';
    t_det := t_det || (pg_temp.fmd5(pf) || ' | ' || pg_temp.fmd5('public.vsat_profile_start(text)') || ' | ' || pg_temp.fmd5('public.vsat__profile_sections(text)'));
    t_pass := t_pass || (pg_temp.fmd5(pf) = up and pg_temp.fmd5('public.vsat_profile_start(text)') = up_start and pg_temp.fmd5('public.vsat__profile_sections(text)') = up_helper);
    execute rb;
    t_name := t_name || text 'A2 ...and its rollback does not take 0218''s lines out'; t_det := t_det || (pg_temp.fmd5(pf));
    t_pass := t_pass || (pg_temp.fmd5(pf) = up and to_regprocedure('public.vsat__profile_sections(text)') is not null);

    -- B. Release A: 0191 restates the field list with the old "out of 50" label, then 0220
    execute fields191;
    m191 := pg_temp.fmd5(pf);
    t_name := t_name || text 'B0 setup: 0191''s field list has the old label again'; t_det := t_det || (m191);
    t_pass := t_pass || (pg_temp.fdef(pf) like '%VSAT Obtained Score (correct answers out of 50)%');
    execute mig;
    s := pg_temp.fdef(pf); m_new := md5(s);
    t_name := t_name || text 'B1 0220 puts the real maximums back (marked 0220), no old label left anywhere'; t_det := t_det || (m_new);
    t_pass := t_pass || (position('/* 0220 */ case when am.exam_obtained_marks' in s) > 0 and position('/* 0220 */ public.vsat__profile_sections' in s) > 0
                         and not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
                                          and pg_get_functiondef(p.oid) like '%VSAT Obtained Score (correct answers out of 50)%'));
    f := public.vsat__profile_fields(a1);
    t_name := t_name || text 'B2 the AI gets "101 out of 200" and each section out of its maximum';
    t_det := t_det || (coalesce(pg_temp.fv(f, l21), '-') || ' | ' || coalesce(pg_temp.fv(f, l23), '-'));
    t_pass := t_pass || (pg_temp.fv(f, l21) = '101 out of 200'
                         and pg_temp.fv(f, l23) = 'Maths: 35 out of 100; Logical Reasoning: 35 out of 64; Computer Science Questions: 31 out of 36');
    t_name := t_name || text 'B3 the helper is the same as 0218''s (md5 unchanged), still closed to browsers';
    select pg_temp.fmd5('public.vsat__profile_sections(text)') || ' | ' || has_function_privilege('authenticated', 'public.vsat__profile_sections(text)'::regprocedure, 'execute')::text into s;
    t_det := t_det || (s); t_pass := t_pass || (s = up_helper || ' | false');
    execute mig;
    t_name := t_name || text 'B4 running 0220 again changes nothing'; t_det := t_det || (pg_temp.fmd5(pf));
    t_pass := t_pass || (pg_temp.fmd5(pf) = m_new);
    execute rb;
    t_name := t_name || text 'B5 the rollback takes out only 0220''s lines (back to 0191''s body), the helper stays'; t_det := t_det || (pg_temp.fmd5(pf));
    t_pass := t_pass || (pg_temp.fmd5(pf) = m191 and to_regprocedure('public.vsat__profile_sections(text)') is not null);
    execute rb;
    t_name := t_name || text 'B6 running the rollback again changes nothing'; t_det := t_det || (pg_temp.fmd5(pf));
    t_pass := t_pass || (pg_temp.fmd5(pf) = m191);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 220) as detail from pg_temp.run_vsat_0220_tests();
