-- Rollback of 0215_vsat_counselling_override_jee_zero.
-- Puts back the exact bodies that were live before 0215 (production's text; md5 of pg_get_functiondef):
--   vsat__scholarship_inputs   b47baa60afe14647c666eb7a2fe15e90 (staging and production)
--   vsat_submit_counselling    bd2ac3fabbea275414d93802e3f2a883 (production's 0083 body), only where 0215 part 2 put the
--                              override in; a Phase 4 database (staging) keeps its own body.
-- Counselling rows saved with a given % keep their saved values (calculated_pct, actual_pct, actual_reason).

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
    'jee_pct',           coalesce(ia.jee_pct, case when am.jee_registered then am.entrance_percentile end),
    'jee_maths_pct',     coalesce(ia.jee_maths_pct, case when am.jee_registered then am.jee_main_maths_percentile end),
    'class10_maths_pct', am.class10_maths_percentage,
    'class12_maths_pct', am.class12_maths_percentage);
end $f$;
revoke all on function public.vsat__scholarship_inputs(text) from public, anon, authenticated;

-- BEGIN 0215 ROLLBACK PART 2
do $rb$
begin
  if position('''actual_pct'', ''actual_reason'']' in pg_get_functiondef('public.vsat_submit_counselling(jsonb)'::regprocedure)) = 0 then
    raise notice '0215 rollback part 2: no counsellor override here; vsat_submit_counselling left as it is';
    return;
  end if;
  execute $body$
create or replace function public.vsat_submit_counselling(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $f$
declare
  app text; vp public.vsat_pipeline; ca public.counselling_assignments; v_campus text; mgr boolean;
  pre jsonb; step numeric; rating int; fin jsonb; actual numeric;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'remarks']);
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
  actual := (fin->>'pct')::numeric;

  update public.counselling_assignments c set
    calc_score = (pre->>'score')::numeric, calc_case = pre->>'case', calc_category = (pre->>'category')::int, award_steps = pre->'award_steps',
    calc_inputs = pre->'inputs', chosen_step = step, jee_floor = (pre->>'jee_floor')::numeric, special_rating = rating,
    bonus_applied = (fin->>'bonus_applied')::boolean, calculated_pct = (fin->>'pct')::numeric, actual_pct = actual,
    actual_reason = null, counsellor_remarks = public.vsat__txt(p, 'remarks', 2000, false),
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
  return jsonb_build_object('step', step, 'calculated_pct', fin->'pct', 'actual_pct', actual, 'category', pre->'category', 'bonus_applied', fin->'bonus_applied',
                            'special_rating', rating, 'jee_floor_applied', fin->'jee_floor_applied', 'stage', 'counselled');
end $f$$body$;
  execute 'revoke all on function public.vsat_submit_counselling(jsonb) from public, anon';
  execute 'grant execute on function public.vsat_submit_counselling(jsonb) to authenticated';
end $rb$;
-- END 0215 ROLLBACK PART 2
