-- School Connect: Elevate-paid students count under their Elevate UTM (migration 0211) · PRE-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written. No names, emails or phones are read.
-- Run on PRODUCTION before applying 0211, in the SQL editor as postgres.
--   * Every row with ok = false stops the release. ("info" rows are ok = true and only show facts.)
--   * Save the 'fingerprint' row: sc-partner-paid-post.sql must show the same value.

with fn as (select p.oid, p.proacl, p.prosecdef, p.proconfig from pg_proc p where p.oid = to_regprocedure('public.growth__sc_signups(text[])')),
keys as (select array_agg(distinct utm_key) ks from public.growth_sc_rows where deleted_at is null and utm_key is not null),
epaid as (select distinct lead_id from public.vsat_payments where provider = 'partner')
-- 1. what 0211 needs
select 'needs: growth__sc_signups is exactly the version the rollback restores (0197)' as "check",
       coalesce((select md5(pg_get_functiondef(fn.oid)) = '0ec44e7766e6678904cb4c527ad11d9f' from fn), false) as ok,
       coalesce((select left(md5(pg_get_functiondef(fn.oid)), 12) from fn), 'missing') as detail
union all
select 'needs: growth__sc_signups is not callable by any browser role',
       coalesce((select not has_function_privilege('authenticated', fn.oid, 'execute') and not has_function_privilege('anon', fn.oid, 'execute')
                        and not has_function_privilege('public', fn.oid, 'execute') from fn), false),
       (select fn.proacl::text from fn)
union all
select 'needs: helper ' || h, exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = h), null
  from unnest(array['vsat__norm_utm', 'utm_triple', 'app__is_internal_email', 'growth__sc_attr', 'growth__scperf_people']) h
union all
select 'needs: partner_leads has claimed_by + utm_source / utm_medium / utm_campaign',
       (select count(*) = 4 from information_schema.columns where table_schema = 'public' and table_name = 'partner_leads'
           and column_name in ('claimed_by', 'utm_source', 'utm_medium', 'utm_campaign')), null
union all
select 'needs: vsat_payments has lead_id + provider',
       (select count(*) = 2 from information_schema.columns where table_schema = 'public' and table_name = 'vsat_payments'
           and column_name in ('lead_id', 'provider')), null
union all
-- 2. 0211 is not there yet
select 'fresh: no migration named 0211_growth_sc_partner_paid in the history',
       not exists (select 1 from supabase_migrations.schema_migrations where name = '0211_growth_sc_partner_paid'), null
union all
-- 3. what will change on the School Connect pages (counts only)
select 'info: Elevate-paid students (vsat_payments provider partner)', true, (select count(*)::text from epaid)
union all
select 'info: School Connect paid on the Listing / Performance today (all live rows, all time)', true,
       (select count(*) filter (where s.paid_d is not null)::text from keys, public.growth__sc_signups(keys.ks) s)
union all
select 'info: Elevate-paid students whose first touch is not School Connect (these join)', true,
       (select count(*)::text from epaid e join public.profiles p on p.id = e.lead_id
         where coalesce(regexp_replace(public.vsat__norm_utm(p.utm_primary), '^schoolconnect(/|$)', 'school connect\1'), '') !~ '^school connect(/|$)'
           and not public.app__is_internal_email(p.email))
union all
-- 4. fingerprint: sc-partner-paid-post.sql must show exactly this value (functions 0211 must NOT change)
select 'fingerprint: School Connect callers and shared helpers 0211 must NOT change', true,
       (select count(*) || ' fns · ' || left(md5(string_agg(proname || ':' || md5(pg_get_functiondef(oid)), ',' order by proname, oid)), 12)
          from pg_proc where pronamespace = 'public'::regnamespace
           and proname in ('growth__sc_attr', 'growth__scperf_people', 'growth_sc_list', 'growth_sc_perf_drill', 'growth__auto_sc_sync',
                           'vsat__norm_utm', 'utm_triple', 'app__is_internal_email'))
order by 1;
