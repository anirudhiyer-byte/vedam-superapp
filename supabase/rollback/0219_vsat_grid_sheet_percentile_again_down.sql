-- Rollback of 0219 (Release A: the VSAT table's whole-number Percentile put back after the grid is restated)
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
