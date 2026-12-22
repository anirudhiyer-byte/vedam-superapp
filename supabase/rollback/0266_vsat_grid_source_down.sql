-- Rollback of 0266_vsat_grid_source.sql: takes out only the pieces 0266 put into vsat__grid (each marked "0266"), so
-- VSAT Applications has no Source filter or count again. After it, a request with "sources" is refused (UNKNOWN_KEY), as
-- before 0266; roll the app code back too (pipeline-panel.tsx Source dropdown).

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  a text[] := array[
    $n$array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'search', 'columns', 'application_ids', 'limit', 'offset', 'sources' /* 0266 */]);$n$,
    $n$foreach k in array array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'columns', 'application_ids', 'sources' /* 0266 */] loop$n$,
    $n$v_nodate boolean := false; /* 0261 */ v_srcs text[]; /* 0266 */$n$,
    $n$  exception when others then raise exception 'BAD_VALUE: exam_date_ids' using errcode = '22023'; end;
  -- 0266: Source, as on VSAT Leads (the lead's lead_source, exact value): up to 50 values of up to 100 characters
  select array_agg(x) into v_srcs from jsonb_array_elements_text(coalesce(p->'sources', '[]'::jsonb)) x where btrim(x) <> ''; /* 0266 */
  if coalesce(array_length(v_srcs, 1), 0) > 50 or exists (select 1 from unnest(v_srcs) as q0266(v) where char_length(q0266.v) > 100) then raise exception 'BAD_VALUE: sources' using errcode = '22023'; end if; /* 0266 */
$n$,
    $n$  with vis0 as materialized ( /* 0266 */
    select vp.application_id, vp.attempt_no, vp.stage, vp.status, vp.stage_changed_at, am.exam_date_id,
           (select lm.lead_source from public.lead_manager lm where lm.lead_id = am.lead_id) k_source, /* 0266 */$n$,
    $n$  ), vis as materialized ( /* 0266: the Source filter; every count below follows it, except Source's own */
    select * from vis0 where v_srcs is null or vis0.k_source = any(v_srcs)
  ), base as materialized (
    select * from vis
$n$,
    $n$           'source', (select coalesce(jsonb_object_agg(coalesce(x.k_source, 'none'), x.n), '{}'::jsonb) from ( /* 0266 */
                        select vis0.k_source, count(*) n from vis0
                         where (v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css)) group by vis0.k_source) x),
           'counsellor_name', (select$n$];
  b text[] := array[
    $o$array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'search', 'columns', 'application_ids', 'limit', 'offset']);$o$,
    $o$foreach k in array array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'columns', 'application_ids'] loop$o$,
    $o$v_nodate boolean := false; /* 0261 */$o$,
    $o$  exception when others then raise exception 'BAD_VALUE: exam_date_ids' using errcode = '22023'; end;
$o$,
    $o$  with vis as materialized (
    select vp.application_id, vp.attempt_no, vp.stage, vp.status, vp.stage_changed_at, am.exam_date_id,$o$,
    $o$  ), base as materialized (
    select * from vis
$o$,
    $o$           'counsellor_name', (select$o$];
  want int[] := array[1, 1, 1, 1, 1, 1, 1];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('0266' in d) = 0 then raise notice '0266 down: vsat__grid has no 0266 text (md5 %), left alone', m; return; end if;
  for i in 1 .. array_length(a, 1) loop
    n := (length(d) - length(replace(d, a[i], ''))) / length(a[i]);
    if n <> want[i] then raise exception '0266 down: vsat__grid (md5 %) — text % found % times (must be %)', m, i, n, want[i]; end if;
    d := replace(d, a[i], b[i]);
  end loop;
  if position('0266' in d) > 0 then raise exception '0266 down: a 0266 mark would be left behind'; end if;
  execute d;
  raise notice '0266 down: vsat__grid md5 % → %', m, md5(pg_get_functiondef(fn));
end $grid$;
