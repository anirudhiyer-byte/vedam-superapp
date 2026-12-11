-- 0228 · VSAT profile analysis v2: the counsellor's call briefing (STAGING FIRST; production after sir's OK, with Release A)
--
-- Owner's ask (11 Dec 2026): make the AI profile useful for the counselling call (decision, money, pitch, objections,
-- close), and keep the current structure (v1) one switch away.
--
--   app_flags.vsat_profile_version   'v1' (the current sheet prompt + vsat__profile_fields) | 'v2' (this migration).
--                                    Seeded 'v1' on every database: nothing changes until someone sets 'v2'.
--                                    Back to the current structure at any time, no deploy:
--                                      update public.app_flags set value = 'v1', updated_at = now(), updated_by = '<name>'
--                                       where key = 'vsat_profile_version';
--   vsat__profile_fields_v2(app)     the v2 data: the v1 fields minus Gender / DOB / Interviewer name, plus VSAT percentile,
--                                    attempt and mock, the interview's other answers (Class 11, coding talent, drop year,
--                                    other exams, expected JEE …), the money (programme fee, the system's scholarship %,
--                                    category and range, fee after it, offer days), counselling mode and slot, how the
--                                    student came to Vedam, and the journey dates. No email, phone or address.
--   vsat_profile_start(app)          (0191 body) + picks the field list by the flag and returns 'version'.
--   vsat_profile_save_v2(...)        like vsat_profile_save, and also keeps the version and the AI's decision line
--                                    (fit / conversion / scholarship view) so it can be compared with what happened.
--
-- Needs Release A's profile functions (vsat__profile_fields, 0191); stops otherwise.
-- Security: the two new functions are SECURITY DEFINER, search_path '', closed to browsers (service role only), as
-- vsat__profile_fields / vsat_profile_save. vsat_profile_start keeps its rights and checks (manager or assigned counsellor).
-- Rollback: supabase/rollback/0228_vsat_profile_v2_down.sql
-- Tests:    supabase/tests/vsat_profile_v2.test.sql

do $pre$
begin
  if to_regprocedure('public.vsat__profile_fields(text)') is null then
    raise exception '0228: needs vsat__profile_fields (Release A, 0191); apply Release A first';
  end if;
  if position('f := public.vsat__profile_fields(p_application_id);' in pg_get_functiondef('public.vsat_profile_start(text)'::regprocedure)) = 0
     and position('-- 0228' in pg_get_functiondef('public.vsat_profile_start(text)'::regprocedure)) = 0 then
    raise exception '0228: vsat_profile_start is not the 0191 body; stop';
  end if;
end $pre$;

-- ═════════════ 1. the switch (v1 = the current structure) ═════════════
insert into public.app_flags (key, value, updated_at, updated_by)
values ('vsat_profile_version', 'v1', now(), '0228')
on conflict (key) do nothing;

-- ═════════════ 2. the v2 data ═════════════
create or replace function public.vsat__profile_fields_v2(p_app text)
returns jsonb language plpgsql stable security definer set search_path to '' as $f$
declare
  vp public.vsat_pipeline; am public.application_manager; lm public.lead_manager;
  ia public.interview_assignments; ca public.counselling_assignments;
  v_campus text; fee numeric; offer_days int; vsat_pct numeric;
  pre jsonb; fin jsonb; sys_pct numeric; f jsonb;
