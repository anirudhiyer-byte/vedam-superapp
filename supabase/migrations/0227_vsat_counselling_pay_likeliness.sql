-- 0227 · VSAT counselling: "Likeliness to pay" (High / Medium / Low), required, on production before Release A.
--
-- Owner's ask (11 Dec 2026): the counsellor form gets "Likeliness to pay" with High / Medium / Low, required, on production
-- now (not waiting for Release A). Staging already has it (PR #430: the Phase 4 "Counsellor feedback" field renamed).
-- Stored values are the Phase 4 ones, so Release A (0184) takes this data over as it is:
--   likely = High, may_or_may_not = Medium, unlikely = Low.
--
-- Part 1 (both databases): counselling_assignments.counsellor_feedback + its check, the same statements as 0184.
--   Staging already has both, so this changes nothing there; Release A's 0184 repeats them safely (if not exists / drop if exists).
-- Part 2 (only where vsat_submit_counselling is the 0215 body = production, md5 2defe888…):
--   vsat_submit_counselling    + request key `feedback` (likely / may_or_may_not / unlikely), REQUIRED (FEEDBACK_REQUIRED),
--                              saved in counsellor_feedback. Everything else is the 0215 body unchanged.
--   Staging has the Phase 4 body (it already takes `feedback`, optional in the database, required by the form), so part 2
--   changes nothing there. Release A's 0184 / 0186 / 0217 replace this body on production later; after that "required" is
--   checked by the form only (same as staging today).
--
-- Security: SECURITY DEFINER, search_path '', revoke from public/anon, grant to authenticated (as before); same counsellor /
-- manager checks inside. Release A precheck: production's vsat_submit_counselling md5 becomes c2bec6b5… after this.
-- Rollback: supabase/rollback/0227_vsat_counselling_pay_likeliness_down.sql
-- Tests:    supabase/tests/vsat_counselling_pay_likeliness.test.sql

-- ═════════════ part 1: the column (both databases) ═════════════
alter table public.counselling_assignments add column if not exists counsellor_feedback text;
alter table public.counselling_assignments drop constraint if exists counselling_assignments_feedback_check;
alter table public.counselling_assignments add constraint counselling_assignments_feedback_check
  check (counsellor_feedback is null or counsellor_feedback in ('likely', 'may_or_may_not', 'unlikely'));

-- ═════════════ part 2: the counsellor's save (production's 0215 body only) ═════════════
-- BEGIN 0227 PART 2
do $mig$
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
end $mig$;
-- END 0227 PART 2
