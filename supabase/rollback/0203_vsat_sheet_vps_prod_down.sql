-- Rollback of 0203_vsat_sheet_vps_prod.
--
-- Where 0203 did the work (production before Phase 2: vsat_exam_analysis has 0203's body aaff284f…), this puts the three
-- bodies back exactly as before 0203 and drops the two helpers. Afterwards the md5s are production's pre-0203 ones:
--   vsat__vps_calculated d600667d9268a879f635bc34e05c5cec · vsat_select_for_pi 24148e55015fdd553275298583bb0276
--   vsat_exam_analysis   50517e2e449aad7205af950ee8594164
-- Where Phase 2 is in (vsat_exam_analysis is 0172's 51ec0335… or 0195's d5d24795… — staging, or production after that
-- release), 0203 changed nothing or 0195 owns these bodies now, so this changes nothing: undo 0195 with its own rollback.
-- Every body must have the md5 0203 left it with and each text must occur exactly once — otherwise nothing changes.
-- Grants unchanged (create or replace keeps them).
-- Not undone: a VSAT curve / cut-off that Select for PI saved while 0203 was live (audited in vsat_settings_audit).

create or replace function pg_temp.vsat_0203_unpatch(p_fn regprocedure, p_from_md5 text, p_result_md5 text, p_from text[], p_to text[])
returns void language plpgsql as $$
declare d text; i int; n int;
begin
  d := pg_get_functiondef(p_fn);
  if md5(d) <> p_from_md5 then raise exception '0203 down: % is not the 0203 body (md5 %, expected %)', p_fn, md5(d), p_from_md5; end if;
  for i in 1 .. array_length(p_from, 1) loop
    n := (length(d) - length(replace(d, p_from[i], ''))) / length(p_from[i]);
    if n <> 1 then raise exception '0203 down: % — text % found % times (must be once)', p_fn, i, n; end if;
    d := replace(d, p_from[i], p_to[i]);
  end loop;
  execute d;
  if md5(pg_get_functiondef(p_fn)) <> p_result_md5 then
    raise exception '0203 down: % came out with md5 %, expected %', p_fn, md5(pg_get_functiondef(p_fn)), p_result_md5;
  end if;
end $$;

do $$
declare a text := md5(pg_get_functiondef('public.vsat_exam_analysis(jsonb)'::regprocedure));
begin
  if a in ('51ec0335a2aa6ffbdc673df83e517dfc', 'd5d247957ee74ec3896a8e4fc680dab9') then
    raise notice '0203 down: Phase 2 (0172) is in — nothing to undo here (use 0195''s rollback)';
    return;
  end if;
  if a <> 'aaff284f0cc96b851600fadb7f37d291' then
    raise exception '0203 down: vsat_exam_analysis is neither 0203''s nor Phase 2''s body (md5 %)', a;
  end if;

  perform pg_temp.vsat_0203_unpatch('public.vsat__vps_calculated(numeric, numeric, uuid)',
    '3d2ebfd53506f4d4fda278ea62a6412e', 'd600667d9268a879f635bc34e05c5cec',
    array['public.vsat_calc_vps(public.vsat__sheet_pctl(p_percentile), coalesce('],
    array['public.vsat_calc_vps(p_percentile, coalesce(']);

  perform pg_temp.vsat_0203_unpatch('public.vsat_select_for_pi(jsonb)',
    '23c41963f1a89744c1d671420f9ecd14', '24148e55015fdd553275298583bb0276',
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

  perform pg_temp.vsat_0203_unpatch('public.vsat_exam_analysis(jsonb)',
    'aaff284f0cc96b851600fadb7f37d291', '50517e2e449aad7205af950ee8594164',
    array['select (public.vsat__cut_curve(v_cut, coalesce(d.vps_anchors, s.vps_anchors))->>''vps'')::numeric into v_vps',
          'select public.vsat__sheet_pctl(am.exam_percentile) pctl, public.vsat__exam_pct('],
    array['select public.vsat_calc_vps(v_cut, coalesce(d.vps_anchors, s.vps_anchors)) into v_vps',
          'select am.exam_percentile pctl, public.vsat__exam_pct(']);

  drop function if exists public.vsat__cut_curve(numeric, jsonb);
  drop function if exists public.vsat__sheet_pctl(numeric);
end $$;

drop function pg_temp.vsat_0203_unpatch(regprocedure, text, text, text[], text[]);
