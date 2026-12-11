-- Tests for migration 0217 (STAGING ONLY): the counsellor's "Override %" next to sir's ±5 adjustment.
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP, AFTER 0217 is applied.
-- The last statement returns one row per test: test | pass | detail.
--
-- A. shape and rights · B. what is refused · C. what is saved (override, ±5, neither) and what the Counselling table shows
-- · D. the data step for rows saved with production's 0215 override · E. rollback and re-apply (md5 of every function).
-- Nothing is left behind: everything happens inside a block that is rolled back with a private error code. The texts of
-- 0217 and of its rollback below are copied from the two files when this file was made (keep them in step: copy them
-- again when either file changes). Fake data only (@example.invalid, ZZTEST).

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

-- a Pune student (VSAT 153/200, 10th 83, 10th Maths 70, no JEE) at "counselling scheduled", with an interview
-- (score 4.75, passion 5, achievements 5) and a counselling booking with p_cou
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
  insert into public.counselling_assignments (application_id, attempt_no, counsellor_id, slot_datetime)
  values (p_id, 1, p_cou, date_trunc('minute', now()) + interval '1 day' + (select count(*) from public.counselling_assignments) * interval '7 minutes');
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

create or replace function pg_temp.fmd5(p_sig text)
returns text language sql as $$ select md5(pg_get_functiondef(p_sig::regprocedure)) $$;

-- one line per function: md5 + who may run it (what a rollback must put back exactly)
create or replace function pg_temp.snap()
returns text language sql as $$
  select string_agg(p.proname || '=' || md5(pg_get_functiondef(p.oid)) || '/' || coalesce(array_to_string(p.proacl, ','), 'default')
                    || '/' || p.prosecdef::text || '/' || coalesce(array_to_string(p.proconfig, ','), '-'), ' ; ' order by p.proname)
    from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('vsat_submit_counselling', 'vsat__grid_catalog', 'vsat__grid')
$$;

create or replace function pg_temp.rights()
returns text language sql as $$
  select string_agg(p.proname || '=' || coalesce(array_to_string(p.proacl, ','), 'default') || '/' || p.prosecdef::text
                    || '/' || coalesce(array_to_string(p.proconfig, ','), '-'), ' ; ' order by p.proname)
    from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('vsat_submit_counselling', 'vsat__grid_catalog', 'vsat__grid')
$$;

create or replace function pg_temp.md5s()
returns text language sql as $$
  select pg_temp.fmd5('public.vsat__grid(jsonb, integer, boolean, boolean)') || ' ' || pg_temp.fmd5('public.vsat__grid_catalog()')
         || ' ' || pg_temp.fmd5('public.vsat_submit_counselling(jsonb)')
$$;

create or replace function pg_temp.cols()
returns text language sql as $$
  select coalesce(string_agg(column_name, ',' order by column_name), '-') from information_schema.columns
   where table_schema = 'public' and table_name = 'counselling_assignments' and column_name in ('override_pct', 'override_reason')
$$;

create or replace function pg_temp.run_vsat_0217_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; cou uuid; cou2 uuid; stu uuid; r jsonb; s text; n int; calc numeric; given numeric;
  a1 text; a2 text; a3 text; a4 text; a5 text; up_snap text; up_rights text; rb_snap text; ids jsonb;
  mig text := $zz$-- 0217 · VSAT counselling: a separate "Override %" next to sir's ±5 adjustment — STAGING FIRST
--
-- Decision (owner, 10 Dec 2026, Release A plan D1): counsellors keep sir's rule (the formula's % plus a whole −5 … +5,
-- with a reason, 0184) and also get an "Override %" for special cases: any whole % from 0 to 100, always with a reason.
-- The Counselling table shows both, so anyone can see when sir's rule was bypassed.
--
--   final % = the override when one is given, else the formula's % + the adjustment (kept within 0–100)
--   the adjustment and the override are never sent together (OVERRIDE_WITH_ADJUST)
--
-- What changes:
--   counselling_assignments          + override_pct (whole 0–100) and override_reason (3–500 characters), both or neither
--   (data) rows saved with production's 0215 override (a final % different from the formula's, no ±5) → moved into the
--          two new columns, so they show as an override after Release A and not as "the counsellor's adjustment".
--          Staging has none of these rows (checked 10 Dec 2026: 0).
--   vsat_submit_counselling(p)       the Phase 4 body (0186) restated + the two new request keys. Everything else is as
--                                    before: same checks, same rights, saving still does not move the stage.
--   vsat__grid_catalog()             + two Counselling columns: cs_override_pct (114), cs_override_reason (115)
--   vsat__grid(jsonb, int, bool, bool)  the counselling row also carries the two values
-- The two grid functions are patched in place (as 0204 did): each replaced text must occur exactly once, otherwise
-- nothing is applied. Running this file again changes nothing.
--
-- Needs the Phase 4 counselling objects (0184 / 0186: adjust_pct, offline_form_filled) and 0193's grid bodies. On
-- production this runs in Release A after those (and after 0204's re-run), never before.
-- Security: vsat_submit_counselling stays SECURITY DEFINER with an empty search_path, signed-in only (rights are checked
-- inside: admins / the campus managers, or the counsellor assigned to the student). The table stays closed to browsers.
-- Rollback: supabase/rollback/0217_vsat_counselling_override_pct_down.sql
-- Tests:    supabase/tests/vsat_counselling_override_pct.test.sql (+ vsat_grid, vsat_scholarship_columns)

-- ═════════════ 0. what must be there first ═════════════

do $pre$
declare d text;
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'counselling_assignments' and column_name = 'adjust_pct')
     or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'counselling_assignments' and column_name = 'offline_form_filled') then
    raise exception '0217: needs the Phase 4 counselling columns (apply 0184 and 0186 first)';
  end if;
  d := pg_get_functiondef('public.vsat_submit_counselling(jsonb)'::regprocedure);
  -- the Phase 4 body (0186) or this migration's own body; anything else is a body this file was not written for
  if position('''adjust_reason'', ''offline_form_filled''' in d) = 0 then
    raise exception '0217: vsat_submit_counselling is not the Phase 4 body (md5 %); apply 0186 first', md5(d);
  end if;
  if to_regprocedure('public.vsat__grid_catalog()') is null or to_regprocedure('public.vsat__grid(jsonb, integer, boolean, boolean)') is null then
    raise exception '0217: needs the VSAT grid functions';
  end if;
