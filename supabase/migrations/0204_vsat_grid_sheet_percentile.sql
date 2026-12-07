-- 0204 · VSAT Exam table: the "Percentile" column shows (and filters on) the sheet's whole-number percentile — STAGING FIRST
--
-- The owner's sheet ("14th July" / "Test Result") shows Percentile as a whole number: Wheebox's percentage rounded, a tie
-- (x.5) going to the even number (vsat__sheet_pctl, 0195 / 0203). The table showed the unrounded value we store (64.75)
-- while VPS and the cut-offs use 65. Now the grid's exam_percentile cell and its filter use vsat__sheet_pctl, so what the
-- table shows, what a filter matches and what VPS / Select for PI use are the same number. "Exam %" keeps the unrounded
-- percentage. Nothing stored changes.
--
-- History: this change ran on staging on 1 Dec 2026 as "0196_vsat_grid_sheet_percentile" (staging's 0172..0193 grid body,
-- md5 e6cb878b…), but the file was never saved in the repo, and 0196 is taken (growth season sources). Saved here on
-- 7 Dec 2026 under 0204, with production's grid body added so production gets the same column before Phase 2.
--
-- vsat__grid is patched in place with the same two text changes as on 1 Dec. The body must be one of:
--   d5a1b109d04a26cba155a418eff3ef01  production now (0135 body)             → 3ee3977925d244ca6a30ef3a2b519b1a
--   e6cb878b1064bf67aab62e736769a415  staging's body before 1 Dec's change    → 761ac6ec6aebd16645d92a63a664f57f
-- or already carry both rounded lines (staging today) — then it is left alone. Each replaced text must occur exactly once
-- and the result must have the md5 above; otherwise nothing is applied. Grants unchanged (create or replace keeps them).
-- Needs vsat__sheet_pctl (0195 or 0203) first.
-- Later releases that restate vsat__grid in full (0140, 0172, 0173, …) drop these two lines on production again; re-apply
-- the rounding after them (the release notes list it).
-- Rollback: supabase/rollback/0204_vsat_grid_sheet_percentile_down.sql
-- Tests:    supabase/tests/vsat_grid_sheet_percentile.test.sql

do $$
begin
  if to_regprocedure('public.vsat__sheet_pctl(numeric)') is null then
    raise exception '0204: needs public.vsat__sheet_pctl (apply 0203 or 0195 first)';
  end if;
end $$;

create or replace function pg_temp.vsat_0204_patch(p_fn regprocedure, p_pairs text[][], p_done text[], p_from text[], p_to text[])
returns text language plpgsql as $$
declare d text; m text; i int; n int; v_result text;
begin
  d := pg_get_functiondef(p_fn);
  m := md5(d);
  if position(p_done[1] in d) > 0 and position(p_done[2] in d) > 0 then
    return format('%s: already shows the sheet percentile (md5 %s), left alone', p_fn, m);
  end if;
  for i in 1 .. array_length(p_pairs, 1) loop
    if p_pairs[i][1] = m then v_result := p_pairs[i][2]; end if;
  end loop;
  if v_result is null then raise exception '0204: % is not an expected body (md5 %)', p_fn, m; end if;
  for i in 1 .. array_length(p_from, 1) loop
    n := (length(d) - length(replace(d, p_from[i], ''))) / length(p_from[i]);
    if n <> 1 then raise exception '0204: % — text % found % times (must be once)', p_fn, i, n; end if;
    d := replace(d, p_from[i], p_to[i]);
  end loop;
  execute d;
  if md5(pg_get_functiondef(p_fn)) <> v_result then
    raise exception '0204: % came out with md5 %, expected %', p_fn, md5(pg_get_functiondef(p_fn)), v_result;
  end if;
  return format('%s: patched (md5 %s → %s)', p_fn, m, v_result);
end $$;

select pg_temp.vsat_0204_patch('public.vsat__grid(jsonb, integer, boolean, boolean)',
  array[array['d5a1b109d04a26cba155a418eff3ef01', '3ee3977925d244ca6a30ef3a2b519b1a'],
        array['e6cb878b1064bf67aab62e736769a415', '761ac6ec6aebd16645d92a63a664f57f']],
  array['then ''public.vsat__sheet_pctl(am.exam_percentile)''',
        'jsonb_build_object(''exam_percentile'', public.vsat__sheet_pctl((pj.am_j->>''exam_percentile'')::numeric))'],
  array['        fexpr := format(''am.%I'', fcol);',
        'pj.am_j || jsonb_build_object('],
  array['        fexpr := case when fcol = ''exam_percentile'' then ''public.vsat__sheet_pctl(am.exam_percentile)'' else format(''am.%I'', fcol) end;  -- 0196: the sheet''s whole-number percentile',
        'pj.am_j || jsonb_build_object(''exam_percentile'', public.vsat__sheet_pctl((pj.am_j->>''exam_percentile'')::numeric)) || jsonb_build_object(']);

drop function pg_temp.vsat_0204_patch(regprocedure, text[][], text[], text[], text[]);
