-- Tests for migration 0215 (run on STAGING): JEE 0 = not taken; the counsellor's final % override (production's body).
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP, AFTER 0215 is applied.
-- The last statement returns one row per test: test | pass | detail.
-- Nothing is left behind: everything happens inside a block that is rolled back with a private error code. Staging's own
-- vsat_submit_counselling (Phase 4) is swapped for production's 0083 body only inside that block, to test part 2 the way
-- it runs on production; the texts of 0215 part 2 and of its rollback below are copied from the migration files when this file was made
-- (keep them in step: copy them again when either file changes). Fake data only (@example.invalid, ZZTEST).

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

-- a Pune student with VSAT 153/200, 10th 83, 10th Maths 70; JEE in the application as given
create or replace function pg_temp.mk_app(p_id text, p_jee_reg boolean, p_app_jee numeric, p_app_jm numeric)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '-' || left(md5(random()::text), 6) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
  values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid') on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied,
         exam_obtained_marks, exam_max_marks, class10_percentage, class10_maths_percentage, jee_registered, entrance_percentile, jee_main_maths_percentile)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune',
          153, 200, 83, 70, p_jee_reg, p_app_jee, p_app_jm);
  perform public.vsat__move(p_id, 'vsat_cleared', 'active', 'zz test', 'system', null, null);
  return p_id;
end $$;

-- the latest interview row: score 4.75, passion 5, achievements 5, JEE as given
create or replace function pg_temp.mk_iv(p_app text, p_jee numeric, p_jm numeric)
returns void language sql as $$
  insert into public.interview_assignments (application_id, attempt_no, weighted_avg, rubric_passion, rubric_achievements, jee_pct, jee_maths_pct)
  values (p_app, 1, 4.75, 5, 5, p_jee, p_jm)
$$;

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

create or replace function pg_temp.fdef(p_sig text)
returns text language sql as $$ select pg_get_functiondef(p_sig::regprocedure) $$;