end $pre$;

-- ═════════════ 1. the two columns ═════════════

alter table public.counselling_assignments add column if not exists override_pct numeric;
alter table public.counselling_assignments add column if not exists override_reason text;

do $con$
begin
  if not exists (select 1 from pg_constraint where conname = 'counselling_assignments_override_chk'
                  and conrelid = 'public.counselling_assignments'::regclass) then
    alter table public.counselling_assignments add constraint counselling_assignments_override_chk check (
      (override_pct is null and override_reason is null)
      or (override_pct >= 0 and override_pct <= 100 and override_pct = trunc(override_pct)
          and override_reason is not null and char_length(override_reason) between 3 and 500));
  end if;
end $con$;

comment on column public.counselling_assignments.override_pct is
  '0217: the counsellor''s "Override %" (special cases): replaces the formula''s % ± the adjustment. Whole 0–100, with override_reason.';
comment on column public.counselling_assignments.override_reason is
  '0217: why the override was given (3–500 characters). The ±5 adjustment''s reason stays in actual_reason.';

-- ═════════════ 2. rows saved with production's 0215 override ═════════════
-- 0215 (production, 10 Dec 2026) let the counsellor type the final % with a reason; it saved the formula's % in
-- calculated_pct, the given % in actual_pct and the reason in actual_reason. With Phase 4 actual_reason is the ±5's
-- reason, so those rows move to the override columns (the final % itself does not change).

update public.counselling_assignments c
   set override_pct = c.actual_pct, override_reason = btrim(c.actual_reason), actual_reason = null
 where c.submitted_at is not null
   and c.override_pct is null
   and coalesce(c.adjust_pct, 0) = 0
   and c.actual_pct is not null and c.calculated_pct is not null and c.actual_pct <> c.calculated_pct
   and c.actual_pct >= 0 and c.actual_pct <= 100 and c.actual_pct = trunc(c.actual_pct)
   and c.actual_reason is not null and char_length(btrim(c.actual_reason)) between 3 and 500;

-- ═════════════ 3. saving the counselling form ═════════════