begin
  select * into vp from public.vsat_pipeline where application_id = p_app;
  select * into am from public.application_manager where application_id = p_app;
  select * into lm from public.lead_manager where lead_id = am.lead_id;
  select * into ca from public.counselling_assignments c
   where c.application_id = p_app and c.attempt_no = vp.attempt_no order by c.created_at desc limit 1;
  select * into ia from public.interview_assignments a
   where a.application_id = p_app and a.attempt_no = vp.attempt_no order by a.created_at desc limit 1;
  v_campus := public.vsat__campus_key(am.campus_applied);
  select s.programme_fee, coalesce(am.offer_days_override, s.offer_days) into fee, offer_days
    from public.vsat_campus_settings s where s.campus = v_campus;
  vsat_pct := case when am.exam_max_marks > 0 then round(am.exam_obtained_marks / am.exam_max_marks * 100, 2) end;

  -- the system's scholarship (the same calculation the counselling form shows); skipped if it can't be worked out
  begin
    pre := public.vsat_scholarship_preview(p_app);
    if (pre->>'auto_step') is not null then
      fin := public.vsat_calc_final_scholarship((pre->>'auto_step')::numeric, (pre->>'jee_floor')::numeric,
                                                (pre->>'special_rating')::int, v_campus);
      sys_pct := (fin->>'pct')::numeric;
    end if;
  exception when others then
    pre := null; sys_pct := null;
  end;

  select coalesce(jsonb_agg(jsonb_build_array(x.label, x.val) order by x.n), '[]'::jsonb) into f
    from (values
      -- Student and context
      (1,  'Name', am.registered_name),
      (2,  'Campus applied for', am.campus_applied),
      (3,  'Home city / state', nullif(concat_ws(', ', am.city, am.state), '')),
      (4,  'Counselling mode (student''s choice)', initcap(am.counselling_mode)),
      (5,  'Counselling slot (IST)', to_char(ca.slot_datetime at time zone 'Asia/Kolkata', 'DD Mon YYYY, HH12:MI am')),
      (6,  'How the student came to Vedam (lead source)', nullif(concat_ws(' · ', lm.lead_source, coalesce(lm.primary_utm, lm.utm_source)), '')),
      (7,  'How the student says they heard of Vedam', lm.source_hearabout),
      (8,  'Class 12 school / board', nullif(concat_ws(' / ', am.class12_school, am.class12_board), '')),
      -- Academics
      (10, 'Class 10: year / % / Maths %', nullif(concat_ws(' / ', am.class10_year, am.class10_percentage, am.class10_maths_percentage), '')),
      (11, 'Class 11 % (told in the interview)', ia.class11_pct::text),
      (12, 'Class 12: year / % / Maths % (0 or empty before the board results)', nullif(concat_ws(' / ', am.class12_year, am.class12_percentage, am.class12_maths_percentage), '')),
      (13, 'PCM marks in 12th (Physics / Chemistry / Maths)',
           case when coalesce(am.marks_physics_12, am.marks_chemistry_12, am.marks_maths_12) is not null
                then concat_ws(' / ', am.marks_physics_12, am.marks_chemistry_12, am.marks_maths_12) end),
      (14, 'Studied Computer Science / CS experience', nullif(concat_ws(' / ', case am.studied_cs when true then 'Yes' when false then 'No' end, am.cs_experience::text), '')),
      (15, 'Registered for JEE Mains', case am.jee_registered when true then 'Yes' when false then 'No' end),
      (16, 'JEE Mains percentile / Maths percentile', nullif(concat_ws(' / ',
            coalesce(nullif(ia.jee_pct, 0), case when am.jee_registered then nullif(am.entrance_percentile, 0) end),
            coalesce(nullif(ia.jee_maths_pct, 0), case when am.jee_registered then nullif(am.jee_main_maths_percentile, 0) end)), '')),
      (17, 'Expected JEE percentile (told in the interview)', nullif(ia.expected_jee_pct, 0)::text),
      (18, 'Drop year / previous JEE', nullif(concat_ws(' / ', case ia.drop_year when true then 'Yes' when false then 'No' end, ia.previous_jee), '')),
      (19, 'Other entrance exams (other options the student has)', ia.other_exams),
      -- VSAT
      (20, 'VSAT score (marks out of the maximum)', case when am.exam_obtained_marks is null then null when am.exam_max_marks > 0
            then trim_scale(am.exam_obtained_marks)::text || ' out of ' || trim_scale(am.exam_max_marks)::text else am.exam_obtained_marks::text end),
      (21, 'VSAT percentage', vsat_pct::text),
      (22, 'VSAT percentile (among everyone who took this VSAT)', am.exam_percentile::text),
      (23, 'VSAT section marks (each out of its section maximum)', public.vsat__profile_sections(am.application_id)),
      (24, 'VPS (out of 10)', am.vps_score::text),
      (25, 'VSAT attempt', vp.attempt_no::text),
      (26, 'Mock test taken / mock percentile', case when am.mock_given is true then concat_ws(' / ', 'Yes', am.mock_percentile) when am.mock_given is false then 'No' end),
      -- Interview
      (30, 'Interview score (out of 5) / final verdict', nullif(concat_ws(' / ', trim_scale(ia.weighted_avg), coalesce(ia.verdict, ia.interviewer_verdict, ia.calc_verdict)), '')),
      (31, 'Communication & behaviour (out of 5) — remarks', nullif(concat_ws(' — ', ia.rubric_behavioural, ia.remarks->>'communication'), '')),
      (32, 'Guesstimate & logical reasoning (out of 5) — remarks', nullif(concat_ws(' — ', ia.rubric_math, ia.remarks->>'logic'), '')),
      (33, 'Passion & motivation for CS (out of 5) — remarks', nullif(concat_ws(' — ', ia.rubric_passion, ia.remarks->>'passion'), '')),
      (34, 'Achievements & extracurriculars (out of 5) — remarks', nullif(concat_ws(' — ', ia.rubric_achievements, ia.remarks->>'achievements'), '')),
      (35, 'Why this program (out of 5) — remarks', nullif(concat_ws(' — ', ia.rubric_why_program, ia.remarks->>'why_program'), '')),
      (36, 'Cheating seen while solving questions', case ia.cheating_seen when true then 'Yes' when false then 'No' end),
      (37, 'Possible coding talent (interviewer)', case ia.coding_talent when true then 'Yes' when false then 'No' end),
      (38, 'National-level certificate asked to be shared', case ia.cert_asked when true then 'Yes' when false then 'No' end),
      (39, 'Why should Vedam accept you (student''s answer)', ia.why_accept),
      -- Family and money
      (40, 'Father''s / mother''s occupation (application)', nullif(concat_ws(' / ', am.father_occupation, am.mother_occupation), '')),
      (41, 'Financial capability (interviewer; High: ₹15L+ a year, Medium: ₹6–15L, Low: under ₹6L)', initcap(ia.financial_capability)),
      (42, 'Why that financial capability (interviewer''s note)', ia.financial_reason),
      (43, 'Programme fee for this campus (₹, whole programme)', fee::text),
      (44, 'Scholarship by the system: case / score / category', case when pre is not null then
            nullif(concat_ws(' / ', replace(pre->>'case', '_', ' '), pre->>'score', pre->>'category'), '') end),
      (45, 'Scholarship range for this category (%)', case when pre ? 'min_award' and (pre->>'min_award') is not null
            then (pre->>'min_award') || '–' || (pre->>'max_award') end),
      (46, 'Scholarship % by the system', sys_pct::text),
      (47, 'Fee after the system''s scholarship (₹)', case when fee is not null and sys_pct is not null then round(fee * (1 - sys_pct / 100))::text end),
      (48, 'Scholarship already given at counselling (%)', coalesce(ca.actual_pct, ca.scholarship_pct)::text),
      (49, 'Offer stays open for (days after it is sent)', offer_days::text),
      -- Journey
      (50, 'Registered on', to_char(coalesce(lm.created_at, am.created_at) at time zone 'Asia/Kolkata', 'DD Mon YYYY')),
      (51, 'VSAT fee paid on (days after registering)', case when am.payment_approved_date is not null then
            to_char(am.payment_approved_date at time zone 'Asia/Kolkata', 'DD Mon YYYY') || ' (' ||
            greatest(0, (am.payment_approved_date::date - coalesce(lm.created_at, am.created_at)::date))::text || ' days)' end),
      (52, 'VSAT taken on', to_char(am.vsat_attempt_date_1 at time zone 'Asia/Kolkata', 'DD Mon YYYY')),
      (53, 'Current stage', replace(vp.stage, '_', ' '))
    ) x(n, label, val)
   where x.val is not null and btrim(x.val) <> '';
  return f;
