-- Growth → Season Dashboard · tests for migration 0196 (growth_season_sources) — STAGING ONLY
--
-- How to run: apply 0196 on staging, then paste this whole file into the staging SQL editor or run it through
-- the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names), dated in the year 2090 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.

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

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- leads of one source in a result (null = "No source")
create or replace function pg_temp.src(r jsonb, s text)
returns bigint language sql immutable as $$
  select coalesce((select (e->>'leads')::bigint from jsonb_array_elements(r->'sources') e
                   where (e->>'source') is not distinct from s), 0)
$$;

create or replace function pg_temp.run_season_sources_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; staff uuid; r jsonb; c jsonb; camp uuid; ok boolean; n0 bigint; n1 bigint;
  l uuid[] := '{}'; i int;
  jan jsonb := '{"from":"2090-01-01","to":"2090-01-31"}'::jsonb;
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    adm := pg_temp.mk_user('zztest-src-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    staff := pg_temp.mk_user('zztest-src-staff@vedam.org');   -- @vedam.org but not an admin

    -- ── fake leads (a lead is a profile: lead_manager.lead_id → profiles.id) ──
    for i in 1..10 loop
      l := l || pg_temp.mk_user('zztest-src-l' || i || '@example.invalid');
    end loop;
    delete from public.lead_manager where lead_id = any (l);   -- in case a signup trigger already made empty rows
    -- January 2090 (IST): zzmeta ×3 (one written "  ZZMeta "), zzgoogle ×2, blank ×1, null ×1, an internal email ×1 (left out)
    -- outside: l9 on 1 Feb 00:30 IST (31 Jan in UTC) → not in January; l10 on 1 Jan 00:00 IST (31 Dec in UTC) → in January
    insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, created_at) values
      (l[1],  'ZZTEST A', 'zzs1@example.invalid',  'zzmeta',     '2090-01-05 12:00:00+05:30'),
      (l[2],  'ZZTEST B', 'zzs2@example.invalid',  '  ZZMeta ',  '2090-01-06 12:00:00+05:30'),
      (l[3],  'ZZTEST C', 'zzs3@example.invalid',  'zzgoogle',   '2090-01-07 12:00:00+05:30'),
      (l[4],  'ZZTEST D', 'zzs4@example.invalid',  'zzgoogle',   '2090-01-08 12:00:00+05:30'),
      (l[5],  'ZZTEST E', 'zzs5@example.invalid',  '   ',        '2090-01-09 12:00:00+05:30'),
      (l[6],  'ZZTEST F', 'zzs6@example.invalid',  null,         '2090-01-10 12:00:00+05:30'),
      (l[7],  'ZZTEST G', 'zzs7@vedam.org',        'zzmeta',     '2090-01-11 12:00:00+05:30'),
      (l[8],  'ZZTEST H', 'zzs8@example.invalid',  'zzschool connect', '2090-01-12 12:00:00+05:30'),
      (l[9],  'ZZTEST I', 'zzs9@example.invalid',  'zzmeta',     '2090-02-01 00:30:00+05:30'),
      (l[10], 'ZZTEST J', 'zzs10@example.invalid', 'zzmeta',     '2090-01-01 00:00:00+05:30');
    update public.lead_manager set user_registration_date = created_at where lead_id = any (l);
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZTEST Sources C', '2090-01-01', '2090-01-31') returning id into camp;

    -- ════ A. access ════
    r := pg_temp.call_as(null, pg_temp.rpc('growth_season_sources', jan), true);
    t_name := t_name || text 'A anon cannot call it (no execute)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r->>'message' <> 'FORBIDDEN');
    r := pg_temp.call_as(staff, pg_temp.rpc('growth_season_sources', jan));
    t_name := t_name || text 'A a @vedam.org login that is not an admin is refused'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(l[1], pg_temp.rpc('growth_season_sources', jan));
    t_name := t_name || text 'A a signed-in non-admin is refused'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    ok := not has_function_privilege('anon', 'public.growth_season_sources(jsonb)', 'execute')
          and has_function_privilege('authenticated', 'public.growth_season_sources(jsonb)', 'execute')
          and not exists (select 1 from information_schema.routine_privileges
                          where routine_schema = 'public' and routine_name = 'growth_season_sources' and grantee = 'PUBLIC');
    t_name := t_name || text 'A grants: anon no, PUBLIC no, authenticated yes'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    select p.prosecdef and p.provolatile = 's' and coalesce(array_to_string(p.proconfig, ','), '') = 'search_path=""'
      into ok from pg_proc p where p.oid = 'public.growth_season_sources(jsonb)'::regprocedure;
    t_name := t_name || text 'A security definer, stable, search_path empty'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ D. the numbers (January 2090) ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', jan));
    c := pg_temp.call_as(adm, pg_temp.rpc('growth_season_counts', jan));
    t_name := t_name || text 'D total = 8 and equals the Total Leads card'; t_det := t_det || (coalesce(r->>'total', r::text) || ' / card ' || coalesce(c->>'leads', c::text));
    t_pass := t_pass || ((r->>'total')::bigint = 8 and (r->>'total')::bigint = (c->>'leads')::bigint);
    t_name := t_name || text 'D the sources add up to the total'; t_det := t_det || (r->'sources')::text;
    t_pass := t_pass || ((select sum((e->>'leads')::bigint) from jsonb_array_elements(r->'sources') e) + (r#>>'{rest,leads}')::bigint = (r->>'total')::bigint);
    t_name := t_name || text 'D "zzmeta" and "  ZZMeta " are one source (3); the internal @vedam.org lead and the Feb lead are left out';
    t_det := t_det || pg_temp.src(r, 'zzmeta')::text; t_pass := t_pass || (pg_temp.src(r, 'zzmeta') = 3);
    t_name := t_name || text 'D zzgoogle = 2, "zzschool connect" = 1 (spaces inside a name are kept)';
    t_det := t_det || (pg_temp.src(r, 'zzgoogle') || '/' || pg_temp.src(r, 'zzschool connect'));
    t_pass := t_pass || (pg_temp.src(r, 'zzgoogle') = 2 and pg_temp.src(r, 'zzschool connect') = 1);
    t_name := t_name || text 'D blank and missing sources are one "No source" (null) = 2';
    t_det := t_det || pg_temp.src(r, null)::text; t_pass := t_pass || (pg_temp.src(r, null) = 2);
    t_name := t_name || text 'D largest first; equal counts by name; No source after named ones with the same count';
    t_det := t_det || (r->'sources')::text;
    t_pass := t_pass || ((r#>>'{sources,0,source}') = 'zzmeta' and (r#>>'{sources,1,source}') = 'zzgoogle' and (r#>'{sources,2,source}') = 'null'::jsonb
                     and (r#>>'{sources,3,source}') = 'zzschool connect');
    t_name := t_name || text 'D rest is empty when everything fits'; t_det := t_det || (r->'rest')::text;
    t_pass := t_pass || ((r#>>'{rest,sources}')::int = 0 and (r#>>'{rest,leads}')::bigint = 0);
    t_name := t_name || text 'D window echoed like the cards (from, to, not locked)'; t_det := t_det || ((r->>'from') || '..' || (r->>'to') || ' ' || (r->>'locked'));
    t_pass := t_pass || (r->>'from' = '2090-01-01' and r->>'to' = '2090-01-31' and r->>'locked' = 'false');
    t_name := t_name || text 'D no names, emails or ids in the answer'; t_det := t_det || length(r::text)::text;
    t_pass := t_pass || (position('@' in r::text) = 0 and position('ZZTEST' in r::text) = 0
                     and r::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}');

    -- ════ C. campaign window ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', jsonb_build_object('campaign_id', camp)));
    c := pg_temp.call_as(adm, pg_temp.rpc('growth_season_counts', jsonb_build_object('campaign_id', camp)));
    t_name := t_name || text 'C a campaign locks the window, total = its card'; t_det := t_det || (coalesce(r->>'total', r::text) || ' / ' || coalesce(c->>'leads', c::text));
    t_pass := t_pass || ((r->>'total')::bigint = (c->>'leads')::bigint and r->>'locked' = 'true' and r->>'campaign' = 'ZZTEST Sources C');

    -- ════ I. input checks (same rules as the cards) ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', jan || '{"hack":1}'));
    t_name := t_name || text 'I unknown keys are refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: hack');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', '{"to":"2090-01-31"}'));
    t_name := t_name || text 'I missing From is REQUIRED'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'REQUIRED: from');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', '{"from":"2090-02-01","to":"2090-01-01"}'));
    t_name := t_name || text 'I From after To is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: to');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', '{"from":"2090-13-01","to":"2090-01-01"}'));
    t_name := t_name || text 'I an impossible date is BAD_VALUE'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: from');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', jsonb_build_object('campaign_id', camp, 'from', '2090-01-01')));
    t_name := t_name || text 'I a campaign together with dates is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: from');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', '{"campaign_id":"not-a-uuid"}'));
    t_name := t_name || text 'I a malformed campaign id is BAD_VALUE'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: campaign_id');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', jsonb_build_object('campaign_id', gen_random_uuid())));
    t_name := t_name || text 'I an unknown campaign is NOT_FOUND'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'NOT_FOUND');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', '{"from":"2090-01-01'' or 1=1 --","to":"2090-01-31"}'));
    t_name := t_name || text 'I SQL in a date is just a bad date'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: from');

    -- ════ R. reading writes nothing ════
    select count(*) into n0 from public.lead_manager where registered_email like 'zzs%';
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', jan));
    select count(*) into n1 from public.lead_manager where registered_email like 'zzs%';
    t_name := t_name || text 'R calling it changes no data'; t_det := t_det || (n0 || ' -> ' || n1); t_pass := t_pass || (n0 = n1 and n0 = 10);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(t_name, t_pass, t_det);
end $$;

select * from pg_temp.run_season_sources_tests();