create or replace function public.vsat_submit_counselling(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $function$
declare
  app text; vp public.vsat_pipeline; ca public.counselling_assignments; v_campus text; mgr boolean;
  pre jsonb; step numeric; rating int; fin jsonb; actual numeric;
  v_fb text; v_par text; v_conn boolean; v_heard text; v_adj numeric; v_areason text; v_off boolean;
  v_ovr numeric; v_oreason text;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'remarks', 'feedback', 'parent_present', 'connected_students',
                                           'heard_from', 'adjust_pct', 'adjust_reason', 'offline_form_filled',
                                           'override_pct', 'override_reason']);
  app := public.vsat__txt(p, 'application_id', 64, true);
  select * into vp from public.vsat_pipeline where application_id = app;
  if not found then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  select public.vsat__campus_key(am.campus_applied) into v_campus from public.application_manager am where am.application_id = app;
  mgr := public.vsat__can_manage(v_campus);
  if not mgr and not public.vsat__is_assigned('counsellor', app, vp.attempt_no) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if vp.stage not in ('pi_cleared', 'counselling_scheduled', 'counselled', 'counselling_not_appeared') then raise exception 'WRONG_STAGE' using errcode = '22023'; end if;
  select * into ca from public.counselling_assignments c where c.application_id = app and c.attempt_no = vp.attempt_no order by c.created_at desc limit 1;
  if not found then raise exception 'NEEDS_COUNSELLOR' using errcode = '22023'; end if;
  -- vsat_manual_stages: the stage no longer moves on after the form, so "submit once" is checked here
  if ca.submitted_at is not null then raise exception 'ALREADY_COUNSELLED' using errcode = '22023'; end if;
  -- vsat_counselling_phase4: the "Selected for counselling" sheet's counsellor columns, and the counsellor's adjustment of
  -- the formula's % ("maybe 5 % extra or less"): a whole number from -5 to +5, with a reason when it is not 0
  v_fb := public.vsat__txt(p, 'feedback', 20, false);
  if v_fb is not null and v_fb not in ('likely', 'may_or_may_not', 'unlikely') then raise exception 'BAD_VALUE: feedback' using errcode = '22023'; end if;
  v_par := public.vsat__txt(p, 'parent_present', 20, false);
  if v_par is not null and v_par not in ('no', 'mother', 'father', 'both', 'guardian', 'sibling', 'other') then
    raise exception 'BAD_VALUE: parent_present' using errcode = '22023';
  end if;
  v_conn := public.vsat__bool(p, 'connected_students', false);
  v_off := public.vsat__bool(p, 'offline_form_filled', false);  -- vsat_counselling_offline: the sheet's "Offline Form Filled"
  v_heard := public.vsat__txt(p, 'heard_from', 300, false);
  v_adj := coalesce(public.vsat__num(p, 'adjust_pct', -5, 5, false), 0);
  if v_adj <> round(v_adj) then raise exception 'BAD_VALUE: adjust_pct' using errcode = '22023'; end if;
  v_areason := public.vsat__txt(p, 'adjust_reason', 500, false);
  if v_adj <> 0 and v_areason is null then raise exception 'BAD_VALUE: adjust_reason' using errcode = '22023'; end if;
  -- vsat_counselling_override_pct (0217): the counsellor's "Override %" for special cases — any whole % from 0 to 100,
  -- always with a reason of 3 or more characters. It replaces the formula's % and is never combined with the adjustment.
  v_ovr := public.vsat__num(p, 'override_pct', 0, 100, false);
  if v_ovr is not null and v_ovr <> round(v_ovr) then raise exception 'BAD_VALUE: override_pct' using errcode = '22023'; end if;
  v_oreason := public.vsat__txt(p, 'override_reason', 500, false);
  if v_ovr is not null and (v_oreason is null or char_length(v_oreason) < 3) then raise exception 'BAD_VALUE: override_reason' using errcode = '22023'; end if;
  if v_ovr is null and v_oreason is not null then raise exception 'BAD_VALUE: override_pct' using errcode = '22023'; end if;
  if v_ovr is not null and v_adj <> 0 then raise exception 'OVERRIDE_WITH_ADJUST' using errcode = '22023'; end if;

  pre := public.vsat_scholarship_preview(app);
  step := (pre->>'auto_step')::numeric;  -- sheet column BK, never from the request
  if step is null then raise exception 'NO_BAND' using errcode = '22023'; end if;
  rating := (pre->>'special_rating')::int;  -- from the interview (achievements), never from the request
  fin := public.vsat_calc_final_scholarship(step, (pre->>'jee_floor')::numeric, rating, v_campus);
  -- the formula's % plus the counsellor's -5..+5, kept within 0–100; or the override (0217)
  actual := coalesce(v_ovr, least(100, greatest(0, (fin->>'pct')::numeric + v_adj)));

  update public.counselling_assignments c set
    calc_score = (pre->>'score')::numeric, calc_case = pre->>'case', calc_category = (pre->>'category')::int, award_steps = pre->'award_steps',
    calc_inputs = pre->'inputs', chosen_step = step, jee_floor = (pre->>'jee_floor')::numeric, special_rating = rating,
    bonus_applied = (fin->>'bonus_applied')::boolean, calculated_pct = (fin->>'pct')::numeric, actual_pct = actual,
    actual_reason = case when v_adj <> 0 then v_areason end, counsellor_remarks = public.vsat__txt(p, 'remarks', 2000, false),
    adjust_pct = v_adj, override_pct = v_ovr, override_reason = case when v_ovr is not null then v_oreason end,
    counsellor_feedback = v_fb, parent_present = v_par, connected_students = v_conn, heard_from = v_heard, offline_form_filled = v_off,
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

  -- vsat_manual_stages: submitting only saves the counselling; the stage is changed by hand
  return jsonb_build_object('step', step, 'calculated_pct', fin->'pct', 'actual_pct', actual, 'adjust_pct', v_adj, 'override_pct', v_ovr,
                            'category', pre->'category', 'bonus_applied', fin->'bonus_applied',
                            'special_rating', rating, 'jee_floor_applied', fin->'jee_floor_applied', 'stage', (select vp2.stage from public.vsat_pipeline vp2 where vp2.application_id = app));
end $function$;

revoke all on function public.vsat_submit_counselling(jsonb) from public, anon;
grant execute on function public.vsat_submit_counselling(jsonb) to authenticated;

-- ═════════════ 4. the Counselling table: two more columns (patched in place) ═════════════

create or replace function pg_temp.vsat_0217_patch(p_fn regprocedure, p_from text, p_to text)
returns text language plpgsql as $$
declare d text; m text; n int;
begin
  d := pg_get_functiondef(p_fn);
  m := md5(d);
  if position(p_to in d) > 0 then
    return format('%s: already has the override columns (md5 %s), left alone', p_fn, m);
  end if;
  n := (length(d) - length(replace(d, p_from, ''))) / length(p_from);
  if n <> 1 then raise exception '0217: % (md5 %) — the text to replace was found % times (must be once)', p_fn, m, n; end if;
  execute replace(d, p_from, p_to);
  if position(p_to in pg_get_functiondef(p_fn)) = 0 then raise exception '0217: % did not take the change', p_fn; end if;
  return format('%s: patched (md5 %s → %s)', p_fn, m, md5(pg_get_functiondef(p_fn)));
