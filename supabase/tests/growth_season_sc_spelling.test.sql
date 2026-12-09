-- Growth → Season Dashboard · tests for migration 0207 ("schoolconnect" = "school connect") — STAGING ONLY
--
-- How to run: apply 0207 on staging, then paste this whole file into the staging SQL editor or run it through
-- the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names), dated February 2091 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
--
-- February 2091 data (lead utm_source → what the Season Dashboard should read):
--   s1  'school connect'                      → school connect   not paid
--   s2  'schoolconnect'                       → school connect   paid by the student, no application
--   s3  ' SchoolConnect ' (case + spaces)     → school connect   not paid
--   s4  'schoolconnectx' (NOT the same)       → schoolconnectx   paid by the student; application 'SchoolConnect', enrolled
--   s5  'zzmeta'                              → zzmeta           paid by Elevate (provider 'partner') → school connect (0201)
--   s6  no source                             → No source        not paid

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

-- one number of one source in a growth_season_sources / growth_season_source_paid result (null source = No source)
create or replace function pg_temp.val(r jsonb, s text, f text)
returns bigint language sql immutable as $$
  select coalesce((select (e->>f)::bigint from jsonb_array_elements(r->'sources') e
                   where (e->>'source') is not distinct from s), 0)
$$;

-- how many rows of a result carry this source
create or replace function pg_temp.nrows(r jsonb, s text)
returns int language sql immutable as $$
  select count(*)::int from jsonb_array_elements(r->'sources') e where (e->>'source') is not distinct from s
$$;

-- one column of one lead's row in a growth_season_drill result
create or replace function pg_temp.cell(r jsonb, p_lead uuid, p_col text)
returns text language sql immutable as $$
  select e->>p_col from jsonb_array_elements(r->'rows') e where e->>'lead_id' = p_lead::text
$$;

