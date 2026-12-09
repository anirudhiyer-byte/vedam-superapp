-- Season Dashboard: new "Offline" category, education-fair payment is Offline (migration 0213) · PRE-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written. No names, emails or phones are read.
-- Run on PRODUCTION before applying 0213, in the SQL editor as postgres.
--   * Every row with ok = false stops the release. ("info" rows are ok = true and only show facts.)
--   * Save the 'fingerprint' row: season-offline-post.sql must show the same value.

with epaid as (select distinct lead_id from public.vsat_payments where provider = 'partner'),
-- the push 0213 reads for each Elevate student: the prepaid push first, then the latest
ps as (select distinct on (pl.claimed_by) pl.claimed_by as lead_id, lower(btrim(pl.utm_source)) as src
         from public.partner_leads pl where pl.claimed_by is not null
        order by pl.claimed_by, pl.prepaid desc, pl.created_at desc, pl.id desc)
-- 1. what 0213 needs: the three functions are exactly the versions the rollback restores (0207)
select 'needs: growth_season_sources is the 0207 version' as "check",
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth_season_sources(jsonb)'))) = '28d8aa28724162acffbe0bde247b3ee7', false) as ok,
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth_season_sources(jsonb)'))), 12), 'missing') as detail
union all
select 'needs: growth__season_rows is the 0207 version',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth__season_rows(text, date, date, date)'))) = '666c46fc075870f6f025fb5789d27945', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth__season_rows(text, date, date, date)'))), 12), 'missing')
union all
select 'needs: growth_season_source_paid is the 0207 version',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth_season_source_paid(jsonb)'))) = 'a6697e676c963485d2813e7e7a90ce32', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth_season_source_paid(jsonb)'))), 12), 'missing')
union all
select 'needs: grants — donut and paid donut: authenticated yes, anon no; season_rows: no browser role',
       coalesce(has_function_privilege('authenticated', to_regprocedure('public.growth_season_sources(jsonb)'), 'execute')
            and has_function_privilege('authenticated', to_regprocedure('public.growth_season_source_paid(jsonb)'), 'execute')
            and not has_function_privilege('anon', to_regprocedure('public.growth_season_sources(jsonb)'), 'execute')
            and not has_function_privilege('anon', to_regprocedure('public.growth_season_source_paid(jsonb)'), 'execute')
            and not has_function_privilege('authenticated', to_regprocedure('public.growth__season_rows(text, date, date, date)'), 'execute')
            and not has_function_privilege('anon', to_regprocedure('public.growth__season_rows(text, date, date, date)'), 'execute'), false),
       null
union all
select 'needs: helper ' || h, exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = h), null
  from unnest(array['growth__admin', 'growth__keys', 'growth__season_window', 'growth__season_ids']) h
union all
select 'needs: partner_leads has claimed_by, utm_source, prepaid, created_at, id',
       (select count(*) = 5 from information_schema.columns where table_schema = 'public' and table_name = 'partner_leads'
           and column_name in ('claimed_by', 'utm_source', 'prepaid', 'created_at', 'id')), null
union all
select 'needs: vsat_payments has lead_id + provider',
       (select count(*) = 2 from information_schema.columns where table_schema = 'public' and table_name = 'vsat_payments'
           and column_name in ('lead_id', 'provider')), null
union all
-- 2. 0213 is not there yet
select 'fresh: helper growth__season_src does not exist yet', to_regprocedure('public.growth__season_src(text)') is null, null
union all
select 'fresh: no migration named 0213_growth_season_offline in the history',
       not exists (select 1 from supabase_migrations.schema_migrations where name = '0213_growth_season_offline'), null
union all
-- 3. what will change on the Season Dashboard (counts only)
select 'info: Elevate-paid students (all of them are School Connect today)', true, (select count(*)::text from epaid)
union all
select 'info: of them, pushed from an education fair (these move to Offline)', true,
       (select count(*)::text from epaid e join ps on ps.lead_id = e.lead_id where ps.src = 'education_fair')
union all
select 'info: leads with utm_source education_fair (the Leads donut shows them as Offline)', true,
       (select count(*)::text from public.lead_manager where lower(btrim(utm_source)) = 'education_fair'
          and not public.app__is_internal_email(registered_email))
union all
-- 4. fingerprint: season-offline-post.sql must show exactly this value (functions 0213 must NOT change)
select 'fingerprint: Season Dashboard cards, drill and shared helpers 0213 must NOT change', true,
       (select count(*) || ' fns · ' || left(md5(string_agg(proname || ':' || md5(pg_get_functiondef(oid)), ',' order by proname, oid)), 12)
          from pg_proc where pronamespace = 'public'::regnamespace
           and proname in ('growth_season_counts', 'growth_season_drill', 'growth__season_cols', 'growth__season_ids',
                           'growth__season_window', 'growth__admin', 'growth__keys', 'growth__like_esc', 'app__is_internal_email'))
order by 1;
