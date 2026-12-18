-- 0261 · VSAT grid: "Not booked" in the VSAT dropdown (owner's request, 18 Dec 2026) — STAGING FIRST
--
-- The VSAT dropdown only lists real exam dates, so students with no VSAT slot yet could not be picked. The database already
-- counts them in the dropdown's facet under the key 'none' (null exam_date_id). This lets exam_date_ids carry that same
-- 'none' value (as interviewer_ids / counsellor_ids already do, 0140 / 0158):
--   exam_date_ids = ['none']            → only students with no VSAT slot
--   exam_date_ids = ['<uuid>', 'none']  → that VSAT or no slot
--   no exam_date_ids                    → everyone (unchanged)
-- Every caller goes through vsat__grid (vsat_grid_list, vsat_grid_export for CSV and comms), so one function changes.
--
-- Like 0219, this patches the text of whatever vsat__grid body is live (staging and production differ), and only if each
-- text is found the expected number of times; otherwise nothing is applied:
--   the declaration   v_form text[]; …                    once   → + v_nodate boolean
--   the parse line    select array_agg(x::uuid) into …    once   → 'none' sets v_nodate; other values must still be uuids
--   the filter        (v_dates is null or vis.exam_date_id = any(v_dates))   8 times (rows + 7 facets) → also null dates
-- New text carries a "0261" mark so the rollback takes out only what 0261 put in.
-- Grants unchanged (create or replace keeps them).
-- Rollback: supabase/rollback/0261_vsat_grid_not_booked_down.sql
-- Tests:    supabase/tests/vsat_grid_not_booked.test.sql

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  old_l text[] := array[
    $o$v_form text[]; v_pay text[]; v_ivs text[]; v_css text[];$o$,
    $o$select array_agg(x::uuid) into v_dates from jsonb_array_elements_text(coalesce(p->'exam_date_ids', '[]'::jsonb)) x;$o$,
    $o$(v_dates is null or vis.exam_date_id = any(v_dates))$o$];
  new_l text[] := array[
    $n$v_form text[]; v_pay text[]; v_ivs text[]; v_css text[]; v_nodate boolean := false; /* 0261 */$n$,
    $n$select array_agg(x::uuid) filter (where x <> 'none'), coalesce(bool_or(x = 'none'), false) /* 0261 */ into v_dates, v_nodate from jsonb_array_elements_text(coalesce(p->'exam_date_ids', '[]'::jsonb)) x;$n$,
    $n$((v_dates is null and not v_nodate) or vis.exam_date_id = any(v_dates) or (v_nodate and vis.exam_date_id is null)) /* 0261 */$n$];
  want int[] := array[1, 1, 8];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('/* 0261 */' in d) > 0 then
    raise notice '0261: vsat__grid already has the Not booked filter (md5 %), left alone', m;
    return;
  end if;
  for i in 1 .. 3 loop
    n := (length(d) - length(replace(d, old_l[i], ''))) / length(old_l[i]);
    if n <> want[i] then raise exception '0261: vsat__grid (md5 %) — text % found % times (must be %)', m, i, n, want[i]; end if;
    d := replace(d, old_l[i], new_l[i]);
  end loop;
  execute d;
  d := pg_get_functiondef(fn);
  for i in 1 .. 3 loop
    if position(old_l[i] in d) > 0 and i > 1 then raise exception '0261: vsat__grid still has the old text %', i; end if;
    if position(new_l[i] in d) = 0 then raise exception '0261: vsat__grid did not take change %', i; end if;
  end loop;
  raise notice '0261: vsat__grid patched (md5 % → %)', m, md5(d);
end $grid$;