end $f$;
revoke all on function public.vsat__profile_fields_v2(text) from public, anon, authenticated;
grant execute on function public.vsat__profile_fields_v2(text) to service_role;

-- ═════════════ 3. vsat_profile_start picks the list by the switch ═════════════
do $mig$
declare d text := pg_get_functiondef('public.vsat_profile_start(text)'::regprocedure); n int;
begin
  if position('-- 0228' in d) > 0 then
    raise notice '0228: vsat_profile_start already picks by version';
    return;
  end if;
  n := (char_length(d) - char_length(replace(d, 'f := public.vsat__profile_fields(p_application_id);', ''))) / char_length('f := public.vsat__profile_fields(p_application_id);');
  if n <> 1 then raise exception '0228: the fields line was found % times in vsat_profile_start (must be once)', n; end if;
  n := (char_length(d) - char_length(replace(d, 'return jsonb_build_object(''run_id'', run, ''fields'', f);', ''))) / char_length('return jsonb_build_object(''run_id'', run, ''fields'', f);');
  if n <> 1 then raise exception '0228: the return line was found % times in vsat_profile_start (must be once)', n; end if;
  d := replace(d, 'f := public.vsat__profile_fields(p_application_id);',
    'v_ver := coalesce((select fl.value from public.app_flags fl where fl.key = ''vsat_profile_version''), ''v1'');  -- 0228' || chr(10) ||
    '  f := case when v_ver = ''v2'' then public.vsat__profile_fields_v2(p_application_id) else public.vsat__profile_fields(p_application_id) end;  -- 0228');
  d := replace(d, 'return jsonb_build_object(''run_id'', run, ''fields'', f);',
    'return jsonb_build_object(''run_id'', run, ''fields'', f, ''version'', case when v_ver = ''v2'' then ''v2'' else ''v1'' end);  -- 0228');
  d := replace(d, 'v_campus text; run uuid; f jsonb;', 'v_campus text; run uuid; f jsonb; v_ver text;  -- 0228');
  if position('v_ver text;  -- 0228' in d) = 0 then raise exception '0228: the declare line of vsat_profile_start was not found; stop'; end if;
  execute d;
