-- Rollback of 0217 (VSAT counselling: Override %) — STAGING FIRST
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
