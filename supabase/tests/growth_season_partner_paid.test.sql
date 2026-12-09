-- Growth → Season Dashboard · tests for migration 0201 (Elevate-paid = School Connect) — STAGING ONLY
--
-- How to run: apply 0201 on staging, then paste this whole file into the staging SQL editor or run it through
-- the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names), dated in the year 2090 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
--
-- January 2090 data:
--   p1  lead zzwhatsapp, application zzwhatsapp, fee paid by Elevate (provider 'partner'), also enrolled
--   p2  lead 'school connect', no application, fee paid by Elevate
--   p3  lead zzmeta, application zzgoogle, fee paid by the student (cashfree)        → stays zzgoogle
--   p4  lead zzmeta, no application, fee paid by the student (simulated)              → stays zzmeta
--   p5  lead 'school connect', not paid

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

-- one number ('leads' or 'paid') of one source in a growth_season_source_paid result
create or replace function pg_temp.val(r jsonb, s text, f text)
returns bigint language sql immutable as $$
  select coalesce((select (e->>f)::bigint from jsonb_array_elements(r->'sources') e
                   where (e->>'source') is not distinct from s), 0)
$$;

-- one column of one lead's row in a growth_season_drill result
create or replace function pg_temp.cell(r jsonb, p_lead uuid, p_col text)
returns text language sql immutable as $$
  select e->>p_col from jsonb_array_elements(r->'rows') e where e->>'lead_id' = p_lead::text
$$;

