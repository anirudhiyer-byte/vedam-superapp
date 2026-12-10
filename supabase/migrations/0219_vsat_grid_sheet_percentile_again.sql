-- 0219 · Release A: put the VSAT table's whole-number Percentile back after the grid is restated — STAGING FIRST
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
