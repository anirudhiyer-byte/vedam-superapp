-- 0217 · VSAT counselling: a separate "Override %" next to sir's ±5 adjustment — STAGING FIRST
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
