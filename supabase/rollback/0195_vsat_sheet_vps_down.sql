-- Rollback of 0195_vsat_sheet_vps: puts the four bodies back exactly as before 0195 (each body must have the md5 0195
-- left it with, and each text must occur exactly once — otherwise nothing changes), then drops the two helpers.
-- Grants are unchanged (create or replace keeps them). Afterwards the md5s are the pre-0195 ones:
--   vsat__vps_calculated d600667d9268a879f635bc34e05c5cec · vsat_exam_analysis 51ec0335a2aa6ffbdc673df83e517dfc
--   vsat_select_for_pi 24148e55015fdd553275298583bb0276 · vsat_exam_below_cutoff 1f2fa38cfc035eb1179b25b907b13737
-- Not undone: a VSAT curve / cut-off that Select for PI saved while 0195 was live (audited in vsat_settings_audit).

create or replace function pg_temp.vsat_0195_unpatch(p_fn regprocedure, p_md5 text, p_from text[], p_to text[])
returns void language plpgsql as $$
declare d text; i int; n int;
begin
  d := pg_get_functiondef(p_fn);
  if md5(d) <> p_md5 then raise exception '0195 down: % is not the 0195 body (md5 %, expected %)', p_fn, md5(d), p_md5; end if;
  for i in 1 .. array_length(p_from, 1) loop
    n := (length(d) - length(replace(d, p_from[i], ''))) / length(p_from[i]);
    if n <> 1 then raise exception '0195 down: % — text % found % times (must be once)', p_fn, i, n; end if;
    d := replace(d, p_from[i], p_to[i]);
  end loop;
  execute d;
end $$;

select pg_temp.vsat_0195_unpatch('public.vsat__vps_calculated(numeric, numeric, uuid)', '3d2ebfd53506f4d4fda278ea62a6412e',
  array['public.vsat_calc_vps(public.vsat__sheet_pctl(p_percentile), coalesce('],
  array['public.vsat_calc_vps(p_percentile, coalesce(']);

select pg_temp.vsat_0195_unpatch('public.vsat_exam_analysis(jsonb)', 'd5d247957ee74ec3896a8e4fc680dab9',
  array['select (public.vsat__cut_curve(v_cut, coalesce(d.vps_anchors, s.vps_anchors))->>''vps'')::numeric into v_vps',
        'select public.vsat__sheet_pctl(am.exam_percentile) pctl, public.vsat__exam_pct('],
  array['select public.vsat_calc_vps(v_cut, coalesce(d.vps_anchors, s.vps_anchors)) into v_vps',
        'select am.exam_percentile pctl, public.vsat__exam_pct(']);

select pg_temp.vsat_0195_unpatch('public.vsat_select_for_pi(jsonb)', '23c41963f1a89744c1d671420f9ecd14',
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
  array['v_label text; v_anchors jsonb; v_vps numeric;',
        '  v_vps := public.vsat_calc_vps(v_cut, v_anchors);',
        'vp.stage, vp.status, am.exam_percentile pctl,',
        '''percentile'', v_cut, ''vps_cutoff'', v_vps,',
        '  if v_old->''cleared_vps_cutoff'' is distinct from to_jsonb(v_vps) then',
        '    update public.vsat_exam_dates set cleared_vps_cutoff = v_vps, updated_at = now() where id = v_date;',
        'jsonb_build_object(''vps_anchors'', v_old->''vps_anchors'', ''cleared_vps_cutoff'', v_vps,']);

select pg_temp.vsat_0195_unpatch('public.vsat_exam_below_cutoff(jsonb)', '690af25f0e55474268bd569dc81ac8b3',
  array['vp.stage, public.vsat__sheet_pctl(am.exam_percentile) pctl,'],
  array['vp.stage, am.exam_percentile pctl,']);

drop function pg_temp.vsat_0195_unpatch(regprocedure, text, text[], text[]);

drop function if exists public.vsat__cut_curve(numeric, jsonb);
drop function if exists public.vsat__sheet_pctl(numeric);
