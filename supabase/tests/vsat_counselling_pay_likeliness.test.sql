-- Tests for migration 0227 (run on STAGING): "Likeliness to pay" required on production's counselling save.
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
-- Nothing is left behind: everything happens inside a block rolled back with a private error code. Staging's own
-- vsat_submit_counselling (Phase 4) is swapped for production's 0215 body only inside that block, to test part 2 the way it
-- runs on production. The texts of 0227 part 1 / part 2 and of its rollback are copied from the files (copy again when they
-- change). Fake data only (@example.invalid, ZZTEST).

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

-- a Pune student with VSAT 153/200, 10th 83, 10th Maths 70, no JEE; interview 4.75; counselling booked with p_cou
create or replace function pg_temp.mk_app(p_id text, p_cou uuid)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '-' || left(md5(random()::text), 6) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
  values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid') on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied,
         exam_obtained_marks, exam_max_marks, class10_percentage, class10_maths_percentage, jee_registered)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune', 153, 200, 83, 70, false);
  perform public.vsat__move(p_id, 'vsat_cleared', 'active', 'zz test', 'system', null, null);
  insert into public.interview_assignments (application_id, attempt_no, weighted_avg, rubric_passion, rubric_achievements)
  values (p_id, 1, 4.75, 5, 5);
  perform public.vsat__move(p_id, 'counselling_scheduled', 'active', 'zz test', 'system', null, null);
  insert into public.counselling_assignments (application_id, attempt_no, counsellor_id, slot_datetime) values (p_id, 1, p_cou,
          now() + interval '1 hour' * (1 + (select count(*) from public.counselling_assignments c where c.counsellor_id = p_cou)));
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

create or replace function pg_temp.save(p_by uuid, p jsonb)
returns jsonb language sql as $$ select pg_temp.call_as(p_by, format('select public.vsat_submit_counselling(%L::jsonb)', p::text)) $$;

create or replace function pg_temp.fmd5()
returns text language sql as $$ select md5(pg_get_functiondef('public.vsat_submit_counselling(jsonb)'::regprocedure)) $$;

create or replace function pg_temp.run_vsat_0227_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; cou uuid; cou2 uuid; stu uuid; r jsonb; s text; n int; a1 text; a2 text; a3 text; staging_def text; staging_md5 text;
  prod_0215 text := $zz$create or replace function public.vsat_submit_counselling(p jsonb)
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
end $f$$zz$;
  mig_part1 text := $zz$alter table public.counselling_assignments add column if not exists counsellor_feedback text;
alter table public.counselling_assignments drop constraint if exists counselling_assignments_feedback_check;
alter table public.counselling_assignments add constraint counselling_assignments_feedback_check
  check (counsellor_feedback is null or counsellor_feedback in ('likely', 'may_or_may_not', 'unlikely'));$zz$;
  mig_part2 text := $zz$do $mig$
declare v_def text := pg_get_functiondef('public.vsat_submit_counselling(jsonb)'::regprocedure);
begin
  if md5(v_def) = 'c2bec6b520317705b1944e389af797d8' then
    raise notice '0227 part 2: Likeliness to pay is already in place';
  elsif md5(v_def) = '2defe8883e0fe848ba4a5e74f2d1c818' then
    execute $body$
create or replace function public.vsat_submit_counselling(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $f$
declare
  app text; vp public.vsat_pipeline; ca public.counselling_assignments; v_campus text; mgr boolean;
  pre jsonb; step numeric; rating int; fin jsonb; actual numeric; calc numeric; v_given numeric; v_reason text; v_fb text;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'remarks', 'actual_pct', 'actual_reason', 'feedback']);
  app := public.vsat__txt(p, 'application_id', 64, true);
  select * into vp from public.vsat_pipeline where application_id = app;
  if not found then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  select public.vsat__campus_key(am.campus_applied) into v_campus from public.application_manager am where am.application_id = app;
  mgr := public.vsat__can_manage(v_campus);
  if not mgr and not public.vsat__is_assigned('counsellor', app, vp.attempt_no) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if vp.stage <> 'counselling_scheduled' then raise exception 'WRONG_STAGE' using errcode = '22023'; end if;
  select * into ca from public.counselling_assignments c where c.application_id = app and c.attempt_no = vp.attempt_no order by c.created_at desc limit 1;
  if not found then raise exception 'NEEDS_COUNSELLOR' using errcode = '22023'; end if;
  -- 0227: "Likeliness to pay" (High / Medium / Low = likely / may_or_may_not / unlikely) is required
  v_fb := public.vsat__txt(p, 'feedback', 20, false);
  if v_fb is null then raise exception 'FEEDBACK_REQUIRED' using errcode = '22023'; end if;
  if v_fb not in ('likely', 'may_or_may_not', 'unlikely') then raise exception 'BAD_VALUE: feedback' using errcode = '22023'; end if;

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
    counsellor_feedback = v_fb,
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
    raise notice '0227 part 2: skipped (Phase 4 database: vsat_submit_counselling already takes feedback)';
  else
    raise exception '0227 part 2: vsat_submit_counselling is not the expected version (md5 %); stop', md5(v_def);
  end if;
