-- Season Dashboard "schoolconnect" = "school connect" release (migration 0207) · POST-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written. No names, emails or phones are read.
-- Run on PRODUCTION right after applying 0207, in the SQL editor as postgres.
--   * Every row with ok = false stops the release: roll back (see docs/release/SEASON-SC-SPELLING-RELEASE.md).
--   * The 'fingerprint' row must show the SAME value as in season-sc-spelling-pre.sql.

with want(sig, md5_after) as (values
  ('public.growth_season_sources(jsonb)',                   '28d8aa28724162acffbe0bde247b3ee7'),
  ('public.growth__season_rows(text, date, date, date)',    '666c46fc075870f6f025fb5789d27945'),
  ('public.growth_season_source_paid(jsonb)',               'a6697e676c963485d2813e7e7a90ce32')),
fn as (select w.sig, w.md5_after, p.oid, p.proacl, p.prosecdef, p.proconfig from want w left join pg_proc p on p.oid = to_regprocedure(w.sig))
-- 1. the fix is in
select 'new: ' || fn.sig || ' is the 0207 version (same md5 as staging)' as "check",
       coalesce(md5(pg_get_functiondef(fn.oid)) = fn.md5_after, false) as ok,
       coalesce(left(md5(pg_get_functiondef(fn.oid)), 12), 'missing') as detail
  from fn
union all
select 'new: migration 0207_growth_season_sc_spelling is in the history',
       exists (select 1 from supabase_migrations.schema_migrations where name = '0207_growth_season_sc_spelling'), null
union all
-- 2. security is unchanged
select 'same: all three are SECURITY DEFINER with an empty search_path',
       coalesce(bool_and(fn.prosecdef and fn.proconfig = array['search_path=""']), false), null
  from fn
union all
select 'same: growth_season_sources + growth_season_source_paid: authenticated only (not anon / public)',
       coalesce(bool_and(has_function_privilege('authenticated', fn.oid, 'execute') and not has_function_privilege('anon', fn.oid, 'execute')
                         and not has_function_privilege('public', fn.oid, 'execute')), false),
       string_agg(fn.proacl::text, ' | ')
  from fn where fn.sig <> 'public.growth__season_rows(text, date, date, date)'
union all
select 'same: growth__season_rows is not callable by any browser role',
       coalesce(bool_and(not has_function_privilege('authenticated', fn.oid, 'execute') and not has_function_privilege('anon', fn.oid, 'execute')
                         and not has_function_privilege('public', fn.oid, 'execute')), false),
       string_agg(fn.proacl::text, ' | ')
  from fn where fn.sig = 'public.growth__season_rows(text, date, date, date)'
union all
-- 3. no data was touched
select 'same: the stored spellings are unchanged (0207 only changes how they are read)', true,
       (select count(*) filter (where lower(btrim(utm_source)) = 'schoolconnect') || ' schoolconnect · '
               || count(*) filter (where lower(btrim(utm_source)) = 'school connect') || ' school connect'
          from public.lead_manager)
union all
-- 4. fingerprint: must equal season-sc-spelling-pre.sql
select 'fingerprint: other Season functions 0207 must NOT change', true,
       (select count(*) || ' fns · ' || left(md5(string_agg(proname || ':' || md5(pg_get_functiondef(oid)), ',' order by proname, oid)), 12)
          from pg_proc where pronamespace = 'public'::regnamespace
           and proname in ('growth_season_counts', 'growth_season_drill', 'growth__season_cols', 'growth__season_ids', 'growth__season_window'))
order by 1;