create or replace function pg_temp.run_vsat_0215_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; cou uuid; cou2 uuid; stu uuid; r jsonb; s text; n int; i jsonb; sc jsonb; calc numeric; given numeric;
  a1 text; a2 text; a3 text; a4 text; a5 text; a6 text; staging_def text; staging_md5 text;
  mig_part2 text := $zz$do $mig$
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
end $mig$$zz$;
  rb_part2 text := $zz$do $rb$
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
end $rb$$zz$;
  prod_0083 text := $zz$create or replace function public.vsat_submit_counselling(p jsonb)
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
end $f$$zz$;
  rb_part1 text := $zz$create or replace function public.vsat__scholarship_inputs(p_app text)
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
end $f$$zz$;
  mig_part1 text := $zz$create or replace function public.vsat__scholarship_inputs(p_app text)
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
end $f$$zz$;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    adm := pg_temp.mk_user('zz-15-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    cou := pg_temp.mk_user('zz-15-cou-' || left(md5(random()::text), 6) || '@example.invalid');
    cou2 := pg_temp.mk_user('zz-15-cou2-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (cou, 'counsellor', null), (cou2, 'counsellor', null);

    -- A. part 1: JEE 0 = not taken (0215 is applied on staging)
    a1 := pg_temp.mk_app('ZZT-15-A1', true, null, null);  perform pg_temp.mk_iv(a1, 0, 0);
    a2 := pg_temp.mk_app('ZZT-15-A2', true, 92, 88);      perform pg_temp.mk_iv(a2, 0, 0);
    a3 := pg_temp.mk_app('ZZT-15-A3', true, null, null);  perform pg_temp.mk_iv(a3, 95.5, 91);
    a4 := pg_temp.mk_app('ZZT-15-A4', true, 0, 0);        perform pg_temp.mk_iv(a4, null, null);
    i := public.vsat__scholarship_inputs(a1);
    t_name := t_name || text 'A1 interview JEE 0 and JEE Maths 0 count as not taken'; t_det := t_det || i::text;
    t_pass := t_pass || (i->'jee_pct' = 'null'::jsonb and i->'jee_maths_pct' = 'null'::jsonb);
    sc := public.vsat_calc_scholarship(i, 'pune', null);
    t_name := t_name || text 'A2 ...so the case is "neither" and the score 85.975 (the 20% students of 10 Dec)'; t_det := t_det || (sc - 'award_steps')::text;
    t_pass := t_pass || (sc->>'case' = 'neither' and (sc->>'score')::numeric = 85.975);
    i := public.vsat__scholarship_inputs(a2);
    t_name := t_name || text 'A3 an interview 0 no longer hides a real JEE in the application (92 / 88)'; t_det := t_det || i::text;
    t_pass := t_pass || ((i->>'jee_pct')::numeric = 92 and (i->>'jee_maths_pct')::numeric = 88);
    i := public.vsat__scholarship_inputs(a3);
    t_name := t_name || text 'A4 a real interview JEE stays (95.5 / 91)'; t_det := t_det || i::text;
    t_pass := t_pass || ((i->>'jee_pct')::numeric = 95.5 and (i->>'jee_maths_pct')::numeric = 91);
    i := public.vsat__scholarship_inputs(a4);
    t_name := t_name || text 'A5 an application JEE of 0 also counts as not taken'; t_det := t_det || i::text;
    t_pass := t_pass || (i->'jee_pct' = 'null'::jsonb and i->'jee_maths_pct' = 'null'::jsonb);

    -- B. part 2 on production's body
    staging_def := pg_temp.fdef('public.vsat_submit_counselling(jsonb)');  staging_md5 := md5(staging_def);
    execute prod_0083;
    s := md5(pg_temp.fdef('public.vsat_submit_counselling(jsonb)'));
    t_name := t_name || text 'B1 the rollback''s text is production''s 0083 body exactly (md5 bd2ac3fa…)'; t_det := t_det || s;
    t_pass := t_pass || (s = 'bd2ac3fabbea275414d93802e3f2a883');
    execute mig_part2;
    s := pg_temp.fdef('public.vsat_submit_counselling(jsonb)');
    t_name := t_name || text 'B2 0215 part 2 puts the override in on production''s body'; t_det := t_det || md5(s);
    t_pass := t_pass || (position('''actual_pct'', ''actual_reason'']' in s) > 0);
    execute mig_part2;
    t_name := t_name || text 'B3 running part 2 again changes nothing'; t_det := t_det || md5(pg_temp.fdef('public.vsat_submit_counselling(jsonb)'));
    t_pass := t_pass || (md5(pg_temp.fdef('public.vsat_submit_counselling(jsonb)')) = md5(s));

    a5 := pg_temp.mk_app('ZZT-15-A5', true, null, null);  perform pg_temp.mk_iv(a5, 0, 0);
    a6 := pg_temp.mk_app('ZZT-15-A6', true, null, null);  perform pg_temp.mk_iv(a6, 0, 0);
    perform public.vsat__move(a5, 'counselling_scheduled', 'active', 'zz test', 'system', null, null);
    perform public.vsat__move(a6, 'counselling_scheduled', 'active', 'zz test', 'system', null, null);
    insert into public.counselling_assignments (application_id, attempt_no, counsellor_id, slot_datetime)
    values (a5, 1, cou, now() + interval '1 hour'), (a6, 1, cou, now() + interval '2 hours');
    stu := (select am.lead_id from public.application_manager am where am.application_id = a5);
    r := pg_temp.call_as(cou, format('select public.vsat_scholarship_preview(%L)', a5));
    sc := r;
    calc := (public.vsat_calc_final_scholarship((sc->>'auto_step')::numeric, (sc->>'jee_floor')::numeric, (sc->>'special_rating')::int, 'pune')->>'pct')::numeric;
    given := case when calc >= 10 then calc - 7 else calc + 7 end;
    t_name := t_name || text 'B4 setup: the counsellor sees the system % (case neither, no JEE)'; t_det := t_det || (coalesce(sc->>'case', left(r::text, 100)) || ' | system ' || coalesce(calc::text, '?'));
    t_pass := t_pass || (sc->>'case' = 'neither' and calc is not null);

    r := pg_temp.save(cou, jsonb_build_object('application_id', a5, 'actual_pct', given));
    t_name := t_name || text 'C1 a different % without a reason is refused (REASON_REQUIRED)'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r->>'message' = 'REASON_REQUIRED');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a5, 'actual_pct', given, 'actual_reason', ' x '));
    t_name := t_name || text 'C2 ...and so is a reason under 3 characters'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r->>'message' = 'REASON_REQUIRED');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a5, 'actual_pct', 52.5, 'actual_reason', 'zz reason'));
    t_name := t_name || text 'C3 only whole numbers'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'BAD_VALUE: actual_pct');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a5, 'actual_pct', 101, 'actual_reason', 'zz reason'));
    t_name := t_name || text 'C4 only 0 to 100'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' like 'BAD_VALUE%');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a5, 'actual_pct', '60', 'actual_reason', 'zz reason'));
    t_name := t_name || text 'C5 a % sent as text is refused'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r ? 'sqlstate');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a5, 'chosen_step', 70));
    t_name := t_name || text 'C6 other keys (the old chosen_step) are still refused'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r ? 'sqlstate');
    r := pg_temp.save(stu, jsonb_build_object('application_id', a5, 'actual_pct', 100, 'actual_reason', 'zz mine'));
    t_name := t_name || text 'C7 the student cannot save'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.save(cou2, jsonb_build_object('application_id', a5, 'actual_pct', 100, 'actual_reason', 'zz other'));
    t_name := t_name || text 'C8 a counsellor not assigned to the student cannot save'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(null, format('select public.vsat_submit_counselling(%L::jsonb)', jsonb_build_object('application_id', a5)::text), 'anon');
    t_name := t_name || text 'C9 not callable without login'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'sqlstate' = '42501');
    select count(*) into n from public.counselling_assignments c where c.application_id = a5 and c.submitted_at is not null;
    t_name := t_name || text 'C10 after all those refusals nothing is saved and the stage has not moved';
    s := (select vp.stage from public.vsat_pipeline vp where vp.application_id = a5); t_det := t_det || (n::text || ' saved | ' || s);
    t_pass := t_pass || (n = 0 and s = 'counselling_scheduled');

    r := pg_temp.save(cou, jsonb_build_object('application_id', a5, 'actual_pct', given, 'actual_reason', '  zz JEE was typed as 0  ', 'remarks', 'zz ok'));
    t_name := t_name || text 'D1 the assigned counsellor gives another % with a reason'; t_det := t_det || left(r::text, 160);
    t_pass := t_pass || ((r->>'actual_pct')::numeric = given and (r->>'calculated_pct')::numeric = calc and (r->>'overridden')::boolean and r->>'stage' = 'counselled');
    select format('calc %s | actual %s | reason %s | sch %s', c.calculated_pct, c.actual_pct, c.actual_reason, c.scholarship_pct) into s
      from public.counselling_assignments c where c.application_id = a5;
    t_name := t_name || text 'D2 the row keeps the system % and the given % with the trimmed reason'; t_det := t_det || s;
    t_pass := t_pass || (s = format('calc %s | actual %s | reason zz JEE was typed as 0 | sch %s', calc, given, given));
    select format('%s / %s / %s', am.scholarship_pct_1, am.scholarship_percentage, am.counselling_status_1) into s
      from public.application_manager am where am.application_id = a5;
    t_name := t_name || text 'D3 the application gets the given %'; t_det := t_det || s; t_pass := t_pass || (s = format('%s / %s / done', given, given));
    r := pg_temp.save(cou, jsonb_build_object('application_id', a6, 'actual_pct', calc));
    t_name := t_name || text 'D4 the system % typed again needs no reason'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || ((r->>'actual_pct')::numeric = calc and not (r->>'overridden')::boolean);
    select format('%s | %s | %s', c.actual_pct, coalesce(c.actual_reason, '(none)'), c.calculated_pct) into s from public.counselling_assignments c where c.application_id = a6;
    t_name := t_name || text 'D5 ...and no reason is stored'; t_det := t_det || s; t_pass := t_pass || (s = format('%s | (none) | %s', calc, calc));
    update public.vsat_pipeline set stage = 'counselling_scheduled' where application_id = a6;
    update public.counselling_assignments set submitted_at = null where application_id = a6;
    r := pg_temp.save(adm, jsonb_build_object('application_id', a6, 'remarks', 'zz no override'));
    t_name := t_name || text 'D6 no % sent: the system % is saved (as before 0215), here by an admin'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || ((r->>'actual_pct')::numeric = calc and not (r->>'overridden')::boolean);

    -- E. security shape and rollback
    select string_agg(p.proname || ':' || has_function_privilege('anon', p.oid, 'execute')::text || '/' || has_function_privilege('authenticated', p.oid, 'execute')::text
                      || '/' || p.prosecdef::text || '/' || coalesce(array_to_string(p.proconfig, ','), '-'), ' ; ' order by p.proname) into s
      from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('vsat__scholarship_inputs', 'vsat_submit_counselling');
    t_name := t_name || text 'E1 inputs closed to browsers; save: signed-in only; both definer + empty search_path'; t_det := t_det || s;
    t_pass := t_pass || (s = 'vsat__scholarship_inputs:false/false/true/search_path="" ; vsat_submit_counselling:false/true/true/search_path=""');
    execute rb_part2;
    s := md5(pg_temp.fdef('public.vsat_submit_counselling(jsonb)'));
    t_name := t_name || text 'E2 the rollback puts production''s body back (md5 bd2ac3fa…)'; t_det := t_det || s; t_pass := t_pass || (s = 'bd2ac3fabbea275414d93802e3f2a883');
    execute staging_def;
    execute mig_part2;
    s := md5(pg_temp.fdef('public.vsat_submit_counselling(jsonb)'));
    t_name := t_name || text 'E3 on staging''s Phase 4 body part 2 changes nothing'; t_det := t_det || s; t_pass := t_pass || (s = staging_md5);
    execute rb_part2;
    s := md5(pg_temp.fdef('public.vsat_submit_counselling(jsonb)'));
    t_name := t_name || text 'E4 ...and neither does its rollback'; t_det := t_det || s; t_pass := t_pass || (s = staging_md5);
    execute rb_part1;
    s := md5(pg_temp.fdef('public.vsat__scholarship_inputs(text)'));
    t_name := t_name || text 'E5 the rollback puts the inputs function back (md5 b47baa60…)'; t_det := t_det || s; t_pass := t_pass || (s = 'b47baa60afe14647c666eb7a2fe15e90');
    execute mig_part1;
    i := public.vsat__scholarship_inputs(a1);
    t_name := t_name || text 'E6 part 1 again: JEE 0 is empty again'; t_det := t_det || i::text; t_pass := t_pass || (i->'jee_pct' = 'null'::jsonb);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 200) as detail from pg_temp.run_vsat_0215_tests();
