-- Rollback of 0261_vsat_grid_not_booked.sql: takes out only the three texts 0261 put into vsat__grid (marked "0261"),
-- so the VSAT filter accepts exam date ids only again. Nothing is changed if the 0261 texts are not there.
-- After the rollback, a request with exam_date_ids = ['none'] fails with BAD_VALUE: exam_date_ids (as before 0261);
-- roll the app code back too (src/lib/vsat/grid.ts vsatOptions, pipeline-panel.tsx).

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  new_l text[] := array[
    $n$v_form text[]; v_pay text[]; v_ivs text[]; v_css text[]; v_nodate boolean := false; /* 0261 */$n$,
    $n$select array_agg(x::uuid) filter (where x <> 'none'), coalesce(bool_or(x = 'none'), false) /* 0261 */ into v_dates, v_nodate from jsonb_array_elements_text(coalesce(p->'exam_date_ids', '[]'::jsonb)) x;$n$,
    $n$((v_dates is null and not v_nodate) or vis.exam_date_id = any(v_dates) or (v_nodate and vis.exam_date_id is null)) /* 0261 */$n$];
  old_l text[] := array[
    $o$v_form text[]; v_pay text[]; v_ivs text[]; v_css text[];$o$,
    $o$select array_agg(x::uuid) into v_dates from jsonb_array_elements_text(coalesce(p->'exam_date_ids', '[]'::jsonb)) x;$o$,
    $o$(v_dates is null or vis.exam_date_id = any(v_dates))$o$];
  want int[] := array[1, 1, 8];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('/* 0261 */' in d) = 0 then
    raise notice '0261 down: vsat__grid has no 0261 text (md5 %), left alone', m;
    return;
  end if;
  for i in 1 .. 3 loop
    n := (length(d) - length(replace(d, new_l[i], ''))) / length(new_l[i]);
    if n <> want[i] then raise exception '0261 down: vsat__grid (md5 %) — 0261 text % found % times (must be %)', m, i, n, want[i]; end if;
    d := replace(d, new_l[i], old_l[i]);
  end loop;
  if position('0261' in d) > 0 then raise exception '0261 down: a 0261 mark would be left behind'; end if;
  execute d;
  raise notice '0261 down: vsat__grid restored (md5 % → %)', m, md5(pg_get_functiondef(fn));
end $grid$;
