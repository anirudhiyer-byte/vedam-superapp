-- 0195 · VSAT VPS exactly as the owner's sheet (VSAT-14 "Test Result") — STAGING FIRST
--
-- From the owner's review (24 Nov 2026: "this has to be the exact replica of how we did it on the sheet"; "based on the
-- analysis we decide the VPS") and his VSAT-14 sheet, checked on 1 Dec 2026:
--   * The sheet's "Percentile" is Wheebox's percentage rounded to a whole number, a tie (x.5) going to the even number
--     (54.5 → 54, 75.5 → 76): 32 of 32 rows of VSAT-14, and 639 of 649 rows of the 2026 student-details sheet (9 of the
--     other 10 are a 50-mark test scored against 45, one is 29.5 → 29). Wheebox's
--     push gives us the unrounded percentage (stored in exam_percentile), so VPS, the slabs, the > 70 count, the cut-off
--     tables and Select for PI now use that rounding. The average stays on the unrounded percentage (the sheet's
--     AVERAGE(P)). Nothing stored changes.
--   * The sheet's VPS column is "VPS (65)" = IF(Q<=65, Q/65*7.4, 7.4 + (Q-65)/35*2.4): the chosen cut-off percentile is
--     VPS 7.4, 100 is 9.8. Everyone on its "Selected For PI" and counselling lists has VPS ≥ 7.4 (two by hand). So
--     Select for PI at percentile X now gives the VSAT the same curve with X in the middle (0 → 0, X → 7.4, 100 → 9.8,
--     the VPS values taken from the VSAT's own curve or else the Exam Center default) and saves 7.4 as its cut-off.
--     Before 0195 the curve stayed and the cut-off was the curve's VPS at X (e.g. 3.98 at 35). A curve that is not
--     0 / middle / 100 (three anchors) keeps the old behaviour.
--
-- What changes:
--   1. vsat__sheet_pctl(numeric) — private helper: the sheet's whole-number percentile.
--   2. vsat__cut_curve(cut, anchors) — private helper: {anchors, vps, moved} for a cut-off (see above).
--   3. vsat__vps_calculated (0135 body): the curve is read at the rounded percentile.
--   4. vsat_exam_analysis (0172 body): rounded percentile for slabs / > 70 / tables; the cut-off's VPS from (2).
--   5. vsat_select_for_pi (0135 body): rounded percentile; the cut-off and the VSAT's curve from (2), both audited;
--      the preview also returns the new curve (vps_anchors).
--   6. vsat_exam_below_cutoff (0172 body): shows the rounded percentile.
-- 3–6 are patched in place: each body must have the md5 it had on staging and production before 0195 (production needs
-- 0172 first), and each replaced text must occur exactly once — otherwise nothing is applied. Grants are unchanged
-- (create or replace keeps them); the helpers are revoked from public / anon / authenticated.
-- Production (7 Dec 2026): 0203 gives production 3 and 5 (and the helpers) before Phase 2, ending with exactly this file's
-- bodies; so a body of 3 / 5 that already has its 0195 md5 is left alone (p_done). 4 and 6 come fresh from 0172.
-- Rollback: supabase/rollback/0195_vsat_sheet_vps_down.sql
-- Tests:    supabase/tests/vsat_sheet_vps.test.sql (+ vsat_exam_results_pi, vsat_exam_evaluation and the other VSAT suites)

-- ═════════════ 1–2. helpers ═════════════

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

-- ═════════════ 3–6. patch the four bodies ═════════════

create or replace function pg_temp.vsat_0195_patch(p_fn regprocedure, p_md5 text, p_from text[], p_to text[], p_done text default null)
returns void language plpgsql as $$
declare d text; i int; n int;
begin
  d := pg_get_functiondef(p_fn);
  if p_done is not null and md5(d) = p_done then raise notice '0195: % already has the 0195 body (0203), left alone', p_fn; return; end if;
  if md5(d) <> p_md5 then raise exception '0195: % is not the expected body (md5 %, expected %)', p_fn, md5(d), p_md5; end if;
  for i in 1 .. array_length(p_from, 1) loop
    n := (length(d) - length(replace(d, p_from[i], ''))) / length(p_from[i]);
    if n <> 1 then raise exception '0195: % — text % found % times (must be once)', p_fn, i, n; end if;
    d := replace(d, p_from[i], p_to[i]);
  end loop;
  execute d;
end $$;

select pg_temp.vsat_0195_patch('public.vsat__vps_calculated(numeric, numeric, uuid)', 'd600667d9268a879f635bc34e05c5cec',
  array['public.vsat_calc_vps(p_percentile, coalesce('],
  array['public.vsat_calc_vps(public.vsat__sheet_pctl(p_percentile), coalesce('],
  '3d2ebfd53506f4d4fda278ea62a6412e');

select pg_temp.vsat_0195_patch('public.vsat_exam_analysis(jsonb)', '51ec0335a2aa6ffbdc673df83e517dfc',
  array['select public.vsat_calc_vps(v_cut, coalesce(d.vps_anchors, s.vps_anchors)) into v_vps',
        'select am.exam_percentile pctl, public.vsat__exam_pct('],
  array['select (public.vsat__cut_curve(v_cut, coalesce(d.vps_anchors, s.vps_anchors))->>''vps'')::numeric into v_vps',
        'select public.vsat__sheet_pctl(am.exam_percentile) pctl, public.vsat__exam_pct(']);

select pg_temp.vsat_0195_patch('public.vsat_select_for_pi(jsonb)', '24148e55015fdd553275298583bb0276',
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
        'jsonb_build_object(''vps_anchors'', v_new, ''cleared_vps_cutoff'', v_vps,'],
  '23c41963f1a89744c1d671420f9ecd14');

select pg_temp.vsat_0195_patch('public.vsat_exam_below_cutoff(jsonb)', '1f2fa38cfc035eb1179b25b907b13737',
  array['vp.stage, am.exam_percentile pctl,'],
  array['vp.stage, public.vsat__sheet_pctl(am.exam_percentile) pctl,']);

drop function pg_temp.vsat_0195_patch(regprocedure, text, text[], text[], text);