end $$;

do $grid$
begin
  raise notice '%', pg_temp.vsat_0217_patch('public.vsat__grid_catalog()',
    $f$('cs_proposed_fee',            'Counselling', 'num',   113)$f$,
    $t$('cs_proposed_fee',            'Counselling', 'num',   113),
      -- vsat_counselling_override_pct (0217): the counsellor's Override % (special cases) and its reason
      ('cs_override_pct',            'Counselling', 'num',   114), ('cs_override_reason',    'Counselling', 'text',  115)$t$);
  raise notice '%', pg_temp.vsat_0217_patch('public.vsat__grid(jsonb, integer, boolean, boolean)',
    $f$'cs_submitted_at', ca.submitted_at, 'cs_offline_form_filled', ca.offline_form_filled) csf$f$,
    $t$'cs_submitted_at', ca.submitted_at, 'cs_offline_form_filled', ca.offline_form_filled,
                                  'cs_override_pct', ca.override_pct, 'cs_override_reason', ca.override_reason) csf$t$);
end $grid$;

drop function pg_temp.vsat_0217_patch(regprocedure, text, text);
-- create or replace keeps each grid function's grants; nothing else changes there
$zz$;
  rb text := $zz$-- Rollback of 0217 (VSAT counselling: Override %) — STAGING FIRST
--
-- Puts back: vsat_submit_counselling = the Phase 4 body (0186, staging md5 d7bee3a51f220e0a498ed825ff191b89),
-- vsat__grid_catalog / vsat__grid without the two override columns (the texts 0217 added are taken out again; each must
-- occur exactly once), and counselling_assignments without override_pct / override_reason.
-- No saved scholarship changes: the final % stays in actual_pct / scholarship_pct. An override's reason is kept by moving
-- it to actual_reason (where 0215 kept it on production), so nothing written by a counsellor is lost.
-- Running this file twice changes nothing the second time.

-- ═════════════ 1. the counselling form: the Phase 4 body (0186), word for word ═════════════

create or replace function public.vsat_submit_counselling(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  app text; vp public.vsat_pipeline; ca public.counselling_assignments; v_campus text; mgr boolean;
  pre jsonb; step numeric; rating int; fin jsonb; actual numeric;
  v_fb text; v_par text; v_conn boolean; v_heard text; v_adj numeric; v_areason text; v_off boolean;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'remarks', 'feedback', 'parent_present', 'connected_students',
                                           'heard_from', 'adjust_pct', 'adjust_reason', 'offline_form_filled']);
  app := public.vsat__txt(p, 'application_id', 64, true);
  select * into vp from public.vsat_pipeline where application_id = app;
  if not found then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  select public.vsat__campus_key(am.campus_applied) into v_campus from public.application_manager am where am.application_id = app;
  mgr := public.vsat__can_manage(v_campus);
  if not mgr and not public.vsat__is_assigned('counsellor', app, vp.attempt_no) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  if vp.stage not in ('pi_cleared', 'counselling_scheduled', 'counselled', 'counselling_not_appeared') then raise exception 'WRONG_STAGE' using errcode = '22023'; end if;
  select * into ca from public.counselling_assignments c where c.application_id = app and c.attempt_no = vp.attempt_no order by c.created_at desc limit 1;
  if not found then raise exception 'NEEDS_COUNSELLOR' using errcode = '22023'; end if;
  -- vsat_manual_stages: the stage no longer moves on after the form, so "submit once" is checked here
  if ca.submitted_at is not null then raise exception 'ALREADY_COUNSELLED' using errcode = '22023'; end if;
  -- vsat_counselling_phase4: the "Selected for counselling" sheet's counsellor columns, and the counsellor's adjustment of
  -- the formula's % ("maybe 5 % extra or less"): a whole number from -5 to +5, with a reason when it is not 0
  v_fb := public.vsat__txt(p, 'feedback', 20, false);
  if v_fb is not null and v_fb not in ('likely', 'may_or_may_not', 'unlikely') then raise exception 'BAD_VALUE: feedback' using errcode = '22023'; end if;
  v_par := public.vsat__txt(p, 'parent_present', 20, false);
  if v_par is not null and v_par not in ('no', 'mother', 'father', 'both', 'guardian', 'sibling', 'other') then
    raise exception 'BAD_VALUE: parent_present' using errcode = '22023';
  end if;
  v_conn := public.vsat__bool(p, 'connected_students', false);
  v_off := public.vsat__bool(p, 'offline_form_filled', false);  -- vsat_counselling_offline: the sheet's "Offline Form Filled"
  v_heard := public.vsat__txt(p, 'heard_from', 300, false);
  v_adj := coalesce(public.vsat__num(p, 'adjust_pct', -5, 5, false), 0);
  if v_adj <> round(v_adj) then raise exception 'BAD_VALUE: adjust_pct' using errcode = '22023'; end if;
  v_areason := public.vsat__txt(p, 'adjust_reason', 500, false);
  if v_adj <> 0 and v_areason is null then raise exception 'BAD_VALUE: adjust_reason' using errcode = '22023'; end if;

  pre := public.vsat_scholarship_preview(app);
  step := (pre->>'auto_step')::numeric;  -- sheet column BK, never from the request
  if step is null then raise exception 'NO_BAND' using errcode = '22023'; end if;
  rating := (pre->>'special_rating')::int;  -- from the interview (achievements), never from the request
  fin := public.vsat_calc_final_scholarship(step, (pre->>'jee_floor')::numeric, rating, v_campus);
  -- formula only (Q8): no hand-typed %; vsat_counselling_phase4: plus the counsellor's -5..+5, kept within 0–100
  actual := least(100, greatest(0, (fin->>'pct')::numeric + v_adj));

  update public.counselling_assignments c set
    calc_score = (pre->>'score')::numeric, calc_case = pre->>'case', calc_category = (pre->>'category')::int, award_steps = pre->'award_steps',
    calc_inputs = pre->'inputs', chosen_step = step, jee_floor = (pre->>'jee_floor')::numeric, special_rating = rating,
    bonus_applied = (fin->>'bonus_applied')::boolean, calculated_pct = (fin->>'pct')::numeric, actual_pct = actual,
    actual_reason = case when v_adj <> 0 then v_areason end, counsellor_remarks = public.vsat__txt(p, 'remarks', 2000, false),
    adjust_pct = v_adj, counsellor_feedback = v_fb, parent_present = v_par, connected_students = v_conn, heard_from = v_heard, offline_form_filled = v_off,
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

  -- vsat_manual_stages: submitting only saves the counselling; the stage is changed by hand
  return jsonb_build_object('step', step, 'calculated_pct', fin->'pct', 'actual_pct', actual, 'adjust_pct', v_adj, 'category', pre->'category', 'bonus_applied', fin->'bonus_applied',
                            'special_rating', rating, 'jee_floor_applied', fin->'jee_floor_applied', 'stage', (select vp2.stage from public.vsat_pipeline vp2 where vp2.application_id = app));
