-- Tests for migration 0228 (run on STAGING after 0228): profile analysis v2 and its switch back to v1.
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
-- Nothing is left behind: everything happens inside a block that is rolled back with a private error code
-- (the flag change, the saved test profile, the rollback of 0228). Uses one existing dummy student (DUMMY-VSAT-00053,
-- counselling scheduled) and a fake admin (@example.invalid). The rollback text below is copied from
-- supabase/rollback/0228_vsat_profile_v2_down.sql (copy again when that file changes).

create or replace function pg_temp.mk_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_role text default 'authenticated')
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_role = 'anon' then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    set local role anon;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.labels(p jsonb)
returns text[] language sql as $$ select coalesce(array_agg(e->>0), '{}') from jsonb_array_elements(p) e $$;

create or replace function pg_temp.run_vsat_0228_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; r jsonb; s text; l text[]; n int; app text := 'DUMMY-VSAT-00053'; run uuid; pa jsonb;
  rb text := $zz$do $rb$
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
delete from public.app_flags where key = 'vsat_profile_version';$zz$;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    adm := pg_temp.mk_user('zz-28-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    delete from public.vsat_profile_runs where application_id = app and status = 'started';

    -- A. the switch
    s := (select value from public.app_flags where key = 'vsat_profile_version');
    t_name := t_name || text 'A1 the switch exists and starts at v1 (the current structure)'; t_det := t_det || coalesce(s, '(none)'); t_pass := t_pass || (s = 'v1');
    r := pg_temp.call_as(adm, format('select public.vsat_profile_start(%L)', app));
    l := pg_temp.labels(r->'fields');
    t_name := t_name || text 'A2 v1: start returns version v1 and the same fields as vsat__profile_fields'; t_det := t_det || (coalesce(r->>'version', '?') || ' | ' || array_length(l, 1));
    t_pass := t_pass || (r->>'version' = 'v1' and r->'fields' = public.vsat__profile_fields(app));
    delete from public.vsat_profile_runs where application_id = app and status = 'started';

    update public.app_flags set value = 'v2' where key = 'vsat_profile_version';
    r := pg_temp.call_as(adm, format('select public.vsat_profile_start(%L)', app));
    l := pg_temp.labels(r->'fields'); run := (r->>'run_id')::uuid;
    t_name := t_name || text 'A3 v2: start returns version v2 and the v2 fields'; t_det := t_det || (coalesce(r->>'version', left(r::text, 120)) || ' | ' || coalesce(array_length(l, 1), 0));
    t_pass := t_pass || (r->>'version' = 'v2' and 'Scholarship % by the system' = any(l));

    -- B. what v2 sends
    t_name := t_name || text 'B1 v2 leaves out gender, date of birth and the interviewer''s name'; t_det := t_det || array_to_string(l, ' | ');
    t_pass := t_pass || not (l && array['Gender', 'DOB', 'Interviewer Name']);
    t_name := t_name || text 'B2 v2 adds the money: fee, system %, category and range, fee after scholarship, offer days'; t_det := t_det || array_to_string(l, ' | ');
    t_pass := t_pass || (l @> array['Programme fee for this campus (₹, whole programme)', 'Scholarship % by the system',
                                    'Scholarship by the system: case / score / category', 'Fee after the system''s scholarship (₹)',
                                    'Offer stays open for (days after it is sent)']);
    select string_agg(e->>1, ' ; ') into s from jsonb_array_elements(r->'fields') e
     where e->>0 in ('Programme fee for this campus (₹, whole programme)', 'Scholarship % by the system', 'Fee after the system''s scholarship (₹)');
    t_name := t_name || text 'B3 fee after scholarship = fee × (1 − system %)'; t_det := t_det || coalesce(s, '(none)');
    t_pass := t_pass || (select round(f.fee * (1 - f.pct / 100)) = f.after from (select
      (select (e->>1)::numeric from jsonb_array_elements(r->'fields') e where e->>0 = 'Programme fee for this campus (₹, whole programme)') fee,
      (select (e->>1)::numeric from jsonb_array_elements(r->'fields') e where e->>0 = 'Scholarship % by the system') pct,
      (select (e->>1)::numeric from jsonb_array_elements(r->'fields') e where e->>0 = 'Fee after the system''s scholarship (₹)') after) f);
    t_name := t_name || text 'B4 v2 sends the counselling slot and the VSAT score with its maximum'; t_det := t_det || array_to_string(l, ' | ');
    t_pass := t_pass || (l @> array['Counselling slot (IST)', 'VSAT score (marks out of the maximum)']);
    select count(*) into n from jsonb_array_elements(r->'fields') e where e->>1 ~* '(@|\+91|[0-9]{10})';
    t_name := t_name || text 'B5 no email or phone number in what v2 sends'; t_det := t_det || n::text; t_pass := t_pass || (n = 0);

    -- C. saving v2
    r := pg_temp.call_as(adm, format('select public.vsat_profile_save_v2(%L, %L, %L, %L, %L::jsonb)', run, 'zz briefing', 'm', 'v2', '{}'));
    t_name := t_name || text 'C1 a browser user cannot call the v2 save'; t_det := t_det || left(r::text, 120); t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := public.vsat_profile_save_v2(run, '  zz briefing  ', 'zz-model', 'v2', '{"fit":"strong","conversion":"LOW","scholarship":"hold","extra":"x"}');
    pa := (select c.profile_analysis from public.counselling_assignments c where c.application_id = app order by c.created_at desc limit 1);
    t_name := t_name || text 'C2 saved: text trimmed, version v2, only known decision values (LOW is not a value)'; t_det := t_det || (pa - 'generated_at' - 'generated_by')::text;
    t_pass := t_pass || (pa->>'text' = 'zz briefing' and pa->>'version' = 'v2' and pa->'decision' = '{"fit":"strong","scholarship":"hold"}'::jsonb);
    begin
      perform public.vsat_profile_save_v2(run, 'again', 'm', 'v2', '{}');
      t_name := t_name || text 'C3 a run is saved once'; t_det := t_det || text 'saved twice'; t_pass := t_pass || false;
    exception when others then
      t_name := t_name || text 'C3 a run is saved once'; t_det := t_det || sqlerrm; t_pass := t_pass || (sqlerrm = 'RUN_CLOSED');
    end;
    begin
      perform public.vsat_profile_save_v2(gen_random_uuid(), 'x', 'm', 'v3', '{}');
      t_name := t_name || text 'C4 an unknown run or version is refused'; t_det := t_det || text 'went through'; t_pass := t_pass || false;
    exception when others then
      t_name := t_name || text 'C4 an unknown run or version is refused'; t_det := t_det || sqlerrm; t_pass := t_pass || (sqlerrm in ('NO_RUN', 'BAD_VALUE: version'));
    end;

    -- D. security shape
    select string_agg(p.proname || ':' || has_function_privilege('anon', p.oid, 'execute')::text || '/' || has_function_privilege('authenticated', p.oid, 'execute')::text
                      || '/' || p.prosecdef::text || '/' || coalesce(array_to_string(p.proconfig, ','), '-'), ' ; ' order by p.proname) into s
      from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('vsat__profile_fields_v2', 'vsat_profile_save_v2', 'vsat_profile_start');
    t_name := t_name || text 'D1 new functions closed to browsers; start stays signed-in only; all definer + empty search_path'; t_det := t_det || s;
    t_pass := t_pass || (s = 'vsat__profile_fields_v2:false/false/true/search_path="" ; vsat_profile_save_v2:false/false/true/search_path="" ; vsat_profile_start:false/true/true/search_path=""');

    -- E. rollback
    execute rb;
    s := md5(pg_get_functiondef('public.vsat_profile_start(text)'::regprocedure));
    t_name := t_name || text 'E1 the rollback puts vsat_profile_start back exactly (md5 2c492335… before 0228)'; t_det := t_det || s;
    t_pass := t_pass || (s = '2c49233586e5e23926081fc41a104774');
    select count(*) into n from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('vsat__profile_fields_v2', 'vsat_profile_save_v2');
    t_name := t_name || text 'E2 ...drops the two new functions and the switch'; t_det := t_det || (n::text || ' functions | flag ' || coalesce((select value from public.app_flags where key = 'vsat_profile_version'), '(none)'));
    t_pass := t_pass || (n = 0 and not exists (select 1 from public.app_flags where key = 'vsat_profile_version'));
    s := (select string_agg(r2.rolname, ',' order by r2.rolname) from pg_roles r2
           where r2.rolname in ('anon', 'authenticated', 'service_role') and has_function_privilege(r2.oid, 'public.vsat_profile_start(text)', 'execute'));
    t_name := t_name || text 'E3 ...and keeps vsat_profile_start''s rights'; t_det := t_det || s; t_pass := t_pass || (s = 'authenticated,service_role');
    delete from public.vsat_profile_runs where application_id = app and status = 'started';
    r := pg_temp.call_as(adm, format('select public.vsat_profile_start(%L)', app));
    t_name := t_name || text 'E4 after the rollback start works as before (no version key)'; t_det := t_det || left((r - 'fields')::text, 120);
    t_pass := t_pass || (r ? 'run_id' and not (r ? 'version'));
    execute rb;
    t_name := t_name || text 'E5 running the rollback again changes nothing'; t_det := t_det || md5(pg_get_functiondef('public.vsat_profile_start(text)'::regprocedure));
    t_pass := t_pass || (md5(pg_get_functiondef('public.vsat_profile_start(text)'::regprocedure)) = '2c49233586e5e23926081fc41a104774');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 200) as detail from pg_temp.run_vsat_0228_tests();