create or replace function pg_temp.run_season_partner_paid_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; staff uuid; r jsonb; c jsonb; d jsonb; dl jsonb; de jsonb; ok boolean; n0 bigint; n1 bigint; bad text;
  p uuid[] := '{}'; i int;
  jan jsonb := '{"from":"2090-01-01","to":"2090-01-31"}'::jsonb;
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.mk_user('zztest-pp-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    staff := pg_temp.mk_user('zztest-pp-staff@vedam.org');   -- @vedam.org but not an admin

    for i in 1..5 loop
      p := p || pg_temp.mk_user('zztest-pp-' || i || '@example.invalid');
    end loop;
    delete from public.lead_manager where lead_id = any (p);
    insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, utm_medium, utm_campaign, created_at) values
      (p[1], 'ZZTEST P1', 'zzpp1@example.invalid', 'zzwhatsapp',     'zzwa_ts', 'zz19nov', '2090-01-05 12:00:00+05:30'),
      (p[2], 'ZZTEST P2', 'zzpp2@example.invalid', 'school connect', 'zzschool', 'zzbdm',  '2090-01-06 12:00:00+05:30'),
      (p[3], 'ZZTEST P3', 'zzpp3@example.invalid', 'zzmeta',         null, null,           '2090-01-07 12:00:00+05:30'),
      (p[4], 'ZZTEST P4', 'zzpp4@example.invalid', 'zzmeta',         null, null,           '2090-01-08 12:00:00+05:30'),
      (p[5], 'ZZTEST P5', 'zzpp5@example.invalid', 'school connect', null, null,           '2090-01-09 12:00:00+05:30');
    update public.lead_manager set user_registration_date = created_at where lead_id = any (p);
    insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, created_at,
                                            primary_utm_source, primary_utm_medium, primary_utm_campaign, enrollment_stage, enrollment_paid_at)
    values ('ZZPP-1', p[1], 'ZZPP-1', 'ZZTEST P1', 'zzpp1@example.invalid', '2090-01-05 13:00:00+05:30',
            'zzwhatsapp', 'zzwa_ts', 'zz19nov', 'approved', '2090-01-25 12:00:00+05:30'),
           ('ZZPP-3', p[3], 'ZZPP-3', 'ZZTEST P3', 'zzpp3@example.invalid', '2090-01-07 13:00:00+05:30',
            'zzgoogle', null, null, 'not_initiated', null);
    insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency) values
      (p[1], '2090-01-15 12:00:00+05:30', 'ZZPP-1', 'partner',   'ZZPP-1', 250, 'INR'),
      (p[2], '2090-01-16 12:00:00+05:30', 'ZZPP-2', 'partner',   'ZZPP-2', 250, 'INR'),
      (p[3], '2090-01-17 12:00:00+05:30', 'ZZPP-3', 'cashfree',  'ZZPP-3', 500, 'INR'),
      (p[4], '2090-01-18 12:00:00+05:30', 'ZZPP-4', 'simulated', 'ZZPP-4', 500, 'INR');

    -- ════ A. access and function settings (unchanged by 0201) ════
    r := pg_temp.call_as(null, pg_temp.rpc('growth_season_source_paid', jan), true);
    t_name := t_name || text 'A anon cannot call growth_season_source_paid (42501)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r->>'message' <> 'FORBIDDEN');
    r := pg_temp.call_as(staff, pg_temp.rpc('growth_season_source_paid', jan));
    t_name := t_name || text 'A a @vedam.org login that is not an admin is FORBIDDEN'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(p[1], pg_temp.rpc('growth_season_drill', jan || '{"kind":"paid"}'));
    t_name := t_name || text 'A a signed-in non-admin cannot open the Paid list (FORBIDDEN)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    ok := not has_function_privilege('anon', 'public.growth_season_source_paid(jsonb)', 'execute')
          and has_function_privilege('authenticated', 'public.growth_season_source_paid(jsonb)', 'execute')
          and not has_function_privilege('anon', 'public.growth__season_rows(text, date, date, date)', 'execute')
          and not has_function_privilege('authenticated', 'public.growth__season_rows(text, date, date, date)', 'execute')
          and not exists (select 1 from information_schema.routine_privileges
                          where routine_schema = 'public' and routine_name in ('growth_season_source_paid', 'growth__season_rows')
                            and grantee = 'PUBLIC');
    t_name := t_name || text 'A grants: source_paid = authenticated only; season_rows = no browser role'; t_det := t_det || ok::text;
    t_pass := t_pass || ok;
    select bool_and(p2.prosecdef and coalesce(array_to_string(p2.proconfig, ','), '') = 'search_path=""') into ok
      from pg_proc p2 where p2.oid in ('public.growth_season_source_paid(jsonb)'::regprocedure,
                                       'public.growth__season_rows(text, date, date, date)'::regprocedure);
    t_name := t_name || text 'A both functions: security definer, search_path empty'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ U. functions 0201 must NOT touch (md5 of their definitions on staging before 0201) ════
    -- growth_season_sources: 0207 changed it on purpose ("schoolconnect" = "school connect"), so its md5 is the 0207 one
    -- (was 4ce50fa6e7b0476ca35249cb9556ad6e before 0207). 0201 itself still does not touch it.
    -- 0213 changed it again on purpose (new "Offline" category, helper growth__season_src), so its md5 is the 0213 one
    -- (was 28d8aa28724162acffbe0bde247b3ee7 after 0207).
    select string_agg(x.f, ', ') into bad from (values
      ('growth_season_counts(jsonb)',                '4b991fe9268266db27f41ce9a3d7ac2a'),
      ('growth_season_drill(jsonb)',                 '7c72cf65ffac77000e4a91164dadbebc'),
      ('growth_season_sources(jsonb)',               'e088f6e3aacdbd185f61a58057b78500'),
      ('growth__season_ids(text, date, date, date)', '7545d919a771fa3632e73324c1040b98')) x(f, m)
     where md5(pg_get_functiondef(('public.' || x.f)::regprocedure)) <> x.m;
    t_name := t_name || text 'U counts, drill, donut and season_ids are byte-for-byte unchanged'; t_det := t_det || coalesce(bad, 'none changed');
    t_pass := t_pass || (bad is null);

    -- ════ D. the bars ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', jan));
    c := pg_temp.call_as(adm, pg_temp.rpc('growth_season_counts', jan));
    t_name := t_name || text 'D Paid card = 4 and all bars together = the Paid card';
    t_det := t_det || (coalesce(c->>'paid', c::text) || ' / bars ' || coalesce((select sum((e->>'paid')::bigint) from jsonb_array_elements(r->'sources') e)::text, r::text));
    t_pass := t_pass || ((c->>'paid')::bigint = 4 and (r->>'total_paid')::bigint = 4
                     and (select sum((e->>'paid')::bigint) from jsonb_array_elements(r->'sources') e) = 4);
    t_name := t_name || text 'D school connect: 2 leads (p2, p5), 2 paid (p1 + p2, both paid by Elevate)';
    t_det := t_det || (pg_temp.val(r, 'school connect', 'leads') || '/' || pg_temp.val(r, 'school connect', 'paid'));
    t_pass := t_pass || (pg_temp.val(r, 'school connect', 'leads') = 2 and pg_temp.val(r, 'school connect', 'paid') = 2);
    t_name := t_name || text 'D zzwhatsapp keeps its lead (1) but not p1''s Elevate payment (0 paid)';
    t_det := t_det || (pg_temp.val(r, 'zzwhatsapp', 'leads') || '/' || pg_temp.val(r, 'zzwhatsapp', 'paid'));
    t_pass := t_pass || (pg_temp.val(r, 'zzwhatsapp', 'leads') = 1 and pg_temp.val(r, 'zzwhatsapp', 'paid') = 0);
    t_name := t_name || text 'D a student-paid lead keeps the old rule: zzgoogle 0/1 (application), zzmeta 2/1 (lead)';
    t_det := t_det || (pg_temp.val(r, 'zzgoogle', 'leads') || '/' || pg_temp.val(r, 'zzgoogle', 'paid') || ' · '
                       || pg_temp.val(r, 'zzmeta', 'leads') || '/' || pg_temp.val(r, 'zzmeta', 'paid'));
    t_pass := t_pass || (pg_temp.val(r, 'zzgoogle', 'leads') = 0 and pg_temp.val(r, 'zzgoogle', 'paid') = 1
                     and pg_temp.val(r, 'zzmeta', 'leads') = 2 and pg_temp.val(r, 'zzmeta', 'paid') = 1);
    t_name := t_name || text 'D paid_source_differs = 2 (p1 school connect vs zzwhatsapp lead, p3 zzgoogle vs zzmeta)';
    t_det := t_det || coalesce(r->>'paid_source_differs', r::text);
    t_pass := t_pass || ((r->>'paid_source_differs')::int = 2);
    t_name := t_name || text 'D no names, emails or ids in the answer'; t_det := t_det || length(r::text)::text;
    t_pass := t_pass || (position('@' in r::text) = 0 and position('ZZTEST' in r::text) = 0
                     and r::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}');

    -- ════ L. the Paid list agrees with the bars ════
    d := pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', jan || '{"kind":"paid","page_size":100}'));
    t_name := t_name || text 'L Paid list: p1 campaign_source = school connect (Elevate paid)';
    t_det := t_det || coalesce(pg_temp.cell(d, p[1], 'campaign_source'), d::text);
    t_pass := t_pass || (pg_temp.cell(d, p[1], 'campaign_source') = 'school connect');
    t_name := t_name || text 'L Paid list: p1 campaign_medium / campaign_name are unchanged (from its application)';
    t_det := t_det || (coalesce(pg_temp.cell(d, p[1], 'campaign_medium'), '∅') || ' / ' || coalesce(pg_temp.cell(d, p[1], 'campaign_name'), '∅'));
    t_pass := t_pass || (pg_temp.cell(d, p[1], 'campaign_medium') = 'zzwa_ts' and pg_temp.cell(d, p[1], 'campaign_name') = 'zz19nov');
    t_name := t_name || text 'L Paid list: p3 stays zzgoogle, p4 stays zzmeta (student paid)';
    t_det := t_det || (coalesce(pg_temp.cell(d, p[3], 'campaign_source'), '∅') || ' / ' || coalesce(pg_temp.cell(d, p[4], 'campaign_source'), '∅'));
    t_pass := t_pass || (pg_temp.cell(d, p[3], 'campaign_source') = 'zzgoogle' and pg_temp.cell(d, p[4], 'campaign_source') = 'zzmeta');
    select string_agg(e->>'source' || ' bar ' || (e->>'paid') || ' list ' || coalesce(x->>'total', x::text), '; ') into bad
      from jsonb_array_elements(r->'sources') e
      cross join lateral (select pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill',
                            jan || jsonb_build_object('kind', 'paid', 'filters', jsonb_build_object('campaign_source', e->>'source'))))) q(x)
     where (e->>'paid')::bigint > 0 and e->>'source' is not null
       and (x->>'total')::bigint is distinct from (e->>'paid')::bigint;
    t_name := t_name || text 'L every bar = the Paid list filtered to that source (what a bar click opens)';
    t_det := t_det || coalesce(bad, 'all match'); t_pass := t_pass || (bad is null);

    -- ════ K. other lists keep the old rule ════
    dl := pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', jan || '{"kind":"leads","page_size":100}'));
    t_name := t_name || text 'K Total Leads list: p1 campaign_source stays zzwhatsapp';
    t_det := t_det || coalesce(pg_temp.cell(dl, p[1], 'campaign_source'), dl::text);
    t_pass := t_pass || (pg_temp.cell(dl, p[1], 'campaign_source') = 'zzwhatsapp');
    de := pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', jan || '{"kind":"enrolled","page_size":100}'));
    t_name := t_name || text 'K Enrolments list: p1 campaign_source stays zzwhatsapp (rule is for Paid only)';
    t_det := t_det || coalesce(pg_temp.cell(de, p[1], 'campaign_source'), de::text);
    t_pass := t_pass || (pg_temp.cell(de, p[1], 'campaign_source') = 'zzwhatsapp');
    d := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', jan));
    t_name := t_name || text 'K donut unchanged: school connect 2, zzwhatsapp 1, zzmeta 2 leads';
    t_det := t_det || (d->'sources')::text;
    t_pass := t_pass || ((d->>'total')::bigint = 5
                     and (select (e->>'leads')::bigint from jsonb_array_elements(d->'sources') e where e->>'source' = 'school connect') = 2
                     and (select (e->>'leads')::bigint from jsonb_array_elements(d->'sources') e where e->>'source' = 'zzwhatsapp') = 1
                     and (select (e->>'leads')::bigint from jsonb_array_elements(d->'sources') e where e->>'source' = 'zzmeta') = 2);

    -- ════ I. input checks still in force ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', jan || '{"hack":1}'));
    t_name := t_name || text 'I unknown keys are refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: hack');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', '{"from":"2090-01-01'' or 1=1 --","to":"2090-01-31"}'));
    t_name := t_name || text 'I SQL in a date is just a bad date'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: from');

    -- ════ R. reading writes nothing ════
    select count(*) into n0 from public.vsat_payments where payment_ref like 'ZZPP-%';
    select count(*) into n1 from public.lead_manager where registered_email like 'zzpp%';
    perform pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', jan));
    perform pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', jan || '{"kind":"paid"}'));
    t_name := t_name || text 'R calling them changes no data';
    t_det := t_det || (n0 || '/' || n1);
    t_pass := t_pass || (n0 = 4 and n1 = 5
                     and n0 = (select count(*) from public.vsat_payments where payment_ref like 'ZZPP-%')
                     and n1 = (select count(*) from public.lead_manager where registered_email like 'zzpp%'));

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(t_name, t_pass, t_det);
end $$;

select * from pg_temp.run_season_partner_paid_tests();