end $$;

revoke all on function public.vsat_submit_counselling(jsonb) from public, anon;
grant execute on function public.vsat_submit_counselling(jsonb) to authenticated;

-- ═════════════ 2. the Counselling table: the two columns out again ═════════════

create or replace function pg_temp.vsat_0217_unpatch(p_fn regprocedure, p_added text, p_orig text)
returns text language plpgsql as $$
declare d text; m text; n int;
begin
  d := pg_get_functiondef(p_fn);
  m := md5(d);
  if position(p_added in d) = 0 then
    return format('%s: has no override columns (md5 %s), left alone', p_fn, m);
  end if;
  n := (length(d) - length(replace(d, p_added, ''))) / length(p_added);
  if n <> 1 then raise exception '0217 rollback: % (md5 %) — the added text was found % times (must be once)', p_fn, m, n; end if;
  execute replace(d, p_added, p_orig);
  return format('%s: put back (md5 %s → %s)', p_fn, m, md5(pg_get_functiondef(p_fn)));
end $$;

do $grid$
begin
  raise notice '%', pg_temp.vsat_0217_unpatch('public.vsat__grid_catalog()',
    $t$('cs_proposed_fee',            'Counselling', 'num',   113),
      -- vsat_counselling_override_pct (0217): the counsellor's Override % (special cases) and its reason
      ('cs_override_pct',            'Counselling', 'num',   114), ('cs_override_reason',    'Counselling', 'text',  115)$t$,
    $f$('cs_proposed_fee',            'Counselling', 'num',   113)$f$);
  raise notice '%', pg_temp.vsat_0217_unpatch('public.vsat__grid(jsonb, integer, boolean, boolean)',
    $t$'cs_submitted_at', ca.submitted_at, 'cs_offline_form_filled', ca.offline_form_filled,
                                  'cs_override_pct', ca.override_pct, 'cs_override_reason', ca.override_reason) csf$t$,
    $f$'cs_submitted_at', ca.submitted_at, 'cs_offline_form_filled', ca.offline_form_filled) csf$f$);
end $grid$;

drop function pg_temp.vsat_0217_unpatch(regprocedure, text, text);

-- ═════════════ 3. the two columns (their values are kept in actual_pct / actual_reason first) ═════════════

do $col$
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'counselling_assignments' and column_name = 'override_pct') then
    -- an override saves no ±5, so actual_reason is free: the reason goes there (as 0215 kept it); actual_pct already holds the %
    execute 'update public.counselling_assignments c set actual_reason = c.override_reason
              where c.override_pct is not null and c.override_reason is not null and c.actual_reason is null';
  end if;
end $col$;

