-- 0215 · VSAT counselling: JEE "0" means "not taken", and the counsellor can give a different final % (staging first).
--
-- Found 10 Dec 2026: interviewers typed 0 in "JEE percentile" / "JEE Maths percentile" for students who have not taken
-- JEE. The formula read 0 as a real JEE result: the case became "JEE only" (JEE + JEE Maths = 35% of the score), every
-- such student fell into category 8, and the Counselling panel showed 20% where the formula gives 50–65% without JEE.
-- Owner's decisions (10 Dec): (1) a JEE value of 0 counts as "not given"; (2) until Release A, the counsellor can type
-- the final % to give (whole number 0–100), with a reason when it differs from the system's %.
--
-- Part 1 (both databases; the function is the same on staging and production, md5 b47baa60…):
--   vsat__scholarship_inputs   jee_pct / jee_maths_pct: 0 → empty, from the interview and from the application.
--                              An interview 0 no longer hides a real JEE value in the application.
-- Part 2 (only where vsat_submit_counselling is still the 0083 body = production, md5 bd2ac3fa…):
--   vsat_submit_counselling    + actual_pct (whole number 0–100) and actual_reason (3–500 characters, required when
--                              actual_pct differs from the calculated %). calculated_pct keeps the system's %; actual_pct,
--                              scholarship_pct and application_manager.scholarship_pct_N take the given %.
--   Staging has the Phase 4 body (0184/0186: sir's ±5 adjustment), so part 2 changes nothing there; Release A's 0166 /
--   0184 / 0186 replace this body on production and bring sir's ±5 rule back.
--
-- Security: both functions keep SECURITY DEFINER, search_path '' and their grants (inputs: no browser role; submit:
-- signed-in users only, then the same counsellor / manager checks inside).
-- Staging record: first applied as 0214_vsat_counselling_override_jee_zero (a teammate's 0214 took that number; renamed 0215
-- in staging's migration history the same day).
-- Rollback: supabase/rollback/0215_vsat_counselling_override_jee_zero_down.sql
-- Tests:    supabase/tests/vsat_counselling_override_jee_zero.test.sql

-- ═════════════ part 1: JEE 0 = not given ═════════════

do $pre$
begin
  if md5(pg_get_functiondef('public.vsat__scholarship_inputs(text)'::regprocedure)) <> 'b47baa60afe14647c666eb7a2fe15e90'
     and position('nullif(ia.jee_pct, 0)' in pg_get_functiondef('public.vsat__scholarship_inputs(text)'::regprocedure)) = 0 then
    raise exception '0215: vsat__scholarship_inputs is not the expected version; stop';
  end if;
end $pre$;

create or replace function public.vsat__scholarship_inputs(p_app text)
returns jsonb language plpgsql stable security definer set search_path to '' as $f$
declare am public.application_manager; ia public.interview_assignments; vp public.vsat_pipeline;
begin
  select * into am from public.application_manager where application_id = p_app;
  select * into vp from public.vsat_pipeline where application_id = p_app;
  select * into ia from public.interview_assignments a where a.application_id = p_app and a.attempt_no = coalesce(vp.attempt_no, 1)
   order by a.created_at desc limit 1;
  return jsonb_build_object(
    'vsat_pct',          case when am.exam_max_marks > 0 then round(am.exam_obtained_marks / am.exam_max_marks * 100, 2) end,
    'class10_pct',       am.class10_percentage,
    'class12_pct',       am.class12_percentage,
    'interview_score',   ia.weighted_avg,
    'cs_passion',        ia.rubric_passion,
    -- 0215: a JEE value of 0 means "not taken" (empty), wherever it was typed
    'jee_pct',           coalesce(nullif(ia.jee_pct, 0), case when am.jee_registered then nullif(am.entrance_percentile, 0) end),
    'jee_maths_pct',     coalesce(nullif(ia.jee_maths_pct, 0), case when am.jee_registered then nullif(am.jee_main_maths_percentile, 0) end),
    'class10_maths_pct', am.class10_maths_percentage,
    'class12_maths_pct', am.class12_maths_percentage);
end $f$;
revoke all on function public.vsat__scholarship_inputs(text) from public, anon, authenticated;

-- ═════════════ part 2: counsellor override (production's 0083 body only) ═════════════
-- BEGIN 0215 PART 2
do $mig$
declare v_def text := pg_get_functiondef('public.vsat_submit_counselling(jsonb)'::regprocedure);
begin
  if position('''actual_pct'', ''actual_reason'']' in v_def) > 0 then
    raise notice '0215 part 2: the counsellor override is already in place';
  elsif md5(v_def) = 'bd2ac3fabbea275414d93802e3f2a883' then
    execute $body$
create or replace function public.vsat_submit_counselling(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $f$
declare
  app text; vp public.vsat_pipeline; ca public.counselling_assignments; v_campus text; mgr boolean;
  pre jsonb; step numeric; rating int; fin jsonb; actual numeric; calc numeric; v_given numeric; v_reason text;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'remarks', 'actual_pct', 'actual_reason']);
  app := public.vsat__txt(p, 'application_id', 64, true);
  select * into vp from public.vsat_pipeline where application_id = app;
  if not found then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  select public.vsat__campus_key(am.campus_applied) into v_campus from public.application_manager am where am.application_id = app;
  mgr := public.vsat__can_manage(v_campus);
  if not mgr and not public.vsat__is_assigned('counsellor', app, vp.attempt_no) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if vp.stage <> 'counselling_scheduled' then raise exception 'WRONG_STAGE' using errcode = '22023'; end if;
  select * into ca from public.counselling_assignments c where c.application_id = app and c.attempt_no = vp.attempt_no order by c.created_at desc limit 1;
  if not found then raise exception 'NEEDS_COUNSELLOR' using errcode = '22023'; end if;

  pre := public.vsat_scholarship_preview(app);
  step := (pre->>'auto_step')::numeric;
  if step is null then raise exception 'NO_BAND' using errcode = '22023'; end if;
  rating := (pre->>'special_rating')::int;
  fin := public.vsat_calc_final_scholarship(step, (pre->>'jee_floor')::numeric, rating, v_campus);
  calc := (fin->>'pct')::numeric;

  -- 0215: the counsellor may give another whole-number % (0-100); a reason is required when it differs from the system's
  v_given := public.vsat__num(p, 'actual_pct', 0, 100, false);
  if v_given is not null and v_given <> trunc(v_given) then raise exception 'BAD_VALUE: actual_pct' using errcode = '22023'; end if;
  v_reason := nullif(btrim(coalesce(public.vsat__txt(p, 'actual_reason', 500, false), '')), '');
  actual := coalesce(v_given, calc);
  if actual <> calc and (v_reason is null or char_length(v_reason) < 3) then raise exception 'REASON_REQUIRED' using errcode = '22023'; end if;

  update public.counselling_assignments c set
    calc_score = (pre->>'score')::numeric, calc_case = pre->>'case', calc_category = (pre->>'category')::int, award_steps = pre->'award_steps',
    calc_inputs = pre->'inputs', chosen_step = step, jee_floor = (pre->>'jee_floor')::numeric, special_rating = rating,
    bonus_applied = (fin->>'bonus_applied')::boolean, calculated_pct = calc, actual_pct = actual,
    actual_reason = case when actual <> calc then v_reason end, counsellor_remarks = public.vsat__txt(p, 'remarks', 2000, false),
    scholarship_pct = actual, scholarship_category = (pre->>'category')::int,
    pay_timeline_days = (select s.offer_days from public.vsat_campus_settings s where s.campus = v_campus),
    attendance = 'done', submitted_at = now(), submitted_by = auth.uid()
   where c.id = ca.id;

  if vp.attempt_no = 2 then
    update public.application_manager set counselling_status_2 = 'done', scholarship_pct_2 = actual, scholarship_category_2 = (pre->>'category')::int,
           scholarship_percentage = actual where application_id = app;
  else
    update public.application_manager set counselling_status_1 = 'done', scholarship_pct_1 = actual, scholarship_category_1 = (pre->>'category')::int,
           scholarship_percentage = actual where application_id = app;
  end if;

  perform public.vsat__move(app, 'counselled', 'active', null, 'manual', auth.uid(), null);
  return jsonb_build_object('step', step, 'calculated_pct', fin->'pct', 'actual_pct', actual, 'overridden', actual <> calc, 'category', pre->'category',
                            'bonus_applied', fin->'bonus_applied', 'special_rating', rating, 'jee_floor_applied', fin->'jee_floor_applied', 'stage', 'counselled');
end $f$$body$;
    execute 'revoke all on function public.vsat_submit_counselling(jsonb) from public, anon';
    execute 'grant execute on function public.vsat_submit_counselling(jsonb) to authenticated';
  elsif exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'counselling_assignments' and column_name = 'adjust_pct') then
    raise notice '0215 part 2: skipped (Phase 4 database: the counsellor''s ±5 adjustment of 0184 stays)';
  else
    raise exception '0215 part 2: vsat_submit_counselling is not the expected version; stop';
  end if;
end $mig$;
-- END 0215 PART 2
