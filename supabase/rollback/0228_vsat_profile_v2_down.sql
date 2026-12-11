-- Rollback of 0228 (VSAT profile analysis v2). Puts back exactly what was there before:
--   vsat_profile_start          the 0191 body (the three lines 0228 changed go back; staging md5 2c492335… before 0228)
--   vsat__profile_fields_v2, vsat_profile_save_v2   dropped
--   app_flags.vsat_profile_version                  deleted (with it, every profile goes back to the current structure)
-- Profiles already saved by v2 stay as text in counselling_assignments.profile_analysis (the panel shows the text as before).
-- Quicker way back without this file: set app_flags.vsat_profile_version to 'v1' (no deploy, no DB change of functions).

do $rb$
declare d text := pg_get_functiondef('public.vsat_profile_start(text)'::regprocedure);
begin
  if position('-- 0228' in d) = 0 then
    raise notice '0228 rollback: vsat_profile_start has no 0228 lines; left as it is';
  else
    d := replace(d, 'v_campus text; run uuid; f jsonb; v_ver text;  -- 0228', 'v_campus text; run uuid; f jsonb;');
    d := replace(d,
      'v_ver := coalesce((select fl.value from public.app_flags fl where fl.key = ''vsat_profile_version''), ''v1'');  -- 0228' || chr(10) ||
      '  f := case when v_ver = ''v2'' then public.vsat__profile_fields_v2(p_application_id) else public.vsat__profile_fields(p_application_id) end;  -- 0228',
      'f := public.vsat__profile_fields(p_application_id);');
    d := replace(d, 'return jsonb_build_object(''run_id'', run, ''fields'', f, ''version'', case when v_ver = ''v2'' then ''v2'' else ''v1'' end);  -- 0228',
      'return jsonb_build_object(''run_id'', run, ''fields'', f);');
    if position('0228' in d) > 0 or position('v_ver' in d) > 0 then
      raise exception '0228 rollback: vsat_profile_start still has 0228 text after the swap; stop (nothing changed)';
    end if;
    execute d;
  end if;
end $rb$;

drop function if exists public.vsat_profile_save_v2(uuid, text, text, text, jsonb);
drop function if exists public.vsat__profile_fields_v2(text);
delete from public.app_flags where key = 'vsat_profile_version';
