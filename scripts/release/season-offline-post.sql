-- Season Dashboard: new "Offline" category, education-fair payment is Offline (migration 0213) · POST-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written. Only counts are read (no names, emails or phones).
-- Run on PRODUCTION right after applying 0213, in the SQL editor as postgres.
--   * Every row with ok = false stops the release: roll back (see docs/release/SEASON-OFFLINE-RELEASE.md).
--   * The 'fingerprint' row must show the SAME value as in season-offline-pre.sql.

with epaid as (select distinct lead_id from public.vsat_payments where provider = 'partner'),
ps as (select distinct on (pl.claimed_by) pl.claimed_by as lead_id, lower(btrim(pl.utm_source)) as src
         from public.partner_leads pl where pl.claimed_by is not null
        order by pl.claimed_by, pl.prepaid desc, pl.created_at desc, pl.id desc),
-- the Paid list and the Leads list for all time, exactly as the Season Dashboard builds them
paid as (select x.lead_id, x.r->>'campaign_source' as src from public.growth__season_rows('paid', '2000-01-01', '2100-12-31', null) x),
leads as (select x.lead_id, x.r->>'campaign_source' as src from public.growth__season_rows('leads', '2000-01-01', '2100-12-31', null) x)
-- 1. the change is in
select 'new: growth_season_sources is the 0213 version (same md5 as staging)' as "check",
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth_season_sources(jsonb)'))) = 'e088f6e3aacdbd185f61a58057b78500', false) as ok,
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth_season_sources(jsonb)'))), 12), 'missing') as detail
union all
select 'new: growth__season_rows is the 0213 version',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth__season_rows(text, date, date, date)'))) = 'f3e0bad61922b97a8bc45a1487734e01', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth__season_rows(text, date, date, date)'))), 12), 'missing')
union all
select 'new: growth_season_source_paid is the 0213 version',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth_season_source_paid(jsonb)'))) = '696c3dba8b9ae81f172ac997bd41f9e2', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth_season_source_paid(jsonb)'))), 12), 'missing')
union all
select 'new: helper growth__season_src is the 0213 version',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth__season_src(text)'))) = '6e66e9ce5c3d2ccec69f0fd50bccbef5', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth__season_src(text)'))), 12), 'missing')
union all
select 'new: migration 0213_growth_season_offline is in the history',
       exists (select 1 from supabase_migrations.schema_migrations where name = '0213_growth_season_offline'), null
union all
-- 2. security is unchanged
select 'same: the three functions are SECURITY DEFINER with an empty search_path',
       (select count(*) = 3 from pg_proc p where p.oid in (to_regprocedure('public.growth_season_sources(jsonb)'),
                                                          to_regprocedure('public.growth_season_source_paid(jsonb)'),
                                                          to_regprocedure('public.growth__season_rows(text, date, date, date)'))
           and p.prosecdef and p.proconfig = array['search_path=""']), null
union all
select 'same: grants — donut and paid donut: authenticated yes, anon no; season_rows: no browser role',
       coalesce(has_function_privilege('authenticated', to_regprocedure('public.growth_season_sources(jsonb)'), 'execute')
            and has_function_privilege('authenticated', to_regprocedure('public.growth_season_source_paid(jsonb)'), 'execute')
            and not has_function_privilege('anon', to_regprocedure('public.growth_season_sources(jsonb)'), 'execute')
            and not has_function_privilege('anon', to_regprocedure('public.growth_season_source_paid(jsonb)'), 'execute')
            and not has_function_privilege('authenticated', to_regprocedure('public.growth__season_rows(text, date, date, date)'), 'execute')
            and not has_function_privilege('anon', to_regprocedure('public.growth__season_rows(text, date, date, date)'), 'execute'), false),
       null
union all
select 'same: helper is immutable, empty search_path, not callable by any browser role',
       coalesce((select p.provolatile = 'i' and p.proconfig = array['search_path=""']
                    and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('authenticated', p.oid, 'execute')
                    and not has_function_privilege('public', p.oid, 'execute')
                   from pg_proc p where p.oid = to_regprocedure('public.growth__season_src(text)')), false),
       null
union all
-- 3. the result (all time)
select 'result: every Elevate-paid student on the Paid list is School Connect or Offline',
       not exists (select 1 from paid where paid.lead_id in (select lead_id from epaid) and paid.src not in ('school connect', 'offline')),
       (select count(*)::text from paid where paid.lead_id in (select lead_id from epaid))
union all
select 'result: every Elevate student pushed from an education fair is Offline on the Paid list',
       not exists (select 1 from paid join ps on ps.lead_id = paid.lead_id
                    where paid.lead_id in (select lead_id from epaid) and ps.src = 'education_fair' and paid.src <> 'offline'),
       null
union all
select 'result: no "education_fair" left as a source on the Leads or Paid list (it is "offline")',
       not exists (select 1 from leads where lower(btrim(leads.src)) = 'education_fair')
         and not exists (select 1 from paid where lower(btrim(paid.src)) = 'education_fair'),
       null
union all
select 'info: Paid list, all time — School Connect', true, (select count(*)::text from paid where src = 'school connect')
union all
select 'info: Paid list, all time — Offline', true, (select count(*)::text from paid where src = 'offline')
union all
select 'info: Leads list, all time — Offline', true, (select count(*)::text from leads where src = 'offline')
union all
-- 4. fingerprint: must equal season-offline-pre.sql
select 'fingerprint: Season Dashboard cards, drill and shared helpers 0213 must NOT change', true,
       (select count(*) || ' fns · ' || left(md5(string_agg(proname || ':' || md5(pg_get_functiondef(oid)), ',' order by proname, oid)), 12)
          from pg_proc where pronamespace = 'public'::regnamespace
           and proname in ('growth_season_counts', 'growth_season_drill', 'growth__season_cols', 'growth__season_ids',
                           'growth__season_window', 'growth__admin', 'growth__keys', 'growth__like_esc', 'app__is_internal_email'))
order by 1;
