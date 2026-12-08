-- Insights → Source split · "school_connect" (Elevate) is in the School Connect bucket (migration 0206) · STAGING ONLY
--
-- How to run: apply 0206 on staging, then paste this whole file into the staging SQL editor (or the Supabase MCP) in ONE call.
-- Returns one row per test: test | pass | detail. Everything is rolled back at the end (ZDONE).
-- Fake data only (ZZTEST names, zzbk* schools, sign-ups in Jan 2094). Refuses to run unless app_flags.environment = 'staging'.

create or replace function pg_temp.ibk_signup(p_tag text, p_primary text, p_signup timestamptz)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid(); v_email text := 'zztest-bk-' || p_tag || '@example.invalid';
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (u, v_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name, utm_primary, utm_source, utm_medium, utm_campaign, created_at)
  values (u, v_email, 'ZZTEST ' || p_tag, p_primary, split_part(p_primary, '/', 1),
          nullif(split_part(p_primary, '/', 2), ''), nullif(split_part(p_primary, '/', 3), ''), p_signup)
  on conflict (id) do update set email = excluded.email, utm_primary = excluded.utm_primary, utm_source = excluded.utm_source,
    utm_medium = excluded.utm_medium, utm_campaign = excluded.utm_campaign, created_at = excluded.created_at;
  return u;
end $$;

create or replace function pg_temp.ibk_call(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then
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

create or replace function pg_temp.run_ibk_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; usr uuid; r jsonb; s text; n int; f oid := 'public.ins__bucket(text, text)'::regprocedure;
  split_sql text := $q$select public.ins_source_split('all', '2094-01-01 00:00+05:30'::timestamptz, '2094-02-01 00:00+05:30'::timestamptz, null)$q$;
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where app_flags.key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    adm := pg_temp.ibk_signup('admin', 'direct', now());
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.ibk_signup('user', 'direct', now());

    -- ════ A. security unchanged ════
    tn := tn || text 'A ins__bucket: SQL, immutable, not SECURITY DEFINER, empty search_path';
    select format('%s/%s/%s/%s', l.lanname, p.provolatile, p.prosecdef, p.proconfig) into s from pg_proc p join pg_language l on l.oid = p.prolang where p.oid = f;
    td := td || s; tp := tp || (s = 'sql/i/f/{"search_path=\"\""}');
    tn := tn || text 'A ins__bucket: authenticated may run it, anon and public may not (as in 0143)';
    td := td || format('auth=%s anon=%s public=%s', has_function_privilege('authenticated', f, 'execute'),
                       has_function_privilege('anon', f, 'execute'), has_function_privilege('public', f, 'execute'));
    tp := tp || (has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute')
                 and not has_function_privilege('public', f, 'execute'));
    r := pg_temp.ibk_call(null, split_sql, true);
    tn := tn || text 'A anon cannot call ins_source_split'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.ibk_call(usr, split_sql);
    tn := tn || text 'A a signed-in non-admin cannot call ins_source_split'; td := td || r::text; tp := tp || (r->>'message' = 'NOT_AUTHORISED');
    tn := tn || text 'A ins__src is not changed (Elevate''s "school connect" still reads as "school_connect")';
    td := td || public.ins__src('School Connect'); tp := tp || (public.ins__src('School Connect') = 'school_connect');

    -- ════ B. the fix ════
    tn := tn || text 'B "school_connect" is now School Connect'; td := td || public.ins__bucket('school_connect', null);
    tp := tp || (public.ins__bucket('school_connect', null) = 'School Connect');
    tn := tn || text 'B "school_connect" with a medium (a school name) is School Connect'; td := td || public.ins__bucket('school_connect', 'zzbk-school');
    tp := tp || (public.ins__bucket('school_connect', 'zzbk-school') = 'School Connect');
    tn := tn || text 'B every spelling Elevate or a person may type lands in School Connect';
    select string_agg(v || '=' || public.ins__bucket(public.ins__src(v), null), ', ') into s
      from unnest(array['school connect', 'School Connect', ' school connect ', 'school-connect', 'schoolconnect', 'SchoolConnect']) v;
    td := td || s;
    tp := tp || (select bool_and(public.ins__bucket(public.ins__src(v), null) = 'School Connect')
                   from unnest(array['school connect', 'School Connect', ' school connect ', 'school-connect', 'schoolconnect', 'SchoolConnect']) v);

    -- ════ C. every other bucket gives the same answer as before (0143) ════
    select count(*), string_agg(format('%s/%s→%s (want %s)', x.src, x.med, public.ins__bucket(x.src, x.med), x.want), '; ')
             filter (where public.ins__bucket(x.src, x.med) is distinct from x.want)
      into n, s
      from (values ('google', null, 'Google'), ('paid', 'Google CPC', 'Google'), ('meta', null, 'Meta'), ('paid', 'fb', 'Meta'),
                   ('paid', null, 'Meta'), ('youtube', null, 'Influencers'), ('instagram', null, 'Influencers'),
                   ('telegram', null, 'Telegram'), ('whatsapp', null, 'WhatsApp'), ('community', null, 'WhatsApp'),
                   ('vedam_website', null, 'Website'), ('organic_search', null, 'Website'), ('organic', null, 'Website'),
                   ('email', null, 'Email'), ('schoolconnect', null, 'School Connect'), ('vsatoffline', null, 'School Connect'),
                   (null, null, 'Direct/Unknown'), ('', null, 'Direct/Unknown'), ('unknown', null, 'Direct/Unknown'),
                   ('direct', null, 'Direct/Unknown'), ('consultant', null, 'Other'), ('education_fair', null, 'Other'),
                   ('schoolconnectx', null, 'Other'), ('school_connectx', null, 'Other'), ('x_school_connect', null, 'Other'),
                   ('school', 'connect', 'Other')) x(src, med, want);
    tn := tn || text 'C all 26 other source / medium cases give the same bucket as before';
    td := td || coalesce(s, n || ' cases, all same'); tp := tp || (s is null and n = 26);

    -- ════ D. the Source split tab, end to end ════
    perform pg_temp.ibk_signup('e1', 'school connect/zzbk-school-a/zzbk-bdm', '2094-01-10 12:00+05:30');  -- Elevate spelling
    perform pg_temp.ibk_signup('e2', 'school connect/zzbk-school-b/zzbk-bdm', '2094-01-11 12:00+05:30');  -- Elevate spelling
    perform pg_temp.ibk_signup('n1', 'schoolconnect/zzbk-school-c/zzbk-bdm',  '2094-01-12 12:00+05:30');  -- hand-made link
    perform pg_temp.ibk_signup('o1', 'consultant/zzbk-agent/zzbk-c',          '2094-01-13 12:00+05:30');  -- a real "Other"
    r := pg_temp.ibk_call(adm, split_sql);
    tn := tn || text 'D Source split: School Connect = 3 (both spellings), Other = 1, total 4';
    s := (select string_agg(x->>'bucket' || '=' || (x->>'registrations'), ', ' order by x->>'bucket') from jsonb_array_elements(r->'rows') x);
    td := td || coalesce(s || ' · total ' || (r->>'total_registrations'), r::text);
    tp := tp || (s = 'Other=1, School Connect=3' and r->>'total_registrations' = '4');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_ibk_tests();
