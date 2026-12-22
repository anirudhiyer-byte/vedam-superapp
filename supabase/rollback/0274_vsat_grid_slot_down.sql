-- Rollback of 0274 (VSAT Applications Slot dropdown): the exact reverse of the 0274 text swap, only if each 0274 text
-- is found exactly once; otherwise nothing is changed. Afterwards vsat__grid is byte-for-byte what it was before 0274.

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  a text[] := array[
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
  b text[] := array[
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
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('0274' in d) = 0 then raise notice '0274 down: vsat__grid has no Slot filter (md5 %), left alone', m; return; end if;
  for i in 1 .. array_length(a, 1) loop
    n := (length(d) - length(replace(d, a[i], ''))) / length(a[i]);
    if n <> 1 then raise exception '0274 down: vsat__grid (md5 %) — text % found % times (must be 1)', m, i, n; end if;
    d := replace(d, a[i], b[i]);
  end loop;
  if position('0274' in d) > 0 then raise exception '0274 down: a 0274 piece is still there'; end if;
  execute d;
  raise notice '0274 down: vsat__grid md5 % → %', m, md5(pg_get_functiondef(fn));
end $grid$;
