-- 0274 · VSAT Applications: a "Slot" dropdown (owner's request, 22 Dec 2026) — STAGING FIRST
--
-- Why: the owner wants "Slot selected" (the Season Dashboard funnel's "VSAT Slot selected" step) as a dropdown inside
-- VSAT Applications, with counts, like Source (0266).
--
-- What: vsat__grid gets request key "slots" ('selected' | 'none'; anything else → BAD_VALUE: slots) and a "slot" count in
-- the facets ({selected: n, none: n}). Every caller goes through vsat__grid (list, Export CSV, Send Communication).
--   Slot selected = the application picked a VSAT date, gave the exam, blocked a seat, or its pipeline is / ever was in
--   booked or any stage after it (the same rule as the funnel, 0229 / 0230, for one application).
--   The rows step (vis0) carries k_slot; "vis" applies Source and Slot, so the table, the totals and every other count
--   follow both; Source's own count follows Slot, and Slot's own count follows every filter except Slot.
--
-- Like 0266, this patches the text of whatever vsat__grid body is live, only if each text is found exactly once;
-- otherwise nothing is applied. Every new piece carries a "0274" mark. Grants unchanged.
-- Cost: one indexed look-up per visible row (vsat_stage_history by application_id) when the history is needed.
-- Rollback: supabase/rollback/0274_vsat_grid_slot_down.sql (the exact reverse text swap). Order: 0274's rollback must run
--           before 0266's (0274 sits on 0266's lines), so supabase/tests/vsat_grid_source.test.sql (which rolls 0266 back
--           and forth) only runs on a database without 0274.
-- Tests:    supabase/tests/vsat_grid_slot.test.sql

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  a text[] := array[
    $o$'limit', 'offset', 'sources' /* 0266 */]);$o$,
    $o$'application_ids', 'sources' /* 0266 */] loop$o$,
    $o$v_srcs text[]; /* 0266 */$o$,
    $o$then raise exception 'BAD_VALUE: sources' using errcode = '22023'; end if; /* 0266 */
$o$,
    $o$(select lm.lead_source from public.lead_manager lm where lm.lead_id = am.lead_id) k_source, /* 0266 */$o$,
    $o$select * from vis0 where v_srcs is null or vis0.k_source = any(v_srcs)$o$,
    $o$(v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css)) group by vis0.k_source) x),$o$];
  b text[] := array[
    $n$'limit', 'offset', 'sources' /* 0266 */, 'slots' /* 0274 */]);$n$,
    $n$'application_ids', 'sources' /* 0266 */, 'slots' /* 0274 */] loop$n$,
    $n$v_srcs text[]; /* 0266 */ v_slots text[]; /* 0274 */$n$,
    $n$then raise exception 'BAD_VALUE: sources' using errcode = '22023'; end if; /* 0266 */
  -- 0274: Slot, 'selected' | 'none' (the Season funnel's "VSAT Slot selected" rule)
  select array_agg(distinct x) into v_slots from jsonb_array_elements_text(coalesce(p->'slots', '[]'::jsonb)) x where btrim(x) <> ''; /* 0274 */
  if exists (select 1 from unnest(v_slots) as q0274(v) where q0274.v not in ('selected', 'none')) then raise exception 'BAD_VALUE: slots' using errcode = '22023'; end if; /* 0274 */
$n$,
    $n$(select lm.lead_source from public.lead_manager lm where lm.lead_id = am.lead_id) k_source, /* 0266 */
           (am.exam_date_id is not null or coalesce(am.exam_given, false) or am.enrollment_stage = 'approved'
            or vp.stage = any(array['booked', 'eligible', 'vsat_not_appeared', 'exam_taken', 'vsat_not_cleared', 'vsat_cleared', 'interview_scheduled', 'pi_not_appeared', 'interviewed', 'pi_not_cleared', 'pi_cleared', 'counselling_scheduled', 'counselling_not_appeared', 'counselled', 'offer_sent', 'offer_lapsed', 'offer_cancelled', 'seat_blocked', 'enrolled'])
            or exists (select 1 from public.vsat_stage_history h0274 where h0274.application_id = vp.application_id
                          and h0274.to_stage = any(array['booked', 'eligible', 'vsat_not_appeared', 'exam_taken', 'vsat_not_cleared', 'vsat_cleared', 'interview_scheduled', 'pi_not_appeared', 'interviewed', 'pi_not_cleared', 'pi_cleared', 'counselling_scheduled', 'counselling_not_appeared', 'counselled', 'offer_sent', 'offer_lapsed', 'offer_cancelled', 'seat_blocked', 'enrolled']))) k_slot, /* 0274 */$n$,
    $n$select * from vis0 where (v_srcs is null or vis0.k_source = any(v_srcs))
                         and (v_slots is null or (case when vis0.k_slot then 'selected' else 'none' end) = any(v_slots)) /* 0274 */$n$,
    $n$(v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css))
                           and (v_slots is null or (case when vis0.k_slot then 'selected' else 'none' end) = any(v_slots)) /* 0274 */ group by vis0.k_source) x),
           'slot', (select coalesce(jsonb_object_agg(x.k, x.n), '{}'::jsonb) from ( /* 0274 */
                        select case when vis0.k_slot then 'selected' else 'none' end k, count(*) n from vis0
                         where (v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css))
                           and (v_srcs is null or vis0.k_source = any(v_srcs)) group by 1) x),$n$];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('0274' in d) > 0 then raise notice '0274: vsat__grid already has the Slot filter (md5 %), left alone', m; return; end if;
  if position('/* 0266 */' in d) = 0 then raise exception '0274: vsat__grid (md5 %) has no 0266 Source filter; apply 0266 first', m; end if;
  for i in 1 .. array_length(a, 1) loop
    n := (length(d) - length(replace(d, a[i], ''))) / length(a[i]);
    if n <> 1 then raise exception '0274: vsat__grid (md5 %) — text % found % times (must be 1)', m, i, n; end if;
    d := replace(d, a[i], b[i]);
  end loop;
  if position('/* 0274 */' in d) = 0 then raise exception '0274: the patch did not take'; end if;
  execute d;
  raise notice '0274: vsat__grid md5 % → %', m, md5(pg_get_functiondef(fn));
end $grid$;
