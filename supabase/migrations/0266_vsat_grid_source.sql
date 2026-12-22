-- 0266 · VSAT Applications: Source dropdown, the same as VSAT Leads (owner's request, 22 Dec 2026) — STAGING FIRST
--
-- VSAT Leads filters and counts Source on the lead's lead_source (0159: exact stored value, empty = 'none'). VSAT
-- Applications had no Source. This gives vsat__grid the same: request key "sources" (up to 50 values, each up to 100
-- characters, blanks dropped) and a "source" count in the facets. Every caller goes through vsat__grid (list, Export CSV,
-- Send Communication), so one function changes.
--
-- How: the visible-rows step is renamed vis0 and carries k_source (the application's lead → lead_manager.lead_source); a
-- thin "vis" step applies the Source filter, so the table, the totals and every existing count follow it unchanged; the
-- new "source" count reads vis0 with all the other filters (not its own), exactly like the other dropdowns.
--
-- Like 0219 / 0261, this patches the text of whatever vsat__grid body is live (staging and production differ), only if
-- each text is found exactly once; otherwise nothing is applied. Every new piece carries a "0266" mark.
-- Grants unchanged (create or replace keeps them).
-- Rollback: supabase/rollback/0266_vsat_grid_source_down.sql
-- Tests:    supabase/tests/vsat_grid_source.test.sql

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  a text[] := array[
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
  b text[] := array[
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
  want int[] := array[1, 1, 1, 1, 1, 1, 1];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('0266' in d) > 0 then raise notice '0266: vsat__grid already has the Source filter (md5 %), left alone', m; return; end if;
  for i in 1 .. array_length(a, 1) loop
    n := (length(d) - length(replace(d, a[i], ''))) / length(a[i]);
    if n <> want[i] then raise exception '0266: vsat__grid (md5 %) — text % found % times (must be %)', m, i, n, want[i]; end if;
    d := replace(d, a[i], b[i]);
  end loop;
  if position('/* 0266 */' in d) = 0 then raise exception '0266: the patch did not take'; end if;
  execute d;
  raise notice '0266: vsat__grid md5 % → %', m, md5(pg_get_functiondef(fn));
end $grid$;
