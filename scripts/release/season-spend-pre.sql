-- Season Dashboard: Online vs Offline with spend (migrations 0254 + 0255) · PRE-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written. No names, emails or phones are read.
-- Run on PRODUCTION before applying 0254 and 0255.
--   * Every row with ok = false stops the release. ("info" rows are ok = true and only show facts.)
--   * Save the 'fingerprint' row: season-spend-post.sql must show the same value.
--   * On staging (0254 + 0255 already there) the 'needs' and 'fresh' rows are false: that is expected.

-- 1. what 0254 / 0255 need: the five functions are exactly the versions the rollbacks restore (0225 / 0226 / 0230)
select 'needs: growth__season_mode_ids is the 0230 version' as "check",
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth__season_mode_ids(date, date, date)'))) = 'ceb61d5a3d47db03f736fafd8f66a8b8', false) as ok,
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth__season_mode_ids(date, date, date)'))), 12), 'missing') as detail
union all
select 'needs: growth__season_modes is the 0230 version',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth__season_modes(date, date, date)'))) = 'af28d58995ea727b5e51cd20c373cb04', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth__season_modes(date, date, date)'))), 12), 'missing')
union all
select 'needs: growth_season_modes is the 0226 version (8 buckets)',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth_season_modes(jsonb)'))) = '7c7ee1688287764ad2a111957f95b7f8', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth_season_modes(jsonb)'))), 12), 'missing')
union all
select 'needs: growth_season_spend is the 0225 version',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth_season_spend(jsonb)'))) = 'b50d98c62a4a349843ab013198a31fe2', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth_season_spend(jsonb)'))), 12), 'missing')
union all
select 'needs: growth__season_spend is the 0225 version (not changed by this release)',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth__season_spend(date, date)'))) = '8e6306a81bbf7213311cc9aba355fcbd', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth__season_spend(date, date)'))), 12), 'missing')
union all
select 'needs: helper ' || h, exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = h), null
  from unnest(array['growth__admin', 'growth__keys', 'growth__txt', 'growth__num', 'growth__date', 'growth__season_window',
                    'growth__season_ids', 'growth__leads', 'growth__utm_key', 'audit_trigger']) h
union all
select 'needs: growth_tg_rows and growth_vd_rows have utm_link + deleted_at',
       (select count(*) = 4 from information_schema.columns where table_schema = 'public'
           and table_name in ('growth_tg_rows', 'growth_vd_rows') and column_name in ('utm_link', 'deleted_at')), null
union all
select 'needs: audit_log exists', to_regclass('public.audit_log') is not null, null
union all
-- 2. 0254 / 0255 are not there yet
select 'fresh: table growth_offline_spend does not exist yet', to_regclass('public.growth_offline_spend') is null, null
union all
select 'fresh: function ' || f || ' does not exist yet', to_regprocedure(f) is null, null
  from unnest(array['public.growth__offline_spend(date, date)', 'public.growth_offline_spend_list(jsonb)',
                    'public.growth_offline_spend_save(jsonb)', 'public.growth_offline_spend_delete(jsonb)']) f
union all
select 'fresh: no migration 0254 / 0255 in the history',
       not exists (select 1 from supabase_migrations.schema_migrations
                    where name in ('0254_growth_season_modes_vedantu', '0255_growth_offline_spend')), null
union all
-- 3. what will move on the Season Dashboard (counts only)
select 'info: live Telegram rows (their leads move from Organic to Influencer)', true,
       (select count(*)::text from public.growth_tg_rows where deleted_at is null)
union all
select 'info: live Vedantu rows (their leads move from Organic to the new Vedantu bucket)', true,
       (select count(*)::text from public.growth_vd_rows where deleted_at is null)
union all
select 'info: leads whose utm_source is telegram / vedantu (all time)', true,
       (select count(*) filter (where regexp_replace(lower(coalesce(utm_source, '')), '[^a-z0-9]+', '', 'g') = 'telegram')::text || ' / ' ||
               count(*) filter (where regexp_replace(lower(coalesce(utm_source, '')), '[^a-z0-9]+', '', 'g') = 'vedantu')::text
          from public.lead_manager)
union all
-- 4. fingerprint of everything this release must NOT change: every other growth_season* / growth__season* function and
--    the shared Growth helpers. season-spend-post.sql must show the same value.
select 'fingerprint', true,
       (select count(*)::text || ' fns · ' || left(md5(string_agg(p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)), ',' order by p.oid::regprocedure::text)), 12)
          from pg_proc p
         where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
           and (p.proname like 'growth\_season%' or p.proname like 'growth\_\_season%'
                or p.proname in ('growth__admin', 'growth__keys', 'growth__txt', 'growth__num', 'growth__date', 'growth__leads', 'growth__utm_key'))
           and p.proname not in ('growth__season_mode_ids', 'growth__season_modes', 'growth_season_modes', 'growth_season_spend'));
