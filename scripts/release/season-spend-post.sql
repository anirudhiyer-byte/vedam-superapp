-- Season Dashboard: Online vs Offline with spend (migrations 0254 + 0255) · POST-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written. No names, emails or phones are read.
-- Run on PRODUCTION right after applying 0254 and 0255.
--   * Every row with ok = false → roll back (runbook section 5).
--   * The 'fingerprint' row must equal the one from season-spend-pre.sql.
--   * On staging the 'no data' row is false: staging keeps the soft-deleted ZZTEST rows of the screen check. Expected.

-- 1. the functions are exactly the files in the repo (md5 measured on staging after the rollback proof, 17 Dec 2026)
select 'applied: growth__season_mode_ids is the 0254 version' as "check",
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth__season_mode_ids(date, date, date)'))) = '30aadab23f1c3fa392618fa6382d54bd', false) as ok,
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth__season_mode_ids(date, date, date)'))), 12), 'missing') as detail
union all
select 'applied: growth__season_modes unchanged (0230 body)',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth__season_modes(date, date, date)'))) = 'af28d58995ea727b5e51cd20c373cb04', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth__season_modes(date, date, date)'))), 12), 'missing')
union all
select 'applied: growth_season_modes is the 0254 version (9 buckets)',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth_season_modes(jsonb)'))) = 'dcfdba5e38adde3da211a1ae9635370a', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth_season_modes(jsonb)'))), 12), 'missing')
union all
select 'applied: growth_season_spend is the 0255 version',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth_season_spend(jsonb)'))) = 'a6585d7d48a987cd4944ef9191b93d80', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth_season_spend(jsonb)'))), 12), 'missing')
union all
select 'applied: growth__season_spend unchanged (0225)',
       coalesce(md5(pg_get_functiondef(to_regprocedure('public.growth__season_spend(date, date)'))) = '8e6306a81bbf7213311cc9aba355fcbd', false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure('public.growth__season_spend(date, date)'))), 12), 'missing')
union all
select 'applied: ' || f, coalesce(md5(pg_get_functiondef(to_regprocedure(f))) = m, false),
       coalesce(left(md5(pg_get_functiondef(to_regprocedure(f))), 12), 'missing')
  from (values ('public.growth__offline_spend(date, date)', '3d1b4eafa9a1f7534f17bd6385229017'),
               ('public.growth_offline_spend_list(jsonb)', 'ca199eb0f4fcd54510d70184a34f2435'),
               ('public.growth_offline_spend_save(jsonb)', '90c0c2d41effa6c0fedb7bd39b8c10fd'),
               ('public.growth_offline_spend_delete(jsonb)', 'f2975fccd3f3efa63ae1491037a05d86')) v (f, m)
union all
-- 2. security
select 'security: every changed / new function is SECURITY DEFINER with search_path empty',
       (select count(*) = 8 from pg_proc p
         where p.oid in (to_regprocedure('public.growth__season_mode_ids(date, date, date)'), to_regprocedure('public.growth__season_modes(date, date, date)'),
                         to_regprocedure('public.growth_season_modes(jsonb)'), to_regprocedure('public.growth_season_spend(jsonb)'),
                         to_regprocedure('public.growth__offline_spend(date, date)'), to_regprocedure('public.growth_offline_spend_list(jsonb)'),
                         to_regprocedure('public.growth_offline_spend_save(jsonb)'), to_regprocedure('public.growth_offline_spend_delete(jsonb)'))
           and p.prosecdef and p.proconfig = array['search_path=""']), null
union all
select 'security: RPCs callable by authenticated only; helpers by no browser role; nothing for PUBLIC',
       coalesce(
         has_function_privilege('authenticated', to_regprocedure('public.growth_season_modes(jsonb)'), 'execute')
         and has_function_privilege('authenticated', to_regprocedure('public.growth_season_spend(jsonb)'), 'execute')
         and has_function_privilege('authenticated', to_regprocedure('public.growth_offline_spend_list(jsonb)'), 'execute')
         and has_function_privilege('authenticated', to_regprocedure('public.growth_offline_spend_save(jsonb)'), 'execute')
         and has_function_privilege('authenticated', to_regprocedure('public.growth_offline_spend_delete(jsonb)'), 'execute')
         and not has_function_privilege('anon', to_regprocedure('public.growth_offline_spend_save(jsonb)'), 'execute')
         and not has_function_privilege('anon', to_regprocedure('public.growth_season_spend(jsonb)'), 'execute')
         and not has_function_privilege('authenticated', to_regprocedure('public.growth__offline_spend(date, date)'), 'execute')
         and not has_function_privilege('authenticated', to_regprocedure('public.growth__season_mode_ids(date, date, date)'), 'execute')
         and not exists (select 1 from information_schema.routine_privileges where routine_schema = 'public' and grantee = 'PUBLIC'
                          and routine_name in ('growth_season_modes', 'growth__season_mode_ids', 'growth__season_modes', 'growth_season_spend',
                                               'growth__offline_spend', 'growth_offline_spend_list', 'growth_offline_spend_save', 'growth_offline_spend_delete')),
         false), null
union all
select 'security: growth_offline_spend has RLS on, no policies, no browser table access',
       coalesce((select relrowsecurity from pg_class where oid = to_regclass('public.growth_offline_spend')), false)
       and not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'growth_offline_spend')
       and not coalesce(has_table_privilege('authenticated', to_regclass('public.growth_offline_spend'), 'select'), true)
       and not coalesce(has_table_privilege('anon', to_regclass('public.growth_offline_spend'), 'select'), true), null
union all
select 'security: audit trigger on growth_offline_spend',
       exists (select 1 from pg_trigger where tgrelid = to_regclass('public.growth_offline_spend')
                  and tgname = 'trg_audit_growth_offline_spend' and not tgisinternal), null
union all
-- 3. no dummy data: the new table starts empty; nothing else was written
select 'no data: growth_offline_spend has 0 rows (no test / dummy entry)', true and (select count(*) = 0 from public.growth_offline_spend),
       (select count(*)::text from public.growth_offline_spend)
union all
select 'history: 0254 and 0255 are recorded',
       (select count(*) = 2 from supabase_migrations.schema_migrations
         where name in ('0254_growth_season_modes_vedantu', '0255_growth_offline_spend')), null
union all
-- 4. same fingerprint as the pre-check: nothing else changed
select 'fingerprint', true,
       (select count(*)::text || ' fns · ' || left(md5(string_agg(p.oid::regprocedure::text || ':' || md5(pg_get_functiondef(p.oid)), ',' order by p.oid::regprocedure::text)), 12)
          from pg_proc p
         where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
           and (p.proname like 'growth\_season%' or p.proname like 'growth\_\_season%'
                or p.proname in ('growth__admin', 'growth__keys', 'growth__txt', 'growth__num', 'growth__date', 'growth__leads', 'growth__utm_key'))
           and p.proname not in ('growth__season_mode_ids', 'growth__season_modes', 'growth_season_modes', 'growth_season_spend'));
