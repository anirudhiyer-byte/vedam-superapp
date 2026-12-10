-- Tests for migration 0219 (STAGING ONLY): the VSAT table's whole-number Percentile is put back after Release A restates
-- vsat__grid (0193's body), in either order with 0217; staging's own body (0204's lines) is left alone, and the rollback
-- takes out only 0219's lines.
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP, AFTER 0219 is applied.
-- The last statement returns one row per test: test | pass | detail. Everything is rolled back at the end (private error
-- code). The texts of 0219, its rollback, 0217 and 0193's vsat__grid below are copied from the files when this file was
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

create or replace function pg_temp.run_vsat_0219_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; r jsonb; s text; a1 text; a2 text; up text; m193 text; m193_17 text; m_all text;
  g text := 'public.vsat__grid(jsonb, integer, boolean, boolean)';
  mig text := $zz$-- 0219 · Release A: put the VSAT table's whole-number Percentile back after the grid is restated — STAGING FIRST
--
-- 0204 (production, 7 Dec 2026) made the VSAT Exam table show and filter the sheet's whole-number percentile
-- (vsat__sheet_pctl). Release A's migrations restate vsat__grid in full (0140, 0158, 0165, 0172, 0173, 0184, 0186, 0189,
-- 0192, 0193), which drops those two lines again, and 0204 cannot run twice (it is in production's history and it only
-- accepts the two bodies it knew). 0219 makes the same two text changes on whatever body is there:
--   the filter    fexpr := format('am.%I', fcol);   →  exam_percentile filters on vsat__sheet_pctl(am.exam_percentile)
--   the cell      pj.am_j || jsonb_build_object(     →  exam_percentile shows vsat__sheet_pctl(…)
-- Each replaced text must occur exactly once, otherwise nothing is applied. A body that already rounds the percentile
-- (0204's lines, or 0219's own) is left alone — so on staging and on production before Release A this changes nothing.
-- The new lines carry a "0219" mark, so the rollback takes out only what 0219 put in (never 0204's lines).
-- No md5 is pinned here on purpose: Release A's body is known only from the rehearsal; the release post-check (Q2/Q3)
-- compares the result with the rehearsal's fingerprint.
-- Order in Release A: after 0193 (the last full restatement of vsat__grid). 0217 patches another line of the same body;
-- the two run in either order.
-- Needs: vsat__sheet_pctl(numeric) (0195 / 0203). Grants unchanged (create or replace keeps them).
-- Rollback: supabase/rollback/0219_vsat_grid_sheet_percentile_again_down.sql
-- Tests:    supabase/tests/vsat_grid_sheet_percentile_again.test.sql

do $pre$
begin
  if to_regprocedure('public.vsat__sheet_pctl(numeric)') is null then
    raise exception '0219: needs public.vsat__sheet_pctl (apply 0195 or 0203 first)';
  end if;
  if to_regprocedure('public.vsat__grid(jsonb, integer, boolean, boolean)') is null then
    raise exception '0219: needs public.vsat__grid';
  end if;
end $pre$;

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  -- the two lines as every full restatement writes them, and what 0219 puts in their place
  old_l text[] := array[
    $o$        fexpr := format('am.%I', fcol);$o$,
    $o$pj.am_j || jsonb_build_object($o$];
  new_l text[] := array[
    $n$        fexpr := case when fcol = 'exam_percentile' then 'public.vsat__sheet_pctl(am.exam_percentile)' else format('am.%I', fcol) end;  -- 0219: the sheet's whole-number percentile (as 0204)$n$,
    $n$pj.am_j || jsonb_build_object('exam_percentile', public.vsat__sheet_pctl((pj.am_j->>'exam_percentile')::numeric)) /* 0219 */ || jsonb_build_object($n$];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  -- already rounded (0204's lines or 0219's): nothing to do
  if position($k$then 'public.vsat__sheet_pctl(am.exam_percentile)'$k$ in d) > 0
     and position($k$jsonb_build_object('exam_percentile', public.vsat__sheet_pctl((pj.am_j->>'exam_percentile')::numeric))$k$ in d) > 0 then
    raise notice '0219: vsat__grid already shows the sheet percentile (md5 %), left alone', m;
    return;
  end if;
  for i in 1 .. 2 loop
    n := (length(d) - length(replace(d, old_l[i], ''))) / length(old_l[i]);
    if n <> 1 then raise exception '0219: vsat__grid (md5 %) — line % found % times (must be once)', m, i, n; end if;
    d := replace(d, old_l[i], new_l[i]);
  end loop;
  execute d;
  d := pg_get_functiondef(fn);
  if position(new_l[1] in d) = 0 or position(new_l[2] in d) = 0 then raise exception '0219: vsat__grid did not take the change'; end if;
  raise notice '0219: vsat__grid patched (md5 % → %)', m, md5(d);
end $grid$;
$zz$;
  rb text := $zz$-- Rollback of 0219 (Release A: the VSAT table's whole-number Percentile put back after the grid is restated)
--
-- Takes out only the two lines 0219 put in (they carry the "0219" mark), back to the restated body's own lines. A body
-- 0219 left alone (0204's lines on staging, or production before Release A) has no 0219 lines, so nothing changes there.
-- Each 0219 line must occur exactly once, otherwise nothing changes. Grants unchanged. Running it twice changes nothing.

do $grid$
declare
  fn regprocedure := to_regprocedure('public.vsat__grid(jsonb, integer, boolean, boolean)');
  d text; m text; i int; n int;
  old_l text[] := array[
    $o$        fexpr := format('am.%I', fcol);$o$,
    $o$pj.am_j || jsonb_build_object($o$];
  new_l text[] := array[
    $n$        fexpr := case when fcol = 'exam_percentile' then 'public.vsat__sheet_pctl(am.exam_percentile)' else format('am.%I', fcol) end;  -- 0219: the sheet's whole-number percentile (as 0204)$n$,
    $n$pj.am_j || jsonb_build_object('exam_percentile', public.vsat__sheet_pctl((pj.am_j->>'exam_percentile')::numeric)) /* 0219 */ || jsonb_build_object($n$];
begin
  if fn is null then raise notice '0219 down: no vsat__grid, nothing to undo'; return; end if;
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position(new_l[1] in d) = 0 and position(new_l[2] in d) = 0 then
    raise notice '0219 down: vsat__grid has no 0219 lines (md5 %), left alone', m;
    return;
  end if;
  for i in 1 .. 2 loop
    n := (length(d) - length(replace(d, new_l[i], ''))) / length(new_l[i]);
    if n <> 1 then raise exception '0219 down: vsat__grid (md5 %) — 0219 line % found % times (must be once)', m, i, n; end if;
    d := replace(d, new_l[i], old_l[i]);
  end loop;
  execute d;
  raise notice '0219 down: vsat__grid put back (md5 % → %)', m, md5(pg_get_functiondef(fn));
end $grid$;
$zz$;
  m17 text := $zz$-- 0217 · VSAT counselling: a separate "Override %" next to sir's ±5 adjustment — STAGING FIRST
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
  grid193 text := $zz$CREATE OR REPLACE FUNCTION public.vsat__grid(p jsonb, p_max integer, p_facets boolean, p_manager_only boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  uid uuid := auth.uid(); f_admin boolean; f_adm boolean; f_adm_all boolean; adm_campuses text[]; f_int boolean; f_cou boolean; mgr boolean;
  v_scope text[]; v_stages text[]; v_statuses text[]; v_dates uuid[]; v_campuses text[]; v_cols text[]; v_ids text[];
  v_form text[]; v_pay text[]; v_ivs text[]; v_css text[];
  f_ids text[]; has_filters boolean := false; fl jsonb; fcol text; fop text; ftyp text; fwhere text := ''; frag text; fsym text; farr text[]; fcat record; fsql text;
  fexpr text;
  v_limit int; v_offset int; k text; s text;
  s_col text; s_vals text[]; s_pat text[]; s_dig text[]; s_ids text[]; s_any boolean := false; s_cat record;
  need_eff boolean; need_sheet boolean; need_ol boolean; need_sc boolean; need_nt boolean; total int; rows jsonb; facets jsonb;
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(coalesce(p, '{}'::jsonb),
    array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'search', 'columns', 'application_ids', 'limit', 'offset']);
  foreach k in array array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'columns', 'application_ids'] loop
    if p ? k and jsonb_typeof(p->k) not in ('array', 'null') then raise exception 'BAD_VALUE: %', k using errcode = '22023'; end if;
  end loop;
  foreach k in array array['limit', 'offset'] loop
    if p ? k and jsonb_typeof(p->k) not in ('number', 'null') then raise exception 'BAD_VALUE: %', k using errcode = '22023'; end if;
  end loop;
  if p ? 'search' and jsonb_typeof(p->'search') not in ('object', 'null') then raise exception 'BAD_VALUE: search' using errcode = '22023'; end if;

  -- roles (same as vsat_pipeline_list)
  f_admin := coalesce(public.is_admin(), false);
  select bool_or(true), bool_or(t.campus is null), array_agg(t.campus) filter (where t.campus is not null)
    into f_adm, f_adm_all, adm_campuses
    from public.vsat_team t where t.user_id = uid and t.role = 'admissions' and t.active;
  f_adm := coalesce(f_adm, false); f_adm_all := coalesce(f_adm_all, false);
  f_int := exists (select 1 from public.vsat_team t where t.user_id = uid and t.role = 'interviewer' and t.active);
  f_cou := exists (select 1 from public.vsat_team t where t.user_id = uid and t.role = 'counsellor' and t.active);
  if not (f_admin or f_adm or f_int or f_cou) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  mgr := f_admin or f_adm;
  if p_manager_only and not mgr then raise exception 'FORBIDDEN' using errcode = '42501'; end if;

  -- dropdown filters
  select array_agg(x) into v_scope from jsonb_array_elements_text(coalesce(p->'scope', '[]'::jsonb)) x;
  select array_agg(x) into v_stages from jsonb_array_elements_text(coalesce(p->'stages', '[]'::jsonb)) x;
  select array_agg(x) into v_statuses from jsonb_array_elements_text(coalesce(p->'statuses', '[]'::jsonb)) x;
  select array_agg(x) into v_campuses from jsonb_array_elements_text(coalesce(p->'campuses', '[]'::jsonb)) x;
  if v_scope is not null then foreach s in array v_scope loop
    if public.vsat__stage_order(s) is null then raise exception 'BAD_STAGE' using errcode = '22023'; end if; end loop; end if;
  if v_stages is not null then foreach s in array v_stages loop
    if public.vsat__stage_order(s) is null then raise exception 'BAD_STAGE' using errcode = '22023'; end if; end loop; end if;
  if v_statuses is not null then foreach s in array v_statuses loop
    if s not in ('active', 'not_selected', 'absent', 'on_hold') then raise exception 'BAD_STATUS' using errcode = '22023'; end if; end loop; end if;
  if v_campuses is not null then foreach s in array v_campuses loop
    if s not in ('pune', 'gurugram') then raise exception 'BAD_VALUE: campuses' using errcode = '22023'; end if; end loop; end if;
  begin
    select array_agg(x::uuid) into v_dates from jsonb_array_elements_text(coalesce(p->'exam_date_ids', '[]'::jsonb)) x;
  exception when others then raise exception 'BAD_VALUE: exam_date_ids' using errcode = '22023'; end;
  if coalesce(array_length(v_scope, 1), 0) > 20 or coalesce(array_length(v_stages, 1), 0) > 20 or coalesce(array_length(v_dates, 1), 0) > 50 then
    raise exception 'BAD_VALUE: filters' using errcode = '22023';
  end if;

  -- form-stage / payment-stage dropdowns (enum columns on application_manager; values checked against the label set)
  select array_agg(x) into v_form from jsonb_array_elements_text(coalesce(p->'form_stages', '[]'::jsonb)) x;
  if v_form is not null then
    if coalesce(array_length(v_form, 1), 0) > 20 then raise exception 'BAD_VALUE: form_stages' using errcode = '22023'; end if;
    foreach s in array v_form loop
      if not (s = any(enum_range(null::public.vm_form_stage)::text[])) then raise exception 'BAD_VALUE: form_stages' using errcode = '22023'; end if;
    end loop;
  end if;
  select array_agg(x) into v_pay from jsonb_array_elements_text(coalesce(p->'payment_stages', '[]'::jsonb)) x;
  if v_pay is not null then
    if not mgr then raise exception 'FORBIDDEN_COLUMN: payment_stage_1' using errcode = '42501'; end if;
    if coalesce(array_length(v_pay, 1), 0) > 20 then raise exception 'BAD_VALUE: payment_stages' using errcode = '22023'; end if;
    foreach s in array v_pay loop
      if not (s = any(enum_range(null::public.vm_payment_stage)::text[])) then raise exception 'BAD_VALUE: payment_stages' using errcode = '22023'; end if;
    end loop;
  end if;

  -- interviewer dropdown (0140): interviewer user ids, or 'none' = no interviewer yet
  select array_agg(x) into v_ivs from jsonb_array_elements_text(coalesce(p->'interviewer_ids', '[]'::jsonb)) x;
  if v_ivs is not null then
    if array_length(v_ivs, 1) > 50 then raise exception 'BAD_VALUE: interviewer_ids' using errcode = '22023'; end if;
    foreach s in array v_ivs loop
      if s <> 'none' and s !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'BAD_VALUE: interviewer_ids' using errcode = '22023';
      end if;
    end loop;
  end if;

  -- counsellor dropdown (0158): counsellor user ids, or 'none' = no counsellor yet
  select array_agg(x) into v_css from jsonb_array_elements_text(coalesce(p->'counsellor_ids', '[]'::jsonb)) x;
  if v_css is not null then
    if array_length(v_css, 1) > 50 then raise exception 'BAD_VALUE: counsellor_ids' using errcode = '22023'; end if;
    foreach s in array v_css loop
      if s <> 'none' and s !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'BAD_VALUE: counsellor_ids' using errcode = '22023';
      end if;
    end loop;
  end if;

  -- advanced filter builder: AND-ed clauses on real columns and on the whitelisted virtual ones (0135: VPS, eligibility,
  -- exam %, sections, proctoring — their SQL comes from vsat__grid_virt_expr, never from the request) → a set of
  -- application_ids that narrows everything
  if p ? 'filters' and jsonb_typeof(p->'filters') = 'array' then
    if jsonb_array_length(p->'filters') > 20 then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
    for fl in select value from jsonb_array_elements(p->'filters') loop
      if jsonb_typeof(fl) <> 'object' then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
      perform public.vsat__check_keys(fl, array['column', 'op', 'v']);
      fcol := nullif(btrim(coalesce(fl->>'column', '')), '');
      fop  := nullif(btrim(coalesce(fl->>'op', '')), '');
      if fcol is null or fop is null then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
      select * into fcat from public.vsat__grid_catalog() c where c.key = fcol;
      if not found then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
      if fcat.virt then
        -- stage / status / VSAT / campus … keep their dropdowns: only virtual columns with a fixed expression are filterable
        fexpr := public.vsat__grid_virt_expr(fcol);
        if fexpr is null then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        fexpr := '(' || fexpr || ')';
      else
        fexpr := format('am.%I', fcol);
      end if;
      if not public.vsat__grid_may_see(fcat.sens, mgr) then raise exception 'FORBIDDEN_COLUMN: %', fcol using errcode = '42501'; end if;
      ftyp := fcat.typ;
      -- null / boolean predicates take no value
      if fop = 'isnull' then frag := format('%s is null', fexpr);
      elsif fop = 'notnull' then frag := format('%s is not null', fexpr);
      elsif ftyp = 'bool' and fop = 'true' then frag := format('%s::boolean is true', fexpr);
      elsif ftyp = 'bool' and fop = 'false' then frag := format('%s::boolean is false', fexpr);
      elsif fop = 'in' then
        if ftyp not in ('num', 'text') then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        if jsonb_typeof(fl->'v') <> 'array' then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        select array_agg(x) into farr from jsonb_array_elements_text(fl->'v') x where btrim(x) <> '';
        if farr is null or array_length(farr, 1) > 200 then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        foreach s in array farr loop if char_length(s) > 100 then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if; end loop;
        frag := case ftyp when 'num' then format('(%s)::numeric = any(%L::numeric[])', fexpr, farr::text)
                          else format('%s::text = any(%L::text[])', fexpr, farr::text) end;
      elsif fop = 'between' then
        if ftyp not in ('num', 'date', 'ts') then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        if jsonb_typeof(fl->'v') <> 'array' or jsonb_array_length(fl->'v') <> 2
           or btrim(coalesce(fl->'v'->>0, '')) = '' or btrim(coalesce(fl->'v'->>1, '')) = ''
           or char_length(fl->'v'->>0) > 100 or char_length(fl->'v'->>1) > 100 then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        frag := case ftyp when 'num' then format('(%s)::numeric between %L::numeric and %L::numeric', fexpr, fl->'v'->>0, fl->'v'->>1)
                          else format('%s::date between %L::date and %L::date', fexpr, fl->'v'->>0, fl->'v'->>1) end;
      else
        -- single-value operators
        s := fl->>'v';
        if s is null or char_length(s) = 0 or char_length(s) > 100 then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
        fsym := case fop when 'eq' then '=' when 'ne' then '<>' when 'lt' then '<' when 'lte' then '<=' when 'gt' then '>' when 'gte' then '>='
                         when 'before' then '<' when 'after' then '>' else null end;
        if ftyp = 'num' and fop in ('eq', 'ne', 'lt', 'lte', 'gt', 'gte') then
          frag := format('(%s)::numeric %s %L::numeric', fexpr, fsym, s);
        elsif ftyp in ('date', 'ts') and fop in ('eq', 'before', 'after') then
          frag := format('%s::date %s %L::date', fexpr, case fop when 'eq' then '=' else fsym end, s);
        elsif ftyp = 'text' and fop = 'eq' then frag := format('%s::text = %L', fexpr, s);
        elsif ftyp = 'text' and fop = 'ne' then frag := format('%s::text is distinct from %L', fexpr, s);
        elsif ftyp = 'text' and fop = 'contains' then
          frag := format('lower(%s::text) like %L', fexpr, '%' || replace(replace(replace(lower(s), '\', '\\'), '%', '\%'), '_', '\_') || '%');
        else raise exception 'BAD_VALUE: filters' using errcode = '22023'; end if;
      end if;
      fwhere := fwhere || case when fwhere = '' then '' else ' and ' end || '(' || frag || ')';
    end loop;
    has_filters := true;
    fsql := 'select coalesce(array_agg(am.application_id), ''{}'') from public.application_manager am where ' || coalesce(nullif(fwhere, ''), 'true');
    begin
      execute fsql into f_ids;
    exception when others then raise exception 'BAD_VALUE: filters' using errcode = '22023'; end;
    f_ids := coalesce(f_ids, '{}'::text[]);
  end if;

  -- explicit rows (the selection) — ids only, capped
  select array_agg(x) into v_ids from jsonb_array_elements_text(coalesce(p->'application_ids', '[]'::jsonb)) x where char_length(x) between 1 and 64;
  if coalesce(array_length(v_ids, 1), 0) > 5000 then raise exception 'BAD_VALUE: application_ids' using errcode = '22023'; end if;

  -- requested columns: each must exist in the catalogue and be allowed for this role
  select array_agg(distinct x) into v_cols from jsonb_array_elements_text(coalesce(p->'columns', '[]'::jsonb)) x;
  if coalesce(array_length(v_cols, 1), 0) > 150 then raise exception 'BAD_VALUE: columns' using errcode = '22023'; end if;
  if v_cols is not null then foreach s in array v_cols loop
    select * into s_cat from public.vsat__grid_catalog() c where c.key = s;
    if not found then raise exception 'BAD_VALUE: columns' using errcode = '22023'; end if;
    if not public.vsat__grid_may_see(s_cat.sens, mgr) then raise exception 'FORBIDDEN_COLUMN: %', s using errcode = '42501'; end if;
  end loop; end if;
  need_eff := coalesce(v_cols && array['vps_effective', 'vps_override', 'vps_calculated', 'eligible_effective', 'eligible_override',
                                        'class12_result', 'class10_eligible', 'class12_eligible'], false);
  -- vsat_exam_evaluation: the sheet columns are looked up only when one of them is asked for
  need_sheet := coalesce(v_cols && array['first_name', 'last_name', 'user_id', 'exam_test_name', 'exam_started_at', 'exam_ended_at',
                                          'exam_time_taken', 'exam_total_questions', 'exam_attempted', 'exam_correct', 'exam_incorrect',
                                          'exam_unattempted'], false);
  -- vsat_offer_phase6: the offer-letter columns are looked up only when one of them is asked for
  need_ol := coalesce(v_cols && array['ol_date_increase', 'seat_block_status', 'seat_block_date', 'ol_reminder_1', 'ol_reminder_2',
                                       'ol_cancelled'], false);
  -- vsat_scholarship_columns: the scholarship engine runs only when one of its three columns is asked for
  need_sc := coalesce(v_cols && array['cs_weightage_pct', 'cs_jee_pct', 'cs_max_pct'], false);
  -- vsat_counselling_notes: Confirmation, Additional comments, Proposed fee — read only when asked for
  need_nt := coalesce(v_cols && array['cs_confirmation', 'cs_additional_comments', 'cs_proposed_fee'], false);

  -- multi-value search on one column ('_any' = name / app no, + email / mobile for managers)
  if p->'search' is not null and jsonb_typeof(p->'search') = 'object' then
    perform public.vsat__check_keys(p->'search', array['column', 'values']);
    s_col := nullif(btrim(coalesce(p->'search'->>'column', '')), '');
    if s_col is null then raise exception 'BAD_VALUE: column' using errcode = '22023'; end if;
    if jsonb_typeof(p->'search'->'values') <> 'array' then raise exception 'BAD_VALUE: values' using errcode = '22023'; end if;
    select array_agg(distinct btrim(x)) into s_vals from jsonb_array_elements_text(p->'search'->'values') x where btrim(x) <> '';
    if s_vals is null or array_length(s_vals, 1) > 200 then raise exception 'BAD_VALUE: values' using errcode = '22023'; end if;
    foreach s in array s_vals loop
      if char_length(s) < 2 or char_length(s) > 100 then raise exception 'BAD_VALUE: values' using errcode = '22023'; end if;
    end loop;
    select array_agg('%' || replace(replace(replace(lower(x), '\', '\\'), '%', '\%'), '_', '\_') || '%') into s_pat from unnest(s_vals) x;
    -- digits only, with a leading +91 / 0 dropped so "+91 98765 00002" finds "9876500002"; short digit runs are not phone searches
    select array_agg('%' || d || '%') into s_dig
      from (select case when length(d0) = 12 and d0 like '91%' then substr(d0, 3) when length(d0) = 11 and d0 like '0%' then substr(d0, 2) else d0 end d
              from (select regexp_replace(x, '\D', '', 'g') d0 from unnest(s_vals) x) y) z
     where length(d) >= 4;
    if s_col = '_any' then
      s_any := true;
    else
      select * into s_cat from public.vsat__grid_catalog() c where c.key = s_col and not c.virt and c.typ in ('text', 'num', 'date', 'ts');
      if not found then raise exception 'BAD_VALUE: column' using errcode = '22023'; end if;
      if not public.vsat__grid_may_see(s_cat.sens, mgr) then raise exception 'FORBIDDEN_COLUMN: %', s_col using errcode = '42501'; end if;
      -- the only dynamic SQL: the column name comes from the catalogue above and is quoted with %I; values are bound
      if s_col ~ '(mobile|phone|contact)' then
        execute format('select coalesce(array_agg(am.application_id), ''{}'') from public.application_manager am where regexp_replace(coalesce(am.%I::text, ''''), ''\D'', '''', ''g'') like any($1)', s_col)
          using coalesce(s_dig, '{}'::text[]) into s_ids;
      else
        execute format('select coalesce(array_agg(am.application_id), ''{}'') from public.application_manager am where lower(am.%I::text) like any($1)', s_col)
          using s_pat into s_ids;
      end if;
    end if;
  end if;

  v_limit  := least(greatest(coalesce((p->>'limit')::numeric, 50), 1), p_max)::int;
  v_offset := greatest(coalesce((p->>'offset')::numeric, 0), 0)::int;

  with vis as materialized (
    select vp.application_id, vp.attempt_no, vp.stage, vp.status, vp.stage_changed_at, am.exam_date_id,
           public.vsat__campus_key(am.campus_applied) campus, am.form_stage_1::text form_stage, am.payment_stage_1::text pay_stage,
           coalesce((select a.interviewer_id::text from public.interview_assignments a
                      where a.application_id = vp.application_id and a.attempt_no = vp.attempt_no
                      order by a.created_at desc limit 1), 'none') iv_id,
           coalesce((select c.counsellor_id::text from public.counselling_assignments c
                      where c.application_id = vp.application_id and c.attempt_no = vp.attempt_no
                      order by c.created_at desc limit 1), 'none') cs_id
      from public.vsat_pipeline vp join public.application_manager am on am.application_id = vp.application_id
     where (f_admin
            or (f_adm and (f_adm_all or public.vsat__campus_key(am.campus_applied) is null
                           or public.vsat__campus_key(am.campus_applied) = any(adm_campuses)))
            or (f_int and exists (select 1 from public.interview_assignments a where a.application_id = vp.application_id
                                     and a.attempt_no = vp.attempt_no and a.interviewer_id = uid))
            or (f_cou and exists (select 1 from public.counselling_assignments a where a.application_id = vp.application_id
                                     and a.attempt_no = vp.attempt_no and a.counsellor_id = uid)))
       and (v_scope is null or vp.stage = any(v_scope))
       and (v_ids is null or vp.application_id = any(v_ids))
       and (not has_filters or vp.application_id = any(f_ids))
       and (s_ids is null or vp.application_id = any(s_ids))
       and (not s_any or lower(coalesce(am.registered_name, '')) like any(s_pat) or am.application_no = any(s_vals) or am.application_id = any(s_vals)
            or (mgr and (lower(coalesce(am.registered_email, '')) like any(s_pat)
                         -- "all fields" only treats a value as a phone search when it carries at least 6 digits ("%…%" is 2 extra)
                         or regexp_replace(coalesce(am.registered_mobile, ''), '\D', '', 'g') like any(coalesce((select array_agg(d) from unnest(s_dig) d where length(d) >= 8), '{}'::text[])))))
  ), base as materialized (
    select * from vis
     where (v_stages is null or vis.stage = any(v_stages))
       and (v_statuses is null or vis.status = any(v_statuses))
       and (v_dates is null or vis.exam_date_id = any(v_dates))
       and (v_campuses is null or vis.campus = any(v_campuses))
       and (v_form is null or vis.form_stage = any(v_form))
       and (v_pay is null or vis.pay_stage = any(v_pay))
       and (v_ivs is null or vis.iv_id = any(v_ivs)) and (v_css is null or vis.cs_id = any(v_css))
  ), page as (
    select * from base order by base.stage_changed_at desc, base.application_id limit v_limit offset v_offset
  ), pagej as materialized (
    -- one row per page row, computed ONCE (materialized): the effective VPS / eligibility call, the latest
    -- interview and counselling rows and the student's own columns as json
    select pg.application_id, pg.stage, pg.status, pg.attempt_no, pg.stage_changed_at, pg.campus, d.label vsat,
           case when need_eff then public.vsat__effective(pg.application_id) end eff,
           exists (select 1 from public.vsat_registrations vr where vr.user_id = am.lead_id and vr.registered) early_reg,
           to_jsonb(am) am_j,
           public.vsat__exam_pct(am.exam_obtained_marks, am.exam_max_marks) ex_pct, am.exam_sections ex_sec, pr.verdict proct,
           ia.who ia_who, ia.slot_datetime ia_slot, ia.attendance ia_att, ia.weighted_avg ia_score, coalesce(ia.calc_verdict, ia.result) ia_calc,
           ia.interviewer_verdict ia_verdict, ia.cheating_seen ia_cheat,
           case when ia.cancelled_at is not null then 'cancelled' when ia.meet_mode = 'manual' then 'own_link'
                when ia.meet_sync = 'ok' then 'ready' when ia.meet_sync in ('pending', 'syncing') then 'creating'
                when ia.meet_sync = 'failed' then 'failed' end ia_meet,
           ca.who ca_who, ca.slot_datetime ca_slot, ca.attendance ca_att, ca.scholarship_category ca_cat, ca.scholarship_pct ca_pct, ca.calculated_pct ca_calc,
           case when ca.cancelled_at is not null then 'cancelled' when ca.meet_mode = 'manual' then 'own_link'
                when ca.meet_mode = 'zoom' then 'zoom'  -- vsat_counselling_phase4: the counsellor's Zoom link
                when ca.meet_mode = 'offline' then 'offline'  -- vsat_counselling_offline: recorded, no invite
                when ca.meet_sync = 'ok' then 'ready' when ca.meet_sync in ('pending', 'syncing') then 'creating'
                when ca.meet_sync = 'failed' then 'failed' end ca_meet,
           -- vsat_grid_meet_link: the meeting link, for the Join button next to the Meet column. Only for managers and the row's own
           -- interviewer / counsellor (a counsellor never gets the interview link, an interviewer never the counselling
           -- one), never for a cancelled meeting, https links only
           case when ia.cancelled_at is null and (mgr or ia.interviewer_id = uid) and ia.meet_link ~* '^https://' then ia.meet_link end ia_link,
           case when ca.cancelled_at is null and (mgr or ca.counsellor_id = uid) and ca.zoom_link ~* '^https://' then ca.zoom_link end ca_link,
           -- vsat_grid_meet_link: how many times the booking was moved (kept by the booking functions since 0081)
           ia.reschedule_count ia_resch, ca.reschedule_count ca_resch, ia.ivf ia_form,
           -- vsat_counselling_phase4: the counsellor's columns and the campus fee
           ca.csf ca_form, (select s.programme_fee from public.vsat_campus_settings s where s.campus = pg.campus) fee,
           -- vsat_exam_evaluation: first / last name, user id and the Wheebox test-result fields (one lookup per page row)
           case when need_sheet then public.vsat__exam_sheet_cols(pg.application_id, am.registered_name, am.lead_id) end sheet,
           -- vsat_offer_phase6: OL Date Increase, Seat Block Status / Date, OL Reminder 1 / 2, OL Cancelled
           case when need_ol then public.vsat__offer_cols(pg.application_id) end ol,
           -- vsat_scholarship_columns: Scholarship as per weightage / JEE Mains, Max scholarship
           case when need_sc then public.vsat__scholarship_cols(pg.application_id) end schol,
           -- vsat_counselling_notes: Confirmation, Additional comments, Proposed fee
           case when need_nt then public.vsat__counselling_notes_cols(pg.application_id) end notes
      from page pg
      join public.application_manager am on am.application_id = pg.application_id
      left join public.vsat_exam_dates d on d.id = am.exam_date_id
      left join public.vsat_proctoring pr on pr.application_id = pg.application_id and pr.attempt_no = pg.attempt_no
      left join lateral (select ia.slot_datetime, ia.attendance, ia.weighted_avg, ia.calc_verdict, ia.result, ia.interviewer_verdict, ia.cheating_seen,
                                ia.cancelled_at, ia.meet_mode, ia.meet_sync, ia.interviewer_id, ia.meet_link, ia.reschedule_count, coalesce(ip.full_name, ip.email) who,
                                -- vsat_interview_evaluation: every answer of the interview form, the verdict and the final score
                                jsonb_build_object(
                                  'interview_submitted_at', ia.submitted_at,
                                  'iv_communication', ia.rubric_behavioural, 'iv_communication_remarks', ia.remarks->>'communication',
                                  'iv_logic', ia.rubric_math, 'iv_logic_remarks', ia.remarks->>'logic',
                                  'iv_passion', ia.rubric_passion, 'iv_coding_talent', ia.coding_talent, 'iv_passion_remarks', ia.remarks->>'passion',
                                  'iv_achievements', ia.rubric_achievements, 'iv_cert_asked', ia.cert_asked, 'iv_achievements_remarks', ia.remarks->>'achievements',
                                  'iv_why_program', ia.rubric_why_program, 'iv_why_program_remarks', ia.remarks->>'why_program',
                                  'iv_drop_year', ia.drop_year, 'iv_previous_jee', ia.previous_jee, 'iv_jee_pct', ia.jee_pct,
                                  'iv_jee_maths_pct', ia.jee_maths_pct, 'iv_expected_jee_pct', ia.expected_jee_pct, 'iv_other_exams', ia.other_exams,
                                  'iv_class12_pct', ia.class12_pct, 'iv_class11_pct', ia.class11_pct, 'iv_class10_pct', ia.class10_pct,
                                  'iv_financial', ia.financial_capability, 'iv_financial_reason', ia.financial_reason,
                                  'interview_verdict', ia.verdict, 'iv_why_accept', ia.why_accept,
                                  'interview_final_score', round(ia.weighted_avg * 4, 4),
                                  -- vsat_counselling_phase4: the counselling sheet's "× 20" columns
                                  'pi_score_x20', round(ia.weighted_avg * 20, 2), 'iv_cs_x20', ia.rubric_passion * 20,
                                  'iv_lr_x20', ia.rubric_math * 20) ivf
                           from public.interview_assignments ia left join public.profiles ip on ip.id = ia.interviewer_id
                          where ia.application_id = pg.application_id and ia.attempt_no = pg.attempt_no order by ia.created_at desc limit 1) ia on true
      left join lateral (select ca.slot_datetime, ca.attendance, ca.scholarship_category, ca.scholarship_pct, ca.calculated_pct,
                                ca.cancelled_at, ca.meet_mode, ca.meet_sync, ca.counsellor_id, ca.zoom_link, ca.reschedule_count, coalesce(cp.full_name, cp.email) who,
                                jsonb_build_object('cs_score', ca.calc_score, 'cs_feedback', ca.counsellor_feedback,
                                  'cs_parent_present', ca.parent_present, 'cs_connected_students', ca.connected_students,
                                  'cs_heard_from', ca.heard_from, 'cs_remarks', ca.counsellor_remarks, 'cs_adjust_pct', ca.adjust_pct,
                                  'cs_submitted_at', ca.submitted_at, 'cs_offline_form_filled', ca.offline_form_filled) csf
                           from public.counselling_assignments ca left join public.profiles cp on cp.id = ca.counsellor_id
                          where ca.application_id = pg.application_id and ca.attempt_no = pg.attempt_no order by ca.created_at desc limit 1) ca on true
  ), pagev as materialized (
    -- every column a row can offer, under its catalogue key; the requested ones are picked from this below
    select pj.application_id, pj.stage, pj.status, pj.attempt_no, pj.stage_changed_at,
           pj.am_j || jsonb_build_object(
             'stage', pj.stage, 'status', pj.status, 'stage_changed_at', pj.stage_changed_at, 'attempt_no', pj.attempt_no,
             'campus', pj.campus, 'early_registration', pj.early_reg, 'vsat', pj.vsat,
             'vps_effective', pj.eff -> 'vps' -> 'value', 'vps_override', pj.eff -> 'vps' -> 'override',
             'eligible_effective', pj.eff -> 'eligible' -> 'value', 'eligible_override', pj.eff -> 'eligible' -> 'override',
             'vps_calculated', pj.eff -> 'vps' -> 'calculated',
             'class12_result', pj.eff -> 'eligible' -> 'detail' -> 'class12',
             'class10_eligible', pj.eff -> 'eligible' -> 'detail' -> 'class10_ok', 'class12_eligible', pj.eff -> 'eligible' -> 'detail' -> 'class12_ok',
             'exam_percentage', pj.ex_pct, 'proctoring', pj.proct,
             'exam_section_maths', public.vsat__section_marks(pj.ex_sec, 'maths'), 'exam_section_lr', public.vsat__section_marks(pj.ex_sec, 'lr'),
             'exam_section_cs', public.vsat__section_marks(pj.ex_sec, 'cs'),
             'interviewer', pj.ia_who, 'interview_slot', pj.ia_slot, 'interview_attendance', pj.ia_att, 'interview_score', pj.ia_score,
             'interview_calc_verdict', pj.ia_calc, 'interviewer_verdict', pj.ia_verdict, 'cheating_seen', pj.ia_cheat, 'interview_meet', pj.ia_meet,
             'counsellor', pj.ca_who, 'counselling_slot', pj.ca_slot, 'counselling_attendance', pj.ca_att,
             'counselling_category', pj.ca_cat, 'counselling_pct', pj.ca_pct, 'counselling_calculated_pct', pj.ca_calc,
             'counselling_meet', pj.ca_meet,
             'interview_meet_link', pj.ia_link, 'counselling_meet_link', pj.ca_link,
             'interview_reschedules', pj.ia_resch, 'counselling_reschedules', pj.ca_resch)
           || coalesce(pj.sheet, '{}'::jsonb) || coalesce(pj.ia_form, '{}'::jsonb) || coalesce(pj.ca_form, '{}'::jsonb)
           || coalesce(pj.ol, '{}'::jsonb) || coalesce(pj.schol, '{}'::jsonb) || coalesce(pj.notes, '{}'::jsonb)
           -- vsat_counselling_phase4: fee, scholarship amount (fee × awarded %), 1st-year scholarship (÷ 4), actual fee
           || jsonb_build_object('campus_fee', pj.fee,
                'cs_scholarship_amount', round(pj.fee * pj.ca_pct / 100),
                'cs_first_year_scholarship', round(pj.fee * pj.ca_pct / 100 / 4),
                'cs_actual_fee', pj.fee - round(pj.fee * pj.ca_pct / 100)) v
      from pagej pj
  )
  select (select count(*) from base),
         case when p_facets then jsonb_build_object(
           'stage',  (select coalesce(jsonb_object_agg(x.stage, x.n), '{}'::jsonb) from (
                        select vis.stage, count(*) n from vis
                         where (v_statuses is null or vis.status = any(v_statuses)) and (v_dates is null or vis.exam_date_id = any(v_dates))
                           and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_pay is null or vis.pay_stage = any(v_pay)) and (v_ivs is null or vis.iv_id = any(v_ivs)) and (v_css is null or vis.cs_id = any(v_css)) group by vis.stage) x),
           'status', (select coalesce(jsonb_object_agg(x.status, x.n), '{}'::jsonb) from (
                        select vis.status, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_dates is null or vis.exam_date_id = any(v_dates))
                           and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_pay is null or vis.pay_stage = any(v_pay)) and (v_ivs is null or vis.iv_id = any(v_ivs)) and (v_css is null or vis.cs_id = any(v_css)) group by vis.status) x),
           'vsat',   (select coalesce(jsonb_object_agg(coalesce(x.exam_date_id::text, 'none'), x.n), '{}'::jsonb) from (
                        select vis.exam_date_id, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_statuses is null or vis.status = any(v_statuses))
                           and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_pay is null or vis.pay_stage = any(v_pay)) and (v_ivs is null or vis.iv_id = any(v_ivs)) and (v_css is null or vis.cs_id = any(v_css)) group by vis.exam_date_id) x),
           'campus', (select coalesce(jsonb_object_agg(coalesce(x.campus, 'none'), x.n), '{}'::jsonb) from (
                        select vis.campus, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_statuses is null or vis.status = any(v_statuses))
                           and (v_dates is null or vis.exam_date_id = any(v_dates))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_pay is null or vis.pay_stage = any(v_pay)) and (v_ivs is null or vis.iv_id = any(v_ivs)) and (v_css is null or vis.cs_id = any(v_css)) group by vis.campus) x),
           'form_stage', (select coalesce(jsonb_object_agg(coalesce(x.form_stage, 'none'), x.n), '{}'::jsonb) from (
                        select vis.form_stage, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_statuses is null or vis.status = any(v_statuses))
                           and (v_dates is null or vis.exam_date_id = any(v_dates)) and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_pay is null or vis.pay_stage = any(v_pay)) and (v_ivs is null or vis.iv_id = any(v_ivs)) and (v_css is null or vis.cs_id = any(v_css)) group by vis.form_stage) x),
           'payment_stage', case when mgr then (select coalesce(jsonb_object_agg(coalesce(x.pay_stage, 'none'), x.n), '{}'::jsonb) from (
                        select vis.pay_stage, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_statuses is null or vis.status = any(v_statuses))
                           and (v_dates is null or vis.exam_date_id = any(v_dates)) and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_ivs is null or vis.iv_id = any(v_ivs)) and (v_css is null or vis.cs_id = any(v_css)) group by vis.pay_stage) x) else '{}'::jsonb end,
           'interviewer', (select coalesce(jsonb_object_agg(x.iv_id, x.n), '{}'::jsonb) from (
                        select vis.iv_id, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_statuses is null or vis.status = any(v_statuses))
                           and (v_dates is null or vis.exam_date_id = any(v_dates)) and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_pay is null or vis.pay_stage = any(v_pay))
                           and (v_css is null or vis.cs_id = any(v_css)) group by vis.iv_id) x),
           'interviewer_name', (select coalesce(jsonb_object_agg(v.iv_id, coalesce(ip.full_name, ip.email)), '{}'::jsonb)
                                  from (select distinct vis.iv_id from vis where vis.iv_id <> 'none') v
                                  join public.profiles ip on ip.id = v.iv_id::uuid),
           'counsellor', (select coalesce(jsonb_object_agg(x.cs_id, x.n), '{}'::jsonb) from (
                        select vis.cs_id, count(*) n from vis
                         where (v_stages is null or vis.stage = any(v_stages)) and (v_statuses is null or vis.status = any(v_statuses))
                           and (v_dates is null or vis.exam_date_id = any(v_dates)) and (v_campuses is null or vis.campus = any(v_campuses))
                           and (v_form is null or vis.form_stage = any(v_form)) and (v_pay is null or vis.pay_stage = any(v_pay))
                           and (v_ivs is null or vis.iv_id = any(v_ivs)) group by vis.cs_id) x),
           'counsellor_name', (select coalesce(jsonb_object_agg(v.cs_id, coalesce(cp.full_name, cp.email)), '{}'::jsonb)
                                  from (select distinct vis.cs_id from vis where vis.cs_id <> 'none') v
                                  join public.profiles cp on cp.id = v.cs_id::uuid)) end,
         (select coalesce(jsonb_agg(
                   jsonb_build_object('application_id', pv.application_id, 'stage', pv.stage, 'status', pv.status, 'attempt_no', pv.attempt_no)
                   || coalesce((select jsonb_object_agg(c, pv.v -> c) from unnest(v_cols) c), '{}'::jsonb)
                   -- vsat_grid_meet_link: a link only travels with its Meet column (it is not in the catalogue: it can't be asked for,
                   -- filtered or exported on its own); no link → no key
                   || jsonb_strip_nulls(jsonb_build_object(
                        'interview_meet_link', case when 'interview_meet' = any(v_cols) then pv.v -> 'interview_meet_link' end,
                        'counselling_meet_link', case when 'counselling_meet' = any(v_cols) then pv.v -> 'counselling_meet_link' end))
                   order by pv.stage_changed_at desc, pv.application_id), '[]'::jsonb)
            from pagev pv)
    into total, facets, rows;

  return jsonb_build_object('total', total, 'facets', facets, 'rows', rows, 'limit', v_limit, 'offset', v_offset, 'can_manage', mgr);
end $function$;$zz$;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    up := pg_temp.fmd5(g);
    adm := pg_temp.mk_user('zz-19-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    a1 := pg_temp.mk_app('ZZT-19-A1', 64.75, null, null, null);
    a2 := pg_temp.mk_app('ZZT-19-A2', 64.4, null, null, null);

    -- A. staging's own body (0204's lines since 1 Dec)
    execute mig;
    t_name := t_name || text 'A1 on staging''s body (0204''s lines) 0219 changes nothing'; t_det := t_det || (pg_temp.fmd5(g));
    t_pass := t_pass || (pg_temp.fmd5(g) = up);
    execute rb;
    t_name := t_name || text 'A2 ...and its rollback does not take 0204''s lines out'; t_det := t_det || (pg_temp.fmd5(g));
    t_pass := t_pass || (pg_temp.fmd5(g) = up);

    -- B. Release A: 0193 restates vsat__grid (Percentile lines gone), then 0217, then 0219
    execute grid193;
    m193 := pg_temp.fmd5(g); s := pg_temp.fdef(g);
    t_name := t_name || text 'B0 setup: 0193''s body has no Percentile rounding'; t_det := t_det || (m193);
    t_pass := t_pass || (position('vsat__sheet_pctl' in s) = 0);
    execute m17;
    m193_17 := pg_temp.fmd5(g);
    t_name := t_name || text 'B1 setup: 0217 adds the Override columns to that body'; t_det := t_det || (m193_17);
    t_pass := t_pass || (position('cs_override_pct' in pg_temp.fdef(g)) > 0);
    execute mig;
    s := pg_temp.fdef(g); m_all := md5(s);
    t_name := t_name || text 'B2 0219 puts both Percentile lines back (marked 0219)'; t_det := t_det || (m_all);
    t_pass := t_pass || (position('-- 0219: the sheet''s whole-number percentile' in s) > 0 and position('/* 0219 */' in s) > 0
                         and position('cs_override_pct' in s) > 0);
    r := pg_temp.call_as(adm, format('select to_jsonb(public.vsat_grid_list(%L::jsonb))', jsonb_build_object('application_ids', jsonb_build_array(a1, a2),
           'columns', '["exam_percentile","cs_override_pct"]'::jsonb, 'limit', 10)::text));
    select string_agg(x->>'application_id' || '=' || coalesce(x->>'exam_percentile', '-'), ' ' order by x->>'application_id') into s
      from jsonb_array_elements(coalesce(r->'rows', '[]'::jsonb)) x;
    t_name := t_name || text 'B3 the table shows the sheet''s whole number (64.75 → 65, 64.4 → 64)'; t_det := t_det || (coalesce(s, left(r::text, 160)));
    t_pass := t_pass || coalesce(s = 'ZZT-19-A1=65 ZZT-19-A2=64', false);
    r := pg_temp.call_as(adm, format('select to_jsonb(public.vsat_grid_list(%L::jsonb))', jsonb_build_object('application_ids', jsonb_build_array(a1, a2),
           'columns', '[]'::jsonb, 'filters', '[{"column":"exam_percentile","op":"gte","v":"65"}]'::jsonb, 'limit', 10)::text));
    select string_agg(x->>'application_id', ',' order by x->>'application_id') into s from jsonb_array_elements(coalesce(r->'rows', '[]'::jsonb)) x;
    t_name := t_name || text 'B4 ...and the filter uses it (Percentile ≥ 65 finds 64.75, not 64.4)'; t_det := t_det || (coalesce(s, left(r::text, 160)));
    t_pass := t_pass || coalesce(s = 'ZZT-19-A1', false);
    execute mig;
    t_name := t_name || text 'B5 running 0219 again changes nothing'; t_det := t_det || (pg_temp.fmd5(g));
    t_pass := t_pass || (pg_temp.fmd5(g) = m_all);
    execute rb;
    t_name := t_name || text 'B6 the rollback takes out only 0219''s lines (back to the 0193 + 0217 body)'; t_det := t_det || (pg_temp.fmd5(g));
    t_pass := t_pass || (pg_temp.fmd5(g) = m193_17);
    execute rb;
    t_name := t_name || text 'B7 running the rollback again changes nothing'; t_det := t_det || (pg_temp.fmd5(g));
    t_pass := t_pass || (pg_temp.fmd5(g) = m193_17);

    -- C. the other order: 0193, then 0219, then 0217 → the same body
    execute grid193;
    execute mig;
    execute m17;
    t_name := t_name || text 'C1 0219 before 0217 ends in exactly the same body'; t_det := t_det || (pg_temp.fmd5(g));
    t_pass := t_pass || (pg_temp.fmd5(g) = m_all);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 220) as detail from pg_temp.run_vsat_0219_tests();