create or replace function pg_temp.run_season_sc_spelling_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; staff uuid; r jsonb; q jsonb; c jsonb; d jsonb; ok boolean; n0 bigint; n1 bigint; bad text;
  s uuid[] := '{}'; i int;
  feb jsonb := '{"from":"2091-02-01","to":"2091-02-28"}'::jsonb;
  jun jsonb := '{"from":"2091-06-01","to":"2091-06-30"}'::jsonb;   -- a window with nothing in it
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.mk_user('zztest-scs-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    staff := pg_temp.mk_user('zztest-scs-staff@vedam.org');   -- @vedam.org but not an admin

    for i in 1..6 loop
      s := s || pg_temp.mk_user('zztest-scs-' || i || '@example.invalid');
    end loop;
    delete from public.lead_manager where lead_id = any (s);
    insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, utm_medium, utm_campaign, created_at) values
      (s[1], 'ZZTEST S1', 'zzscs1@example.invalid', 'school connect',  'zzsc', 'zzsc_a', '2091-02-03 12:00:00+05:30'),
      (s[2], 'ZZTEST S2', 'zzscs2@example.invalid', 'schoolconnect',   'zzwa', 'zzsc_b', '2091-02-04 12:00:00+05:30'),
      (s[3], 'ZZTEST S3', 'zzscs3@example.invalid', ' SchoolConnect ', null,   null,     '2091-02-05 12:00:00+05:30'),
      (s[4], 'ZZTEST S4', 'zzscs4@example.invalid', 'schoolconnectx',  null,   null,     '2091-02-06 12:00:00+05:30'),
      (s[5], 'ZZTEST S5', 'zzscs5@example.invalid', 'zzmeta',          null,   null,     '2091-02-07 12:00:00+05:30'),
      (s[6], 'ZZTEST S6', 'zzscs6@example.invalid', null,              null,   null,     '2091-02-08 12:00:00+05:30');
    update public.lead_manager set user_registration_date = created_at where lead_id = any (s);
    insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, created_at,
                                            primary_utm_source, primary_utm_medium, primary_utm_campaign, enrollment_stage, enrollment_paid_at)
    values ('ZZSCS-4', s[4], 'ZZSCS-4', 'ZZTEST S4', 'zzscs4@example.invalid', '2091-02-06 13:00:00+05:30',
            'SchoolConnect', 'zzapp_m', 'zzapp_c', 'approved', '2091-02-25 12:00:00+05:30');
    insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency) values
      (s[2], '2091-02-14 12:00:00+05:30', 'ZZSCS-2', 'simulated', 'ZZSCS-2', 500, 'INR'),
      (s[4], '2091-02-15 12:00:00+05:30', 'ZZSCS-4', 'simulated', 'ZZSCS-4', 500, 'INR'),
      (s[5], '2091-02-16 12:00:00+05:30', 'ZZSCS-5', 'partner',   'ZZSCS-5', 250, 'INR');

    -- ════ A. access and function settings (must be unchanged by 0207) ════
    r := pg_temp.call_as(null, pg_temp.rpc('growth_season_sources', feb), true);
    t_name := t_name || text 'A anon cannot call growth_season_sources (42501)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r->>'message' <> 'FORBIDDEN');
    r := pg_temp.call_as(null, pg_temp.rpc('growth_season_source_paid', feb), true);
    t_name := t_name || text 'A anon cannot call growth_season_source_paid (42501)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r->>'message' <> 'FORBIDDEN');
    r := pg_temp.call_as(staff, pg_temp.rpc('growth_season_sources', feb));
    q := pg_temp.call_as(staff, pg_temp.rpc('growth_season_source_paid', feb));
    t_name := t_name || text 'A a @vedam.org login that is not an admin is FORBIDDEN (donut and paid)'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'message' = 'FORBIDDEN' and q->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(s[2], pg_temp.rpc('growth_season_drill', feb || '{"kind":"leads"}'));
    t_name := t_name || text 'A a signed-in non-admin cannot open the Leads list (FORBIDDEN)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    ok := not has_function_privilege('anon', 'public.growth_season_sources(jsonb)', 'execute')
          and has_function_privilege('authenticated', 'public.growth_season_sources(jsonb)', 'execute')
          and not has_function_privilege('anon', 'public.growth_season_source_paid(jsonb)', 'execute')
          and has_function_privilege('authenticated', 'public.growth_season_source_paid(jsonb)', 'execute')
          and not has_function_privilege('anon', 'public.growth__season_rows(text, date, date, date)', 'execute')
          and not has_function_privilege('authenticated', 'public.growth__season_rows(text, date, date, date)', 'execute')
          and not exists (select 1 from information_schema.routine_privileges
                          where routine_schema = 'public'
                            and routine_name in ('growth_season_sources', 'growth_season_source_paid', 'growth__season_rows')
                            and grantee = 'PUBLIC');
    t_name := t_name || text 'A grants: donut + paid = authenticated only; season_rows = no browser role'; t_det := t_det || ok::text;
    t_pass := t_pass || ok;
    select bool_and(p2.prosecdef and coalesce(array_to_string(p2.proconfig, ','), '') = 'search_path=""') into ok
      from pg_proc p2 where p2.oid in ('public.growth_season_sources(jsonb)'::regprocedure,
                                       'public.growth_season_source_paid(jsonb)'::regprocedure,
                                       'public.growth__season_rows(text, date, date, date)'::regprocedure);
    t_name := t_name || text 'A all three: security definer, search_path empty'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ U. functions 0207 must NOT touch (md5 on staging and production on 8 Dec 2026, before 0207) ════
    select string_agg(x.f, ', ') into bad from (values
      ('growth_season_counts(jsonb)',                '4b991fe9268266db27f41ce9a3d7ac2a'),
      ('growth_season_drill(jsonb)',                 '7c72cf65ffac77000e4a91164dadbebc'),
      ('growth__season_cols(text)',                  '8df080bfc8388444ce68bbc77d7a21d0'),
      ('growth__season_ids(text, date, date, date)', '7545d919a771fa3632e73324c1040b98')) x(f, m)
     where md5(pg_get_functiondef(('public.' || x.f)::regprocedure)) <> x.m;
    t_name := t_name || text 'U counts, drill, columns and season_ids are byte-for-byte unchanged'; t_det := t_det || coalesce(bad, 'none changed');
    t_pass := t_pass || (bad is null);

    -- ════ D. the Leads donut ════
    d := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', feb));
    c := pg_temp.call_as(adm, pg_temp.rpc('growth_season_counts', feb));
    t_name := t_name || text 'D school connect is ONE row with 3 leads (s1 + s2 + s3, all three spellings)';
    t_det := t_det || (d->'sources')::text;
    t_pass := t_pass || (pg_temp.nrows(d, 'school connect') = 1 and pg_temp.val(d, 'school connect', 'leads') = 3);
    t_name := t_name || text 'D no "schoolconnect" row is left';
    t_det := t_det || pg_temp.nrows(d, 'schoolconnect')::text; t_pass := t_pass || (pg_temp.nrows(d, 'schoolconnect') = 0);
    t_name := t_name || text 'D "schoolconnectx" is NOT merged (exact match only)';
    t_det := t_det || pg_temp.val(d, 'schoolconnectx', 'leads')::text;
    t_pass := t_pass || (pg_temp.val(d, 'schoolconnectx', 'leads') = 1 and pg_temp.val(d, 'school connect', 'leads') = 3);
    t_name := t_name || text 'D other sources unchanged: zzmeta 1, No source 1';
    t_det := t_det || (pg_temp.val(d, 'zzmeta', 'leads') || ' / ' || pg_temp.val(d, null, 'leads'));
    t_pass := t_pass || (pg_temp.val(d, 'zzmeta', 'leads') = 1 and pg_temp.val(d, null, 'leads') = 1);
    t_name := t_name || text 'D donut total = Total Leads card = sum of rows (6)';
    t_det := t_det || (coalesce(c->>'leads', c::text) || ' / ' || coalesce(d->>'total', d::text) || ' / '
                       || coalesce((select sum((e->>'leads')::bigint) from jsonb_array_elements(d->'sources') e)::text, '∅'));
    t_pass := t_pass || ((c->>'leads')::bigint = 6 and (d->>'total')::bigint = 6
                     and (select sum((e->>'leads')::bigint) from jsonb_array_elements(d->'sources') e) = 6);

    -- ════ P. the Paid donut ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', feb));
    t_name := t_name || text 'P school connect: 3 leads, 3 paid (s2 spelling, s4 application spelling, s5 Elevate paid)';
    t_det := t_det || (pg_temp.val(r, 'school connect', 'leads') || '/' || pg_temp.val(r, 'school connect', 'paid'));
    t_pass := t_pass || (pg_temp.nrows(r, 'school connect') = 1
                     and pg_temp.val(r, 'school connect', 'leads') = 3 and pg_temp.val(r, 'school connect', 'paid') = 3);
    t_name := t_name || text 'P no "schoolconnect" row; schoolconnectx 1 lead / 0 paid; zzmeta 1 / 0';
    t_det := t_det || (pg_temp.nrows(r, 'schoolconnect') || ' · ' || pg_temp.val(r, 'schoolconnectx', 'leads') || '/'
                       || pg_temp.val(r, 'schoolconnectx', 'paid') || ' · ' || pg_temp.val(r, 'zzmeta', 'leads') || '/' || pg_temp.val(r, 'zzmeta', 'paid'));
    t_pass := t_pass || (pg_temp.nrows(r, 'schoolconnect') = 0
                     and pg_temp.val(r, 'schoolconnectx', 'leads') = 1 and pg_temp.val(r, 'schoolconnectx', 'paid') = 0
                     and pg_temp.val(r, 'zzmeta', 'leads') = 1 and pg_temp.val(r, 'zzmeta', 'paid') = 0);
    t_name := t_name || text 'P Paid card = 3 = all paid rows together = total_paid';
    t_det := t_det || (coalesce(c->>'paid', c::text) || ' / ' || coalesce(r->>'total_paid', r::text));
    t_pass := t_pass || ((c->>'paid')::bigint = 3 and (r->>'total_paid')::bigint = 3
                     and (select sum((e->>'paid')::bigint) from jsonb_array_elements(r->'sources') e) = 3);
    t_name := t_name || text 'P paid leads per source = the Leads donut (6 leads, same split)';
    t_det := t_det || coalesce(r->>'total_leads', r::text);
    t_pass := t_pass || ((r->>'total_leads')::bigint = 6
                     and not exists (select 1 from jsonb_array_elements(d->'sources') e
                                      where pg_temp.val(r, e->>'source', 'leads') <> (e->>'leads')::bigint));
    t_name := t_name || text 'P paid_source_differs = 2 (s4 schoolconnectx vs school connect, s5 zzmeta vs Elevate); s2 spelling alone is not counted';
    t_det := t_det || coalesce(r->>'paid_source_differs', r::text);
    t_pass := t_pass || ((r->>'paid_source_differs')::int = 2);
    t_name := t_name || text 'P no names, emails or ids in either answer'; t_det := t_det || (length(r::text) || '/' || length(d::text));
    t_pass := t_pass || (position('@' in r::text || d::text) = 0 and position('ZZTEST' in r::text || d::text) = 0
                     and (r::text || d::text) !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}');

    -- ════ L. the lists agree with the donuts (what a click opens) ════
    q := pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', feb || '{"kind":"leads","page_size":100}'));
    t_name := t_name || text 'L Leads list: s1, s2, s3 campaign_source = school connect';
    t_det := t_det || (coalesce(pg_temp.cell(q, s[1], 'campaign_source'), '∅') || ' / ' || coalesce(pg_temp.cell(q, s[2], 'campaign_source'), '∅')
                       || ' / ' || coalesce(pg_temp.cell(q, s[3], 'campaign_source'), '∅'));
    t_pass := t_pass || (pg_temp.cell(q, s[1], 'campaign_source') = 'school connect' and pg_temp.cell(q, s[2], 'campaign_source') = 'school connect'
                     and pg_temp.cell(q, s[3], 'campaign_source') = 'school connect');
    t_name := t_name || text 'L Leads list: other sources keep their stored text (schoolconnectx, zzmeta, empty)';
    t_det := t_det || (coalesce(pg_temp.cell(q, s[4], 'campaign_source'), '∅') || ' / ' || coalesce(pg_temp.cell(q, s[5], 'campaign_source'), '∅')
                       || ' / ' || coalesce(pg_temp.cell(q, s[6], 'campaign_source'), '∅'));
    t_pass := t_pass || (pg_temp.cell(q, s[4], 'campaign_source') = 'schoolconnectx' and pg_temp.cell(q, s[5], 'campaign_source') = 'zzmeta'
                     and pg_temp.cell(q, s[6], 'campaign_source') is null);
    t_name := t_name || text 'L Leads list: medium and campaign are unchanged (s2 zzwa / zzsc_b)';
    t_det := t_det || (coalesce(pg_temp.cell(q, s[2], 'campaign_medium'), '∅') || ' / ' || coalesce(pg_temp.cell(q, s[2], 'campaign_name'), '∅'));
    t_pass := t_pass || (pg_temp.cell(q, s[2], 'campaign_medium') = 'zzwa' and pg_temp.cell(q, s[2], 'campaign_name') = 'zzsc_b');
    select string_agg(e->>'source' || ' slice ' || (e->>'leads') || ' list ' || coalesce(x->>'total', x::text), '; ') into bad
      from jsonb_array_elements(d->'sources') e
      cross join lateral (select pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill',
                            feb || jsonb_build_object('kind', 'leads', 'filters', jsonb_build_object('campaign_source', e->>'source'))))) q2(x)
     where e->>'source' is not null and (x->>'total')::bigint is distinct from (e->>'leads')::bigint;
    t_name := t_name || text 'L every Leads donut row = the Leads list filtered to that source (School Connect opens all 3)';
    t_det := t_det || coalesce(bad, 'all match'); t_pass := t_pass || (bad is null);

    q := pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', feb || '{"kind":"paid","page_size":100}'));
    t_name := t_name || text 'L Paid list: s2, s4, s5 campaign_source = school connect (spelling, application spelling, Elevate)';
    t_det := t_det || (coalesce(pg_temp.cell(q, s[2], 'campaign_source'), '∅') || ' / ' || coalesce(pg_temp.cell(q, s[4], 'campaign_source'), '∅')
                       || ' / ' || coalesce(pg_temp.cell(q, s[5], 'campaign_source'), '∅'));
    t_pass := t_pass || (pg_temp.cell(q, s[2], 'campaign_source') = 'school connect' and pg_temp.cell(q, s[4], 'campaign_source') = 'school connect'
                     and pg_temp.cell(q, s[5], 'campaign_source') = 'school connect');
    select string_agg(e->>'source' || ' paid ' || (e->>'paid') || ' list ' || coalesce(x->>'total', x::text), '; ') into bad
      from jsonb_array_elements(r->'sources') e
      cross join lateral (select pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill',
                            feb || jsonb_build_object('kind', 'paid', 'filters', jsonb_build_object('campaign_source', e->>'source'))))) q2(x)
     where (e->>'paid')::bigint > 0 and e->>'source' is not null and (x->>'total')::bigint is distinct from (e->>'paid')::bigint;
    t_name := t_name || text 'L every Paid donut slice = the Paid list filtered to that source';
    t_det := t_det || coalesce(bad, 'all match'); t_pass := t_pass || (bad is null);
    q := pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', feb || '{"kind":"enrolled","page_size":100}'));
    t_name := t_name || text 'L Enrolments list: s4 (application "SchoolConnect") shows school connect';
    t_det := t_det || coalesce(pg_temp.cell(q, s[4], 'campaign_source'), q::text);
    t_pass := t_pass || (pg_temp.cell(q, s[4], 'campaign_source') = 'school connect');

    -- ════ E. empty window ════
    d := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', jun));
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', jun));
    t_name := t_name || text 'E a window with no leads: donut total 0 and no rows; paid totals 0'; t_det := t_det || (d::text || ' / ' || r::text);
    t_pass := t_pass || ((d->>'total')::bigint = 0 and jsonb_array_length(d->'sources') = 0
                     and (r->>'total_leads')::bigint = 0 and (r->>'total_paid')::bigint = 0 and jsonb_array_length(r->'sources') = 0);

    -- ════ I. input checks still in force ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', feb || '{"hack":1}'));
    q := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', feb || '{"hack":1}'));
    t_name := t_name || text 'I unknown keys are refused (donut and paid)'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: hack' and q->>'message' = 'UNKNOWN_KEY: hack');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', '{"from":"2091-02-01'' or 1=1 --","to":"2091-02-28"}'));
    t_name := t_name || text 'I SQL in a date is just a bad date'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: from');

    -- ════ R. reading writes nothing ════
    select count(*) into n0 from public.vsat_payments where payment_ref like 'ZZSCS-%';
    select count(*) into n1 from public.lead_manager where registered_email like 'zzscs%';
    perform pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', feb));
    perform pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', feb));
    perform pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', feb || '{"kind":"leads"}'));
    t_name := t_name || text 'R calling them changes no data (stored spellings stay as they are)';
    t_det := t_det || (n0 || '/' || n1 || ' · s2 stored: ' || coalesce((select utm_source from public.lead_manager where lead_id = s[2]), '∅'));
    t_pass := t_pass || (n0 = 3 and n1 = 6
                     and n0 = (select count(*) from public.vsat_payments where payment_ref like 'ZZSCS-%')
                     and n1 = (select count(*) from public.lead_manager where registered_email like 'zzscs%')
                     and (select utm_source from public.lead_manager where lead_id = s[2]) = 'schoolconnect');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(t_name, t_pass, t_det);
end $$;

select * from pg_temp.run_season_sc_spelling_tests();
