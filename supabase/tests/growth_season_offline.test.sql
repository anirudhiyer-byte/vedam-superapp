-- Growth → Season Dashboard · tests for migration 0213 (new "Offline" category; education fair is Offline) — STAGING ONLY
--
-- How to run: paste this whole file into the staging SQL editor or run it through the Supabase MCP. The last statement
-- returns one row per test: test | pass | detail. Before 0213 the H/D/P/L tests fail (the helper does not exist yet).
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names, phones 90000021xx), dated February 2092 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
--
-- February 2092 data (lead utm_source · payment · Elevate push source → what the Season Dashboard should read):
--   o1  'education_fair'     not paid                                        → lead offline
--   o2  ' Education_Fair '   Elevate-paid, push education_fair (prepaid)     → lead offline,  paid offline
--   o3  'school connect'     Elevate-paid, push school connect (prepaid)     → lead school connect, paid school connect
--   o4  'whatsapp'           Elevate-paid, push education_fair (prepaid)     → lead whatsapp, paid offline
--   o5  'zzmeta'             Elevate-paid, no push row                       → lead zzmeta,   paid school connect (0201 kept)
--   o6  'education_fairx'    not paid                                        → lead education_fairx (exact match only)
--   o7  'schoolconnect'      not paid                                        → lead school connect (0207 kept)
--   o8  'zzweb'              paid by the student, application 'Education_Fair' → lead zzweb, paid offline
--   o9  'zzwa2'              Elevate-paid, push education_fair (not prepaid) then school connect (prepaid) → paid school connect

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

create or replace function pg_temp.push(p_uid uuid, p_n int, p_src text, p_at timestamptz, p_prepaid boolean)
returns void language sql as $$
  insert into public.partner_leads (partner, external_id, name, email, phone, utm_source, utm_medium, utm_campaign,
                                    prepaid, prepaid_amount, status, claimed_by, claimed_at, created_at)
  values ('elevate', 'ZZ0213-' || p_n, 'ZZTEST push ' || p_n, 'zz0213-' || p_n || '@example.invalid', '90000021' || lpad(p_n::text, 2, '0'),
          p_src, 'zzschool', 'zzbdm', p_prepaid, case when p_prepaid then 250 end, 'claimed', p_uid, p_at, p_at);
$$;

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

create or replace function pg_temp.nrows(r jsonb, s text)
returns int language sql immutable as $$
  select count(*)::int from jsonb_array_elements(r->'sources') e where (e->>'source') is not distinct from s
$$;

-- one column of one lead's row in a growth_season_drill result
create or replace function pg_temp.cell(r jsonb, p_lead uuid, p_col text)
returns text language sql immutable as $$
  select e->>p_col from jsonb_array_elements(r->'rows') e where e->>'lead_id' = p_lead::text
$$;

