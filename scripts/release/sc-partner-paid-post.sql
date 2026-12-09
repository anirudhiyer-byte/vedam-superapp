-- School Connect: Elevate-paid students count under their Elevate UTM (migration 0211) · POST-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written. No names, emails or phones are read.
-- Run on PRODUCTION right after applying 0211, in the SQL editor as postgres.
--   * Every row with ok = false stops the release: roll back (see docs/release/SC-PARTNER-PAID-RELEASE.md).
--   * The 'fingerprint' row must show the SAME value as in sc-partner-paid-pre.sql.

with fn as (select p.oid, p.proacl, p.prosecdef, p.proconfig, p.provolatile from pg_proc p where p.oid = to_regprocedure('public.growth__sc_signups(text[])')),
keys as (select array_agg(distinct utm_key) ks from public.growth_sc_rows where deleted_at is null and utm_key is not null),
s as (select x.* from keys, public.growth__sc_signups(keys.ks) x),
epaid as (select distinct lead_id from public.vsat_payments where provider = 'partner'),
-- an Elevate-paid student who should be on the pages: an Elevate push with a School Connect key that has a live Listing row
want as (select distinct pl.claimed_by id from public.partner_leads pl join epaid e on e.lead_id = pl.claimed_by
           join public.profiles p on p.id = pl.claimed_by, keys
          where regexp_replace(public.vsat__norm_utm(public.utm_triple(pl.utm_source, pl.utm_medium, pl.utm_campaign)),
                               '^schoolconnect(/|$)', 'school connect\1') = any (keys.ks)
            and not public.app__is_internal_email(p.email))
-- 1. the fix is in
select 'new: growth__sc_signups is the 0211 version (same md5 as staging)' as "check",
       coalesce((select md5(pg_get_functiondef(fn.oid)) = 'bc861bc9092fd781db19482bfeb4852c' from fn), false) as ok,
       coalesce((select left(md5(pg_get_functiondef(fn.oid)), 12) from fn), 'missing') as detail
union all
select 'new: migration 0211_growth_sc_partner_paid is in the history',
       exists (select 1 from supabase_migrations.schema_migrations where name = '0211_growth_sc_partner_paid'), null
union all
-- 2. security is unchanged
select 'same: SECURITY DEFINER, empty search_path, stable',
       coalesce((select fn.prosecdef and fn.proconfig = array['search_path=""'] and fn.provolatile = 's' from fn), false), null
union all
select 'same: growth__sc_signups is not callable by any browser role',
       coalesce((select not has_function_privilege('authenticated', fn.oid, 'execute') and not has_function_privilege('anon', fn.oid, 'execute')
                        and not has_function_privilege('public', fn.oid, 'execute') from fn), false),
       (select fn.proacl::text from fn)
union all
-- 3. the result
select 'result: every Elevate-paid student with a live Listing row is on the School Connect pages',
       (select count(*) from want w where not exists (select 1 from s where s.user_id = w.id)) = 0,
       (select count(*) from s where s.paid_d is not null and s.user_id in (select lead_id from epaid)) || ' of ' || (select count(*) from want)
union all
select 'result: every student sits on one UTM key only',
       (select count(*) = count(distinct user_id) from s), (select count(*)::text from s)
union all
select 'info: School Connect paid on the Listing / Performance now (all live rows, all time)', true,
       (select count(*) filter (where paid_d is not null)::text from s)
union all
-- 4. fingerprint: must equal sc-partner-paid-pre.sql
select 'fingerprint: School Connect callers and shared helpers 0211 must NOT change', true,
       (select count(*) || ' fns · ' || left(md5(string_agg(proname || ':' || md5(pg_get_functiondef(oid)), ',' order by proname, oid)), 12)
          from pg_proc where pronamespace = 'public'::regnamespace
           and proname in ('growth__sc_attr', 'growth__scperf_people', 'growth_sc_list', 'growth_sc_perf_drill', 'growth__auto_sc_sync',
                           'vsat__norm_utm', 'utm_triple', 'app__is_internal_email'))
order by 1;
