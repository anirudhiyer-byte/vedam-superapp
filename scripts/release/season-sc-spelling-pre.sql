-- Season Dashboard "schoolconnect" = "school connect" release (migration 0207) · PRE-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written. No names, emails or phones are read.
-- Run on PRODUCTION before applying 0207, in the SQL editor as postgres.
--   * Every row with ok = false stops the release. ("info" rows are ok = true and only show facts.)
--   * Save the 'fingerprint' row: season-sc-spelling-post.sql must show the same value.

with want(sig, md5_before) as (values
  ('public.growth_season_sources(jsonb)',                   '4ce50fa6e7b0476ca35249cb9556ad6e'),
  ('public.growth__season_rows(text, date, date, date)',    '52508f10e7f716b7bf800ad2684769df'),
  ('public.growth_season_source_paid(jsonb)',               '6adaea9bf08f7d1c0b0c463bf5ed68b6')),
fn as (select w.sig, w.md5_before, p.oid, p.proacl from want w left join pg_proc p on p.oid = to_regprocedure(w.sig))
-- 1. what 0207 needs
select 'needs: helper ' || h as "check",
       exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = h) as ok, null::text as detail
  from unnest(array['growth__admin', 'growth__keys', 'growth__season_window', 'growth__season_ids']) h
union all
select 'needs: ' || fn.sig || ' is exactly the version the rollback restores',
       coalesce(md5(pg_get_functiondef(fn.oid)) = fn.md5_before, false),
       coalesce(left(md5(pg_get_functiondef(fn.oid)), 12), 'missing')
  from fn
union all
select 'needs: growth_season_sources + growth_season_source_paid: authenticated only (not anon / public)',
       coalesce(bool_and(has_function_privilege('authenticated', fn.oid, 'execute') and not has_function_privilege('anon', fn.oid, 'execute')
                         and not has_function_privilege('public', fn.oid, 'execute')), false),
       string_agg(fn.proacl::text, ' | ')
  from fn where fn.sig <> 'public.growth__season_rows(text, date, date, date)'
union all
select 'needs: growth__season_rows is not callable by any browser role',
       coalesce(bool_and(not has_function_privilege('authenticated', fn.oid, 'execute') and not has_function_privilege('anon', fn.oid, 'execute')
                         and not has_function_privilege('public', fn.oid, 'execute')), false),
       string_agg(fn.proacl::text, ' | ')
  from fn where fn.sig = 'public.growth__season_rows(text, date, date, date)'
union all
-- 2. 0207 is not there yet
select 'fresh: no migration named 0207_growth_season_sc_spelling in the history',
       not exists (select 1 from supabase_migrations.schema_migrations where name = '0207_growth_season_sc_spelling'), null
union all
-- 3. what will change on the Season Dashboard (all time, counts only)
select 'info: leads stored as "schoolconnect" (any case/spaces) that will join School Connect', true,
       (select count(*)::text from public.lead_manager where lower(btrim(utm_source)) = 'schoolconnect')
union all
select 'info: leads stored as "school connect" today', true,
       (select count(*)::text from public.lead_manager where lower(btrim(utm_source)) = 'school connect')
union all
select 'info: applications stored as "schoolconnect" (Paid / Enrolments lists)', true,
       (select count(*)::text from public.application_manager where lower(btrim(primary_utm_source)) = 'schoolconnect')
union all
-- 4. fingerprint: season-sc-spelling-post.sql must show exactly this value
select 'fingerprint: other Season functions 0207 must NOT change', true,
       (select count(*) || ' fns · ' || left(md5(string_agg(proname || ':' || md5(pg_get_functiondef(oid)), ',' order by proname, oid)), 12)
          from pg_proc where pronamespace = 'public'::regnamespace
           and proname in ('growth_season_counts', 'growth_season_drill', 'growth__season_cols', 'growth__season_ids', 'growth__season_window'))
order by 1;