create or replace function pg_temp.run_season_offline_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; r jsonb; q jsonb; c jsonb; d jsonb; ok boolean; n0 bigint; n1 bigint; bad text;
  o uuid[] := '{}'; i int;
  win jsonb := '{"from":"2092-02-01","to":"2092-02-28"}'::jsonb;
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.mk_user('zztest-0213-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');

    for i in 1..9 loop
      o := o || pg_temp.mk_user('zztest-0213-' || i || '@example.invalid');
    end loop;
    delete from public.lead_manager where lead_id = any (o);
    insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, created_at) values
      (o[1], 'ZZTEST O1', 'zz0213o1@example.invalid', 'education_fair',   '2092-02-03 12:00:00+05:30'),
      (o[2], 'ZZTEST O2', 'zz0213o2@example.invalid', ' Education_Fair ', '2092-02-04 12:00:00+05:30'),
      (o[3], 'ZZTEST O3', 'zz0213o3@example.invalid', 'school connect',   '2092-02-05 12:00:00+05:30'),
      (o[4], 'ZZTEST O4', 'zz0213o4@example.invalid', 'whatsapp',         '2092-02-06 12:00:00+05:30'),
      (o[5], 'ZZTEST O5', 'zz0213o5@example.invalid', 'zzmeta',           '2092-02-07 12:00:00+05:30'),
      (o[6], 'ZZTEST O6', 'zz0213o6@example.invalid', 'education_fairx',  '2092-02-08 12:00:00+05:30'),
      (o[7], 'ZZTEST O7', 'zz0213o7@example.invalid', 'schoolconnect',    '2092-02-09 12:00:00+05:30'),
      (o[8], 'ZZTEST O8', 'zz0213o8@example.invalid', 'zzweb',            '2092-02-10 12:00:00+05:30'),
      (o[9], 'ZZTEST O9', 'zz0213o9@example.invalid', 'zzwa2',            '2092-02-11 12:00:00+05:30');
    update public.lead_manager set user_registration_date = created_at where lead_id = any (o);
    insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, created_at,
                                            primary_utm_source, primary_utm_medium, primary_utm_campaign)
    values ('ZZ0213-8', o[8], 'ZZ0213-8', 'ZZTEST O8', 'zz0213o8@example.invalid', '2092-02-10 13:00:00+05:30',
            'Education_Fair', 'zzfair', 'zzbdm');
    perform pg_temp.push(o[2], 2,  'education_fair', '2092-02-04 13:00+05:30', true);
    perform pg_temp.push(o[3], 3,  'school connect', '2092-02-05 13:00+05:30', true);
    perform pg_temp.push(o[4], 4,  'education_fair', '2092-02-06 13:00+05:30', true);
    perform pg_temp.push(o[9], 91, 'education_fair', '2092-02-11 13:00+05:30', false);
    perform pg_temp.push(o[9], 92, 'school connect', '2092-02-01 13:00+05:30', true);   -- older, but the prepaid one wins
    insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency) values
      (o[2], '2092-02-14 12:00:00+05:30', 'ZZ0213-2', 'partner',   'ZZ0213-2', 250, 'INR'),
      (o[3], '2092-02-15 12:00:00+05:30', 'ZZ0213-3', 'partner',   'ZZ0213-3', 250, 'INR'),
      (o[4], '2092-02-16 12:00:00+05:30', 'ZZ0213-4', 'partner',   'ZZ0213-4', 250, 'INR'),
      (o[5], '2092-02-17 12:00:00+05:30', 'ZZ0213-5', 'partner',   'ZZ0213-5', 250, 'INR'),
      (o[8], '2092-02-18 12:00:00+05:30', 'ZZ0213-8', 'simulated', 'ZZ0213-8', 500, 'INR'),
      (o[9], '2092-02-19 12:00:00+05:30', 'ZZ0213-9', 'partner',   'ZZ0213-9', 250, 'INR');

    -- ════ H. the helper growth__season_src ════
    select bool_and(public.growth__season_src(x.i) is not distinct from x.o) into ok from (values
      ('education_fair', 'offline'), (' Education_Fair ', 'offline'), ('schoolconnect', 'school connect'),
      (' SchoolConnect ', 'school connect'), ('education_fairx', 'education_fairx'), ('Vedam_Website', 'Vedam_Website'),
      ('school connect', 'school connect'), (null, null)) x(i, o);
    t_name := t_name || text 'H growth__season_src: education_fair → offline, schoolconnect → school connect, others unchanged';
    t_det := t_det || coalesce(ok::text, 'null'); t_pass := t_pass || coalesce(ok, false);
    select p.provolatile = 'i' and coalesce(array_to_string(p.proconfig, ','), '') = 'search_path=""'
       and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('authenticated', p.oid, 'execute')
       and not has_function_privilege('public', p.oid, 'execute')
      into ok from pg_proc p where p.oid = 'public.growth__season_src(text)'::regprocedure;
    t_name := t_name || text 'H the helper is immutable, search_path empty, no browser role can call it';
    t_det := t_det || coalesce(ok::text, 'null'); t_pass := t_pass || coalesce(ok, false);

    -- ════ A. access (unchanged by 0213) ════
    r := pg_temp.call_as(null, pg_temp.rpc('growth_season_sources', win), true);
    q := pg_temp.call_as(o[1], pg_temp.rpc('growth_season_source_paid', win));
    t_name := t_name || text 'A anon gets 42501; a signed-in non-admin is FORBIDDEN'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and q->>'message' = 'FORBIDDEN');
    ok := has_function_privilege('authenticated', 'public.growth_season_sources(jsonb)', 'execute')
      and has_function_privilege('authenticated', 'public.growth_season_source_paid(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_season_sources(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_season_source_paid(jsonb)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__season_rows(text, date, date, date)', 'execute');
    select ok and bool_and(p2.prosecdef and coalesce(array_to_string(p2.proconfig, ','), '') = 'search_path=""') into ok
      from pg_proc p2 where p2.oid in ('public.growth_season_sources(jsonb)'::regprocedure,
                                       'public.growth_season_source_paid(jsonb)'::regprocedure,
                                       'public.growth__season_rows(text, date, date, date)'::regprocedure);
    t_name := t_name || text 'A grants and security definer / empty search_path unchanged on all three'; t_det := t_det || ok::text;
    t_pass := t_pass || ok;

    -- ════ U. functions 0213 must NOT touch (md5 on staging and production, 9 Dec 2026) ════
    select string_agg(x.f, ', ') into bad from (values
      ('growth_season_counts(jsonb)',                '4b991fe9268266db27f41ce9a3d7ac2a'),
      ('growth_season_drill(jsonb)',                 '7c72cf65ffac77000e4a91164dadbebc'),
      ('growth__season_cols(text)',                  '8df080bfc8388444ce68bbc77d7a21d0'),
      ('growth__season_ids(text, date, date, date)', '7545d919a771fa3632e73324c1040b98')) x(f, m)
     where md5(pg_get_functiondef(('public.' || x.f)::regprocedure)) <> x.m;
    t_name := t_name || text 'U counts, drill, columns and season_ids are byte-for-byte unchanged'; t_det := t_det || coalesce(bad, 'none changed');
    t_pass := t_pass || (bad is null);

    -- ════ D. the Leads donut ════
    d := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', win));
    c := pg_temp.call_as(adm, pg_temp.rpc('growth_season_counts', win));
    t_name := t_name || text 'D offline is ONE row with 2 leads (o1, o2 any case/spaces); no education_fair row';
    t_det := t_det || (d->'sources')::text;
    t_pass := t_pass || (pg_temp.nrows(d, 'offline') = 1 and pg_temp.val(d, 'offline', 'leads') = 2 and pg_temp.nrows(d, 'education_fair') = 0);
    t_name := t_name || text 'D school connect 2 (o3 + o7 spelling, 0207 kept); education_fairx 1 (exact match only)';
    t_det := t_det || (pg_temp.val(d, 'school connect', 'leads') || ' / ' || pg_temp.val(d, 'education_fairx', 'leads'));
    t_pass := t_pass || (pg_temp.val(d, 'school connect', 'leads') = 2 and pg_temp.val(d, 'education_fairx', 'leads') = 1);
    t_name := t_name || text 'D donut total = Total Leads card = sum of rows (9)';
    t_det := t_det || (coalesce(c->>'leads', c::text) || ' / ' || coalesce(d->>'total', d::text));
    t_pass := t_pass || ((c->>'leads')::bigint = 9 and (d->>'total')::bigint = 9
                     and (select sum((e->>'leads')::bigint) from jsonb_array_elements(d->'sources') e) = 9);

    -- ════ P. the Paid donut ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', win));
    t_name := t_name || text 'P offline paid 3 (o2 + o4 fair push, o8 application); school connect paid 3 (o3, o5 no push, o9 prepaid push)';
    t_det := t_det || (pg_temp.val(r, 'offline', 'paid') || ' / ' || pg_temp.val(r, 'school connect', 'paid'));
    t_pass := t_pass || (pg_temp.val(r, 'offline', 'paid') = 3 and pg_temp.val(r, 'school connect', 'paid') = 3
                     and pg_temp.nrows(r, 'offline') = 1 and pg_temp.nrows(r, 'education_fair') = 0);
    t_name := t_name || text 'P Paid card = 6 = total_paid = all paid rows together';
    t_det := t_det || (coalesce(c->>'paid', c::text) || ' / ' || coalesce(r->>'total_paid', r::text));
    t_pass := t_pass || ((c->>'paid')::bigint = 6 and (r->>'total_paid')::bigint = 6
                     and (select sum((e->>'paid')::bigint) from jsonb_array_elements(r->'sources') e) = 6);
    t_name := t_name || text 'P leads per source = the Leads donut';
    t_det := t_det || coalesce(r->>'total_leads', r::text);
    t_pass := t_pass || ((r->>'total_leads')::bigint = 9
                     and not exists (select 1 from jsonb_array_elements(d->'sources') e
                                      where pg_temp.val(r, e->>'source', 'leads') <> (e->>'leads')::bigint));
    t_name := t_name || text 'P paid_source_differs = 4 (o4, o5, o8, o9); o2 offline/offline is not counted';
    t_det := t_det || coalesce(r->>'paid_source_differs', r::text);
    t_pass := t_pass || ((r->>'paid_source_differs')::int = 4);

    -- ════ L. the lists agree with the donuts (what a click opens) ════
    q := pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', win || '{"kind":"leads","page_size":100}'));
    t_name := t_name || text 'L Leads list: o1, o2 = offline; o6 education_fairx; o7 school connect; o4 whatsapp';
    t_det := t_det || (coalesce(pg_temp.cell(q, o[1], 'campaign_source'), '∅') || ' / ' || coalesce(pg_temp.cell(q, o[2], 'campaign_source'), '∅')
                       || ' / ' || coalesce(pg_temp.cell(q, o[6], 'campaign_source'), '∅') || ' / ' || coalesce(pg_temp.cell(q, o[7], 'campaign_source'), '∅')
                       || ' / ' || coalesce(pg_temp.cell(q, o[4], 'campaign_source'), '∅'));
    t_pass := t_pass || (pg_temp.cell(q, o[1], 'campaign_source') = 'offline' and pg_temp.cell(q, o[2], 'campaign_source') = 'offline'
                     and pg_temp.cell(q, o[6], 'campaign_source') = 'education_fairx' and pg_temp.cell(q, o[7], 'campaign_source') = 'school connect'
                     and pg_temp.cell(q, o[4], 'campaign_source') = 'whatsapp');
    select string_agg(e->>'source' || ' slice ' || (e->>'leads') || ' list ' || coalesce(x->>'total', x::text), '; ') into bad
      from jsonb_array_elements(d->'sources') e
      cross join lateral (select pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill',
                            win || jsonb_build_object('kind', 'leads', 'filters', jsonb_build_object('campaign_source', e->>'source'))))) q2(x)
     where e->>'source' is not null and (x->>'total')::bigint is distinct from (e->>'leads')::bigint;
    t_name := t_name || text 'L every Leads donut row = the Leads list filtered to that source (Offline opens both)';
    t_det := t_det || coalesce(bad, 'all match'); t_pass := t_pass || (bad is null);

    q := pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', win || '{"kind":"paid","page_size":100}'));
    t_name := t_name || text 'L Paid list: o2, o4, o8 = offline; o3, o5, o9 = school connect';
    t_det := t_det || (select string_agg(coalesce(pg_temp.cell(q, o[j], 'campaign_source'), '∅'), ' / ' order by j) from unnest(array[2,4,8,3,5,9]) j);
    t_pass := t_pass || (pg_temp.cell(q, o[2], 'campaign_source') = 'offline' and pg_temp.cell(q, o[4], 'campaign_source') = 'offline'
                     and pg_temp.cell(q, o[8], 'campaign_source') = 'offline' and pg_temp.cell(q, o[3], 'campaign_source') = 'school connect'
                     and pg_temp.cell(q, o[5], 'campaign_source') = 'school connect' and pg_temp.cell(q, o[9], 'campaign_source') = 'school connect');
    select string_agg(e->>'source' || ' paid ' || (e->>'paid') || ' list ' || coalesce(x->>'total', x::text), '; ') into bad
      from jsonb_array_elements(r->'sources') e
      cross join lateral (select pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill',
                            win || jsonb_build_object('kind', 'paid', 'filters', jsonb_build_object('campaign_source', e->>'source'))))) q2(x)
     where (e->>'paid')::bigint > 0 and e->>'source' is not null and (x->>'total')::bigint is distinct from (e->>'paid')::bigint;
    t_name := t_name || text 'L every Paid donut slice = the Paid list filtered to that source';
    t_det := t_det || coalesce(bad, 'all match'); t_pass := t_pass || (bad is null);

    -- ════ I. input checks still in force ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', win || '{"hack":1}'));
    q := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', win || '{"hack":1}'));
    t_name := t_name || text 'I unknown keys are refused (donut and paid)'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: hack' and q->>'message' = 'UNKNOWN_KEY: hack');

    -- ════ R. reading writes nothing ════
    select count(*) into n0 from public.vsat_payments where payment_ref like 'ZZ0213-%';
    select count(*) into n1 from public.lead_manager where registered_email like 'zz0213o%';
    perform pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', win));
    perform pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', win));
    perform pg_temp.call_as(adm, pg_temp.rpc('growth_season_drill', win || '{"kind":"paid"}'));
    t_name := t_name || text 'R calling them changes no data (stored sources stay as they are)';
    t_det := t_det || (n0 || '/' || n1 || ' · o2 stored: ' || coalesce((select utm_source from public.lead_manager where lead_id = o[2]), '∅'));
    t_pass := t_pass || (n0 = 6 and n1 = 9
                     and n0 = (select count(*) from public.vsat_payments where payment_ref like 'ZZ0213-%')
                     and (select utm_source from public.lead_manager where lead_id = o[2]) = ' Education_Fair ');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(t_name, t_pass, t_det);
end $$;

select * from pg_temp.run_season_offline_tests();
