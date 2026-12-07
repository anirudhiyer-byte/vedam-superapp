-- 0203 · VSAT VPS exactly as the owner's sheet, on production BEFORE the Phase 2 release — STAGING FIRST
--
-- Why: 0195 (VPS = the owner's VSAT-14 sheet) is patched on top of 0172 (Exam Evaluation, Phase 2), and Phase 2 waits for
-- the Phase 1 release (admissions Google account). Until then production used Wheebox's percentage UNROUNDED and kept
-- 7.4 at 65 whatever cut-off Select for PI used, so production's VPS did not match the sheet (found 7 Dec 2026:
-- e.g. 129/200 = 64.5% → 7.34 on production, 7.29 on the sheet). The owner: follow the sheet's formulae strictly.
--
-- What changes — the same rules as 0195, on the functions production already has (0135 bodies):
--   1. vsat__sheet_pctl, vsat__cut_curve — the two private helpers, text identical to 0195 (+ its fix1).
--   2. vsat__vps_calculated (0135 body) → the curve is read at the sheet's whole-number percentile (x.5 → even).
--   3. vsat_select_for_pi (0135 body) → rounded percentile; the cut-off percentile gets VPS 7.4 (the VSAT's curve moves
--      to 0 → 0, X → 7.4, 100 → 9.8), both audited; the preview returns the new curve.
--      2 and 3 get exactly 0195's text changes, so they end with 0195's bodies (same md5).
--   4. vsat_exam_analysis (0135 body) → 0195's two text changes: slabs / > 70 / the cut-off table on the rounded
--      percentile, the cut-off's VPS from (1). The average % stays unrounded (the sheet's AVERAGE of "Percentage").
--   Not here: vsat_exam_below_cutoff (0172 only) and the VSAT Exam table's Percentile column.
--   Nothing stored changes. Grants unchanged (create or replace keeps them); the helpers are private.
--
-- Safe on every database: each body must have the md5 it has on production now (or already the sheet body — then it
-- is left alone), each replaced text must occur exactly once, and each result must have the expected md5; otherwise
-- nothing is applied. On staging (0172 + 0195 in) every body is already the sheet's, so this changes nothing there.
-- Later, Phase 2 on production: 0172 puts its own vsat_exam_analysis, then 0195 patches it as before and skips
-- vsat__vps_calculated / vsat_select_for_pi, which already have its bodies (0195 updated for that on 7 Dec 2026).
--
-- md5 (pg_get_functiondef):          production now                     after 0203 (= sheet)
--   vsat__vps_calculated             d600667d9268a879f635bc34e05c5cec   3d2ebfd53506f4d4fda278ea62a6412e (0195's)
--   vsat_select_for_pi               24148e55015fdd553275298583bb0276   23c41963f1a89744c1d671420f9ecd14 (0195's)
--   vsat_exam_analysis               50517e2e449aad7205af950ee8594164   aaff284f0cc96b851600fadb7f37d291 (staging: 0195's d5d24795…)
-- Rollback: supabase/rollback/0203_vsat_sheet_vps_prod_down.sql
-- Tests:    supabase/tests/vsat_sheet_vps_prod.test.sql (works with or without Phase 2)

-- ═════════════ 1. helpers (as 0195) ═════════════

create or replace function public.vsat__sheet_pctl(p numeric)
returns numeric language sql immutable set search_path to '' as $$
  select case when p is null then null
              when p - floor(p) = 0.5 then case when mod(floor(p), 2) = 0 then floor(p) else floor(p) + 1 end
              else round(p) end
$$;
revoke all on function public.vsat__sheet_pctl(numeric) from public, anon, authenticated;

-- 'vps' is read off the (new) curve with vsat_calc_vps, so it is rounded and clamped like every other VPS (7.40).
create or replace function public.vsat__cut_curve(p_cut numeric, p_anchors jsonb)
returns jsonb language sql immutable set search_path to '' as $$
  with a as (
    select coalesce(jsonb_agg(x order by (x->>'percentile')::numeric), '[]'::jsonb) arr
      from jsonb_array_elements(case when jsonb_typeof(p_anchors) = 'array' then p_anchors else '[]'::jsonb end) x
     where jsonb_typeof(x->'percentile') = 'number' and jsonb_typeof(x->'vps') = 'number'
  ), c as (
    select case when p_cut is not null and p_cut > 0 and p_cut < 100 and jsonb_array_length(a.arr) = 3
                     and (a.arr->0->>'percentile')::numeric = 0 and (a.arr->2->>'percentile')::numeric = 100
                then jsonb_build_array(jsonb_build_object('percentile', 0,     'vps', (a.arr->0->>'vps')::numeric),
                                       jsonb_build_object('percentile', p_cut, 'vps', (a.arr->1->>'vps')::numeric),
                                       jsonb_build_object('percentile', 100,   'vps', (a.arr->2->>'vps')::numeric)) end moved
      from a
  )
  select case when p_cut is null then null
              when c.moved is not null then jsonb_build_object('moved', true, 'vps', public.vsat_calc_vps(p_cut, c.moved), 'anchors', c.moved)
              else jsonb_build_object('moved', false, 'vps', public.vsat_calc_vps(p_cut, p_anchors), 'anchors', p_anchors) end
    from c
$$;
revoke all on function public.vsat__cut_curve(numeric, jsonb) from public, anon, authenticated;

-- ═════════════ 2–4. patch the three bodies ═════════════

create or replace function pg_temp.vsat_0203_patch(p_fn regprocedure, p_from_md5 text, p_done_md5 text[], p_result_md5 text,
                                                   p_from text[], p_to text[])
returns text language plpgsql as $$
declare d text; i int; n int;
begin
  d := pg_get_functiondef(p_fn);
  if md5(d) = any(p_done_md5) then return format('%s: already the sheet body (md5 %s), left alone', p_fn, md5(d)); end if;
  if md5(d) <> p_from_md5 then
    raise exception '0203: % is not the expected body (md5 %, expected % or one of %)', p_fn, md5(d), p_from_md5, p_done_md5;
  end if;
  for i in 1 .. array_length(p_from, 1) loop
    n := (length(d) - length(replace(d, p_from[i], ''))) / length(p_from[i]);
    if n <> 1 then raise exception '0203: % — text % found % times (must be once)', p_fn, i, n; end if;
    d := replace(d, p_from[i], p_to[i]);
  end loop;
  execute d;
  if md5(pg_get_functiondef(p_fn)) <> p_result_md5 then
    raise exception '0203: % came out with md5 %, expected %', p_fn, md5(pg_get_functiondef(p_fn)), p_result_md5;
  end if;
  return format('%s: patched to the sheet body (md5 %s)', p_fn, p_result_md5);
end $$;

select pg_temp.vsat_0203_patch('public.vsat__vps_calculated(numeric, numeric, uuid)',
  'd600667d9268a879f635bc34e05c5cec', array['3d2ebfd53506f4d4fda278ea62a6412e'], '3d2ebfd53506f4d4fda278ea62a6412e',
  array['public.vsat_calc_vps(p_percentile, coalesce('],
  array['public.vsat_calc_vps(public.vsat__sheet_pctl(p_percentile), coalesce(']);

select pg_temp.vsat_0203_patch('public.vsat_select_for_pi(jsonb)',
  '24148e55015fdd553275298583bb0276', array['23c41963f1a89744c1d671420f9ecd14'], '23c41963f1a89744c1d671420f9ecd14',
  array['v_label text; v_anchors jsonb; v_vps numeric;',
        '  v_vps := public.vsat_calc_vps(v_cut, v_anchors);',
        'vp.stage, vp.status, am.exam_percentile pctl,',
        '''percentile'', v_cut, ''vps_cutoff'', v_vps,',
        '  if v_old->''cleared_vps_cutoff'' is distinct from to_jsonb(v_vps) then',
        '    update public.vsat_exam_dates set cleared_vps_cutoff = v_vps, updated_at = now() where id = v_date;',
        'jsonb_build_object(''vps_anchors'', v_old->''vps_anchors'', ''cleared_vps_cutoff'', v_vps,'],
  array['v_label text; v_anchors jsonb; v_vps numeric; v_curve jsonb; v_new jsonb;',
        '  v_curve := public.vsat__cut_curve(v_cut, v_anchors);  -- 0195: the cut-off percentile gets the curve''s pass VPS (sheet: "VPS (65)")' || chr(10) ||
        '  v_vps := (v_curve->>''vps'')::numeric;',
        'vp.stage, vp.status, public.vsat__sheet_pctl(am.exam_percentile) pctl,',
        '''percentile'', v_cut, ''vps_cutoff'', v_vps, ''vps_anchors'', case when (v_curve->>''moved'')::boolean then v_curve->''anchors'' end,',
        '  v_new := case when (v_curve->>''moved'')::boolean then v_curve->''anchors'' else v_old->''vps_anchors'' end;' || chr(10) ||
        '  if v_old->''cleared_vps_cutoff'' is distinct from to_jsonb(v_vps) or v_old->''vps_anchors'' is distinct from v_new then',
        '    update public.vsat_exam_dates set cleared_vps_cutoff = v_vps, updated_at = now(),' || chr(10) ||
        '           vps_anchors = case when (v_curve->>''moved'')::boolean then v_curve->''anchors'' else vps_anchors end where id = v_date;',
        'jsonb_build_object(''vps_anchors'', v_new, ''cleared_vps_cutoff'', v_vps,']);

-- staging has 0172 + 0195 (d5d24795…): left alone
select pg_temp.vsat_0203_patch('public.vsat_exam_analysis(jsonb)',
  '50517e2e449aad7205af950ee8594164', array['aaff284f0cc96b851600fadb7f37d291', 'd5d247957ee74ec3896a8e4fc680dab9'], 'aaff284f0cc96b851600fadb7f37d291',
  array['select public.vsat_calc_vps(v_cut, coalesce(d.vps_anchors, s.vps_anchors)) into v_vps',
        'select am.exam_percentile pctl, public.vsat__exam_pct('],
  array['select (public.vsat__cut_curve(v_cut, coalesce(d.vps_anchors, s.vps_anchors))->>''vps'')::numeric into v_vps',
        'select public.vsat__sheet_pctl(am.exam_percentile) pctl, public.vsat__exam_pct(']);

drop function pg_temp.vsat_0203_patch(regprocedure, text, text[], text, text[], text[]);