end $mig$;

-- ═════════════ 4. save with version + the AI's decision line ═════════════
create or replace function public.vsat_profile_save_v2(p_run_id uuid, p_text text, p_model text, p_version text, p_decision jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $f$
declare r public.vsat_profile_runs; ca_id uuid; dec jsonb := '{}'::jsonb;
begin
  select * into r from public.vsat_profile_runs where id = p_run_id for update;
  if not found then raise exception 'NO_RUN' using errcode = 'P0002'; end if;
  if r.status <> 'started' or r.created_at < now() - interval '10 minutes' then raise exception 'RUN_CLOSED' using errcode = '55000'; end if;
  if p_text is null or char_length(btrim(p_text)) = 0 or char_length(p_text) > 20000 then raise exception 'BAD_VALUE: text' using errcode = '22023'; end if;
  if p_model is not null and char_length(p_model) > 80 then raise exception 'BAD_VALUE: model' using errcode = '22023'; end if;
  if p_version is null or p_version not in ('v1', 'v2') then raise exception 'BAD_VALUE: version' using errcode = '22023'; end if;
  -- only the three known answers are kept, and only known values
  if jsonb_typeof(p_decision) = 'object' then
    if p_decision->>'fit' in ('strong', 'moderate', 'conditional', 'uncertain') then dec := dec || jsonb_build_object('fit', p_decision->>'fit'); end if;
    if p_decision->>'conversion' in ('high', 'medium', 'low') then dec := dec || jsonb_build_object('conversion', p_decision->>'conversion'); end if;
    if p_decision->>'scholarship' in ('hold', 'increase', 'decrease', 'unclear') then dec := dec || jsonb_build_object('scholarship', p_decision->>'scholarship'); end if;
  end if;
  select c.id into ca_id from public.counselling_assignments c
   where c.application_id = r.application_id and c.attempt_no = r.attempt_no order by c.created_at desc limit 1;
  if ca_id is null then raise exception 'NEEDS_COUNSELLOR' using errcode = '22023'; end if;
  update public.counselling_assignments c
     set profile_analysis = jsonb_build_object('text', btrim(p_text), 'model', p_model, 'generated_at', now(), 'generated_by', r.user_id,
                                               'version', p_version, 'decision', dec)
   where c.id = ca_id;
  update public.vsat_profile_runs set status = 'done', model = p_model, finished_at = now() where id = r.id;
  return jsonb_build_object('generated_at', now(), 'model', p_model, 'version', p_version);
end $f$;
revoke all on function public.vsat_profile_save_v2(uuid, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.vsat_profile_save_v2(uuid, text, text, text, jsonb) to service_role;