alter table public.counselling_assignments drop constraint if exists counselling_assignments_override_chk;
alter table public.counselling_assignments drop column if exists override_reason;
alter table public.counselling_assignments drop column if exists override_pct;
$zz$;
  backfill text := $zz$update public.counselling_assignments c
   set override_pct = c.actual_pct, override_reason = btrim(c.actual_reason), actual_reason = null
 where c.submitted_at is not null
   and c.override_pct is null
   and coalesce(c.adjust_pct, 0) = 0
   and c.actual_pct is not null and c.calculated_pct is not null and c.actual_pct <> c.calculated_pct
   and c.actual_pct >= 0 and c.actual_pct <= 100 and c.actual_pct = trunc(c.actual_pct)
   and c.actual_reason is not null and char_length(btrim(c.actual_reason)) between 3 and 500$zz$;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    up_snap := pg_temp.snap(); up_rights := pg_temp.rights();
    adm := pg_temp.mk_user('zz-17-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    cou := pg_temp.mk_user('zz-17-cou-' || left(md5(random()::text), 6) || '@example.invalid');
    cou2 := pg_temp.mk_user('zz-17-cou2-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (cou, 'counsellor', null), (cou2, 'counsellor', null);

    -- ── A. shape and rights ──
    select string_agg(column_name || ':' || data_type, ',' order by column_name) into s from information_schema.columns
     where table_schema = 'public' and table_name = 'counselling_assignments' and column_name in ('override_pct', 'override_reason');
    t_name := t_name || text 'A1 counselling_assignments has override_pct (numeric) and override_reason (text)'; t_det := t_det || coalesce(s, '-');
    t_pass := t_pass || (s = 'override_pct:numeric,override_reason:text');
    t_name := t_name || text 'A2 the both-or-neither check is on the table';
    t_det := t_det || coalesce((select pg_get_constraintdef(oid) from pg_constraint where conname = 'counselling_assignments_override_chk'), '-');
    t_pass := t_pass || exists (select 1 from pg_constraint where conname = 'counselling_assignments_override_chk' and conrelid = 'public.counselling_assignments'::regclass);
    select string_agg(has_function_privilege('anon', p.oid, 'execute')::text || '/' || has_function_privilege('authenticated', p.oid, 'execute')::text
                      || '/' || p.prosecdef::text || '/' || coalesce(array_to_string(p.proconfig, ','), '-'), ';') into s
      from pg_proc p where p.oid = 'public.vsat_submit_counselling(jsonb)'::regprocedure;
    t_name := t_name || text 'A3 the save function: signed-in only, definer, empty search_path'; t_det := t_det || s;
    t_pass := t_pass || (s = 'false/true/true/search_path=""');
    select string_agg(c.key || ':' || c.grp || ':' || c.typ || ':' || c.virt, ',' order by c.key) into s
      from public.vsat__grid_catalog() c where c.key in ('cs_override_pct', 'cs_override_reason', 'cs_adjust_pct');
    t_name := t_name || text 'A4 the Counselling table lists Override % and its reason next to the ±5'; t_det := t_det || coalesce(s, '-');
    t_pass := t_pass || (s = 'cs_adjust_pct:Counselling:num:true,cs_override_pct:Counselling:num:true,cs_override_reason:Counselling:text:true');
    -- ── B. what is refused ──
    a1 := pg_temp.mk_app('ZZT-17-A1', cou);
    stu := (select am.lead_id from public.application_manager am where am.application_id = a1);
    begin
      insert into public.counselling_assignments (application_id, attempt_no, counsellor_id, slot_datetime, override_pct)
      values (a1, 1, cou, now() + interval '3 hours', 50);
      s := 'inserted';
    exception when others then s := sqlstate;
    end;
    t_name := t_name || text 'A5 the table itself refuses an override without a reason'; t_det := t_det || s;
    t_pass := t_pass || (s = '23514');
    r := pg_temp.call_as(cou, format('select public.vsat_scholarship_preview(%L)', a1));
    calc := (public.vsat_calc_final_scholarship((r->>'auto_step')::numeric, (r->>'jee_floor')::numeric, (r->>'special_rating')::int, 'pune')->>'pct')::numeric;
    given := case when calc >= 20 then floor(calc) - 12 else floor(calc) + 12 end;  -- a whole % that differs from the formula's
    t_name := t_name || text 'B0 setup: the counsellor sees the formula % (case neither)'; t_det := t_det || (coalesce(r->>'case', left(r::text, 100)) || ' | formula ' || coalesce(calc::text, '?'));
    t_pass := t_pass || (r->>'case' = 'neither' and calc is not null);

    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'override_pct', given));
    t_name := t_name || text 'B1 an override without a reason is refused'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r->>'message' = 'BAD_VALUE: override_reason');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'override_pct', given, 'override_reason', '  ab  '));
    t_name := t_name || text 'B2 ...and so is a reason under 3 characters (spaces do not count)'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r->>'message' = 'BAD_VALUE: override_reason');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'override_pct', 52.5, 'override_reason', 'zz reason'));
    t_name := t_name || text 'B3 only whole numbers'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'BAD_VALUE: override_pct');
    s := (pg_temp.save(cou, jsonb_build_object('application_id', a1, 'override_pct', 101, 'override_reason', 'zz reason'))->>'message') || ' | '
      || (pg_temp.save(cou, jsonb_build_object('application_id', a1, 'override_pct', -1, 'override_reason', 'zz reason'))->>'message');
    t_name := t_name || text 'B4 only 0 to 100'; t_det := t_det || s; t_pass := t_pass || (s = 'BAD_VALUE: override_pct | BAD_VALUE: override_pct');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'override_pct', '60', 'override_reason', 'zz reason'));
    t_name := t_name || text 'B5 a % sent as text is refused'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'BAD_VALUE: override_pct');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'override_pct', given, 'override_reason', 'zz reason', 'adjust_pct', 3, 'adjust_reason', 'zz adj'));
    t_name := t_name || text 'B6 the ±5 and an override together are refused'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r->>'message' = 'OVERRIDE_WITH_ADJUST');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'override_reason', 'zz reason only'));
    t_name := t_name || text 'B7 a reason with no override % is refused'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r->>'message' = 'BAD_VALUE: override_pct');
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'actual_pct', given, 'actual_reason', 'zz 0215 key'));
    t_name := t_name || text 'B8 production''s 0215 keys (actual_pct) are not taken here: one way to override'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (r ? 'sqlstate' and r->>'message' like 'UNKNOWN_KEY%');
    r := pg_temp.save(stu, jsonb_build_object('application_id', a1, 'override_pct', 100, 'override_reason', 'zz mine'));
    t_name := t_name || text 'B9 the student cannot save'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.save(cou2, jsonb_build_object('application_id', a1, 'override_pct', 100, 'override_reason', 'zz other'));
    t_name := t_name || text 'B10 a counsellor not assigned to the student cannot save'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(null, format('select public.vsat_submit_counselling(%L::jsonb)', jsonb_build_object('application_id', a1)::text), 'anon');
    t_name := t_name || text 'B11 not callable without login'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'sqlstate' = '42501');
    select count(*) into n from public.counselling_assignments c where c.application_id = a1 and c.submitted_at is not null;
    t_name := t_name || text 'B12 after all those refusals nothing is saved'; t_det := t_det || n::text; t_pass := t_pass || (n = 0);

    -- ── C. what is saved ──
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'override_pct', given, 'override_reason', '  zz special case: sibling at Vedam  ',
                                              'adjust_pct', 0, 'remarks', 'zz ok'));
    t_name := t_name || text 'C1 the assigned counsellor saves an override (an adjustment of 0 may come with it)'; t_det := t_det || left(r::text, 200);
    t_pass := t_pass || ((r->>'actual_pct')::numeric = given and (r->>'override_pct')::numeric = given and (r->>'calculated_pct')::numeric = calc
                         and (r->>'adjust_pct')::numeric = 0 and r->>'stage' = 'counselling_scheduled');
    select format('calc %s | adj %s | ovr %s | why %s | actual %s | adj why %s | sch %s', c.calculated_pct, c.adjust_pct, c.override_pct, c.override_reason,
                  c.actual_pct, coalesce(c.actual_reason, '-'), c.scholarship_pct) into s from public.counselling_assignments c where c.application_id = a1;
    t_name := t_name || text 'C2 the row keeps the formula %, the override with its trimmed reason, and the override as the final %'; t_det := t_det || s;
    t_pass := t_pass || (s = format('calc %s | adj 0 | ovr %s | why zz special case: sibling at Vedam | actual %s | adj why - | sch %s', calc, given, given, given));
    select format('%s / %s / %s', am.scholarship_pct_1, am.scholarship_percentage, am.counselling_status_1) into s from public.application_manager am where am.application_id = a1;
    t_name := t_name || text 'C3 the application gets the override'; t_det := t_det || s; t_pass := t_pass || (s = format('%s / %s / done', given, given));
    r := pg_temp.save(cou, jsonb_build_object('application_id', a1, 'override_pct', 10, 'override_reason', 'zz again'));
    t_name := t_name || text 'C4 still saved once (ALREADY_COUNSELLED)'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'ALREADY_COUNSELLED');

    a2 := pg_temp.mk_app('ZZT-17-A2', cou);
    r := pg_temp.save(cou, jsonb_build_object('application_id', a2, 'adjust_pct', 3, 'adjust_reason', 'zz strong projects'));
    select format('%s | adj %s | ovr %s | %s | %s', r->>'actual_pct', c.adjust_pct, coalesce(c.override_pct::text, '-'), coalesce(c.override_reason, '-'), c.actual_reason)
      into s from public.counselling_assignments c where c.application_id = a2;
    t_name := t_name || text 'C5 sir''s ±5 works as before: formula + 3, its reason, no override'; t_det := t_det || s;
    t_pass := t_pass || (s = format('%s | adj 3 | ovr - | - | zz strong projects', least(100, calc + 3)));
    a3 := pg_temp.mk_app('ZZT-17-A3', cou);
    r := pg_temp.save(adm, jsonb_build_object('application_id', a3, 'remarks', 'zz neither'));
    select format('%s | adj %s | ovr %s | %s', r->>'actual_pct', c.adjust_pct, coalesce(c.override_pct::text, '-'), coalesce(r->>'override_pct', 'null')) into s
      from public.counselling_assignments c where c.application_id = a3;
    t_name := t_name || text 'C6 neither: the formula % is saved (here by an admin)'; t_det := t_det || s;
    t_pass := t_pass || (s = format('%s | adj 0 | ovr - | null', calc));
    a4 := pg_temp.mk_app('ZZT-17-A4', cou);
    r := pg_temp.save(cou, jsonb_build_object('application_id', a4, 'override_pct', 0, 'override_reason', 'zz none at all'));
    t_name := t_name || text 'C7 an override of 0 % is allowed (with a reason)'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || ((r->>'actual_pct')::numeric = 0 and (r->>'override_pct')::numeric = 0);

    ids := jsonb_build_array(a1, a2, a3);
    r := pg_temp.call_as(adm, format('select to_jsonb(public.vsat_grid_list(%L::jsonb))', jsonb_build_object('application_ids', ids,
           'columns', '["counselling_calculated_pct","cs_adjust_pct","cs_override_pct","cs_override_reason","counselling_pct"]'::jsonb, 'limit', 50)::text));
    select string_agg(x->>'application_id' || '=' || coalesce(x->>'counselling_calculated_pct', '-') || '/' || coalesce(x->>'cs_adjust_pct', '-') || '/'
                      || coalesce(x->>'cs_override_pct', '-') || '/' || coalesce(x->>'cs_override_reason', '-') || '/' || coalesce(x->>'counselling_pct', '-'), ' ' order by x->>'application_id')
      into s from jsonb_array_elements(coalesce(r->'rows', '[]'::jsonb)) x;
    t_name := t_name || text 'C8 the Counselling table shows formula / ±5 / override / reason / final for each'; t_det := t_det || coalesce(s, left(r::text, 200));
    t_pass := t_pass || coalesce(s = format('ZZT-17-A1=%s/0/%s/zz special case: sibling at Vedam/%s ZZT-17-A2=%s/3/-/-/%s ZZT-17-A3=%s/0/-/-/%s',
                                            calc, given, given, calc, least(100, calc + 3), calc, calc), false);

    -- ── D. rows saved with production's 0215 override ──
    a5 := pg_temp.mk_app('ZZT-17-A5', cou);
    -- what 0215 saved on production: the formula's % in calculated_pct, the given % in actual_pct, the reason in actual_reason,
    -- and (before Release A) no adjust_pct value
    update public.counselling_assignments c set submitted_at = now(), attendance = 'done', calculated_pct = 50, actual_pct = 60,
           actual_reason = ' zz JEE was typed as 0 ', scholarship_pct = 60, adjust_pct = null where c.application_id = a5;
    execute backfill;
    select format('ovr %s | why %s | adj why %s | actual %s', c.override_pct, c.override_reason, coalesce(c.actual_reason, '-'), c.actual_pct) into s
      from public.counselling_assignments c where c.application_id = a5;
    t_name := t_name || text 'D1 a 0215 override moves to the override columns; the final % does not change'; t_det := t_det || s;
    t_pass := t_pass || (s = 'ovr 60 | why zz JEE was typed as 0 | adj why - | actual 60');
    select format('%s|%s|%s', c.adjust_pct, coalesce(c.override_pct::text, '-'), c.actual_reason) into s from public.counselling_assignments c where c.application_id = a2;
    t_name := t_name || text 'D2 a ±5 row is left alone'; t_det := t_det || s; t_pass := t_pass || (s = '3|-|zz strong projects');
    select format('%s|%s', coalesce(c.override_pct::text, '-'), c.actual_pct) into s from public.counselling_assignments c where c.application_id = a3;
    t_name := t_name || text 'D3 a formula-only row is left alone'; t_det := t_det || s; t_pass := t_pass || (s = format('-|%s', calc));

    -- ── E. rollback and re-apply ──
    execute rb;
    s := pg_temp.md5s(); rb_snap := pg_temp.snap();
    t_name := t_name || text 'E1 the rollback puts the three functions back exactly (grid f3e2f953…, catalog ac646094…, save d7bee3a5…)'; t_det := t_det || s;
    t_pass := t_pass || (s = 'f3e2f9539e63c90439f9d2de3d72565e ac646094cd3e827e09b58aec17c892a7 d7bee3a51f220e0a498ed825ff191b89');
    t_name := t_name || text 'E2 ...with the same rights as before'; t_det := t_det || pg_temp.rights(); t_pass := t_pass || (pg_temp.rights() = up_rights);
    t_name := t_name || text 'E3 ...the two columns are gone'; t_det := t_det || pg_temp.cols(); t_pass := t_pass || (pg_temp.cols() = '-');
    execute 'select format(''%s | %s'', c.actual_pct, c.actual_reason) from public.counselling_assignments c where c.application_id = $1' into s using a1;
    t_name := t_name || text 'E4 ...and an override''s % and reason are kept (actual_pct / actual_reason)'; t_det := t_det || s;
    t_pass := t_pass || (s = format('%s | zz special case: sibling at Vedam', given));
    execute rb;
    t_name := t_name || text 'E5 running the rollback again changes nothing'; t_det := t_det || pg_temp.md5s();
    t_pass := t_pass || (pg_temp.snap() = rb_snap);
    execute mig;
    s := pg_temp.snap();
    t_name := t_name || text 'E6 0217 again: the functions are exactly as before the rollback (md5 + rights)'; t_det := t_det || s;
    t_pass := t_pass || (s = up_snap);
    t_name := t_name || text 'E7 ...the columns are back'; t_det := t_det || pg_temp.cols(); t_pass := t_pass || (pg_temp.cols() = 'override_pct,override_reason');
    execute 'select format(''%s | %s | %s'', c.override_pct, c.override_reason, coalesce(c.actual_reason, ''-'')) from public.counselling_assignments c where c.application_id = $1' into s using a1;
    t_name := t_name || text 'E8 ...and the override row is an override again (the data step)'; t_det := t_det || s;
    t_pass := t_pass || (s = format('%s | zz special case: sibling at Vedam | -', given));
    execute mig;
    t_name := t_name || text 'E9 running 0217 again changes nothing'; t_det := t_det || md5(pg_temp.snap()); t_pass := t_pass || (pg_temp.snap() = up_snap);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 220) as detail from pg_temp.run_vsat_0217_tests();