end $mig$;$zz$;
  rb_part2 text := $zz$do $rb$
declare v_def text := pg_get_functiondef('public.vsat_submit_counselling(jsonb)'::regprocedure);
begin
  if md5(v_def) <> 'c2bec6b520317705b1944e389af797d8' then
    raise notice '0227 rollback part 2: not the 0227 body here (md5 %); vsat_submit_counselling left as it is', md5(v_def);
  else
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
  end if;
end $rb$;$zz$;
  rb_part1 text := $zz$do $rb1$
begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'counselling_assignments' and column_name = 'adjust_pct') then
    raise notice '0227 rollback part 1: Phase 4 database (0184 owns counsellor_feedback); column left as it is';
  else
    alter table public.counselling_assignments drop constraint if exists counselling_assignments_feedback_check;
    alter table public.counselling_assignments drop column if exists counsellor_feedback;
  end if;
end $rb1$;$zz$;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    adm := pg_temp.mk_user('zz-27-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    cou := pg_temp.mk_user('zz-27-cou-' || left(md5(random()::text), 6) || '@example.invalid');
    cou2 := pg_temp.mk_user('zz-27-cou2-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (cou, 'counsellor', null), (cou2, 'counsellor', null);

    -- A. staging (Phase 4): 0227 changes nothing
    staging_def := pg_get_functiondef('public.vsat_submit_counselling(jsonb)'::regprocedure); staging_md5 := md5(staging_def);
    execute mig_part1; execute mig_part2;
    t_name := t_name || text 'A1 on staging''s Phase 4 body 0227 changes nothing'; t_det := t_det || pg_temp.fmd5();
    t_pass := t_pass || (pg_temp.fmd5() = staging_md5);
    execute rb_part2; execute rb_part1;
    select count(*) into n from information_schema.columns where table_schema = 'public' and table_name = 'counselling_assignments' and column_name = 'counsellor_feedback';
    t_name := t_name || text 'A2 ...nor does its rollback (body and column stay)'; t_det := t_det || (pg_temp.fmd5() || ' | column ' || n);
    t_pass := t_pass || (pg_temp.fmd5() = staging_md5 and n = 1);

    -- B. production's body
    execute prod_0215;
    t_name := t_name || text 'B1 the copied text is production''s 0215 body exactly (md5 2defe888…)'; t_det := t_det || pg_temp.fmd5();
    t_pass := t_pass || (pg_temp.fmd5() = '2defe8883e0fe848ba4a5e74f2d1c818');
    execute mig_part2;
    t_name := t_name || text 'B2 0227 part 2 puts Likeliness to pay in (md5 c2bec6b5…)'; t_det := t_det || pg_temp.fmd5();
    t_pass := t_pass || (pg_temp.fmd5() = 'c2bec6b520317705b1944e389af797d8');
    execute mig_part2;
    t_name := t_name || text 'B3 running it again changes nothing'; t_det := t_det || pg_temp.fmd5(); t_pass := t_pass || (pg_temp.fmd5() = 'c2bec6b520317705b1944e389af797d8');

    a1 := pg_temp.mk_app('ZZT-27-A1', cou); a2 := pg_temp.mk_app('ZZT-27-A2', cou); a3 := pg_temp.mk_app('ZZT-27-A3', cou);
    stu := (select am.lead_id from public.application_manager am where am.application_id = a1);

    -- C. refusals
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'remarks', 'zz no answer'));
    t_name := t_name || text 'C1 no Likeliness to pay is refused (FEEDBACK_REQUIRED)'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r->>'message' = 'FEEDBACK_REQUIRED');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'feedback', '  '));
    t_name := t_name || text 'C2 ...and so is a blank answer'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'FEEDBACK_REQUIRED');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'feedback', 'high'));
    t_name := t_name || text 'C3 a value outside likely / may_or_may_not / unlikely is refused'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r->>'message' = 'BAD_VALUE: feedback');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'feedback', 'likely', 'parent_present', 'mother'));
    t_name := t_name || text 'C4 other unknown keys are still refused'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r ? 'sqlstate');
    r := pg_temp.save(stu, jsonb_build_object('application_id', a1, 'feedback', 'likely'));
    t_name := t_name || text 'C5 the student cannot save'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.save(cou2, jsonb_build_object('application_id', a1, 'feedback', 'likely'));
    t_name := t_name || text 'C6 a counsellor not assigned to the student cannot save'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(null, format('select public.vsat_submit_counselling(%L::jsonb)', jsonb_build_object('application_id', a1, 'feedback', 'likely')::text), 'anon');
    t_name := t_name || text 'C7 not callable without login'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'sqlstate' = '42501');
    select count(*) into n from public.counselling_assignments c where c.application_id = a1 and c.submitted_at is not null;
    s := (select vp.stage from public.vsat_pipeline vp where vp.application_id = a1);
    t_name := t_name || text 'C8 after the refusals nothing is saved and the stage has not moved'; t_det := t_det || (n::text || ' saved | ' || s);
    t_pass := t_pass || (n = 0 and s = 'counselling_scheduled');

    -- D. saves
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'feedback', 'likely', 'remarks', 'zz ok'));
    t_name := t_name || text 'D1 the assigned counsellor saves with High (likely)'; t_det := t_det || left(r::text, 160);
    t_pass := t_pass || (r->>'stage' = 'counselled' and not (r->>'overridden')::boolean);
    select format('%s | %s | %s', c.counsellor_feedback, c.counsellor_remarks, (c.submitted_at is not null)::text) into s from public.counselling_assignments c where c.application_id = a1;
    t_name := t_name || text 'D2 the answer is stored as likely with the remarks'; t_det := t_det || s; t_pass := t_pass || (s = 'likely | zz ok | true');
    r := pg_temp.save(adm, jsonb_build_object('application_id', a2, 'feedback', 'unlikely'));
    t_name := t_name || text 'D3 an admin saves Low (unlikely)'; t_det := t_det || left(r::text, 160); t_pass := t_pass || (r->>'stage' = 'counselled');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a3, 'feedback', 'may_or_may_not', 'actual_pct', 0, 'actual_reason', 'zz special case'));
    t_name := t_name || text 'D4 Medium together with the 0215 override still works'; t_det := t_det || left(r::text, 160);
    t_pass := t_pass || ((r->>'actual_pct')::numeric = 0 and r->>'stage' = 'counselled');
    select string_agg(c.counsellor_feedback, ',' order by c.application_id) into s from public.counselling_assignments c where c.application_id in (a1, a2, a3);
    t_name := t_name || text 'D5 the three answers stored'; t_det := t_det || s; t_pass := t_pass || (s = 'likely,unlikely,may_or_may_not');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'feedback', 'unlikely'));
    t_name := t_name || text 'D6 saving again is refused (stage moved on)'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'WRONG_STAGE');
    begin
      update public.counselling_assignments set counsellor_feedback = 'high' where application_id = a1;
      t_name := t_name || text 'D7 the column refuses other values (check)'; t_det := t_det || text 'update went through'; t_pass := t_pass || false;
    exception when check_violation then
      t_name := t_name || text 'D7 the column refuses other values (check)'; t_det := t_det || text 'check_violation'; t_pass := t_pass || true;
    end;

    -- E. security shape and rollback
    select has_function_privilege('anon', p.oid, 'execute')::text || '/' || has_function_privilege('authenticated', p.oid, 'execute')::text
           || '/' || p.prosecdef::text || '/' || coalesce(array_to_string(p.proconfig, ','), '-') into s
      from pg_proc p where p.oid = 'public.vsat_submit_counselling(jsonb)'::regprocedure;
    t_name := t_name || text 'E1 save: signed-in only, definer, empty search_path'; t_det := t_det || s;
    t_pass := t_pass || (s = 'false/true/true/search_path=""');
    execute rb_part2;
    t_name := t_name || text 'E2 the rollback puts production''s 0215 body back (md5 2defe888…)'; t_det := t_det || pg_temp.fmd5();
    t_pass := t_pass || (pg_temp.fmd5() = '2defe8883e0fe848ba4a5e74f2d1c818');
    execute rb_part2;
    t_name := t_name || text 'E3 running the rollback again changes nothing'; t_det := t_det || pg_temp.fmd5(); t_pass := t_pass || (pg_temp.fmd5() = '2defe8883e0fe848ba4a5e74f2d1c818');
    execute mig_part2;
    t_name := t_name || text 'E4 up again after the rollback'; t_det := t_det || pg_temp.fmd5(); t_pass := t_pass || (pg_temp.fmd5() = 'c2bec6b520317705b1944e389af797d8');
    execute staging_def;
    t_name := t_name || text 'E5 staging''s own body restored inside the test'; t_det := t_det || pg_temp.fmd5(); t_pass := t_pass || (pg_temp.fmd5() = staging_md5);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 200) as detail from pg_temp.run_vsat_0227_tests();
