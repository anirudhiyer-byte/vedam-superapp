-- 0256 + 0257 · production POSTCHECK · read only. Run after each migration. One row per check: n | check | status | detail.
begin read only;
with
  hist as (select name from supabase_migrations.schema_migrations),
  f as (select p.oid::regprocedure::text sig, md5(p.prosrc) src, md5(pg_get_functiondef(p.oid)) def, p.prosecdef sd,
               p.proconfig cfg, p.proacl::text acl
          from pg_proc p where p.oid in ('public.growth_season_spend(jsonb)'::regprocedure, 'public.growth__season_spend(date,date)'::regprocedure)),
  s as (select * from f where sig = 'growth_season_spend(jsonb)'),
  h as (select * from f where sig = 'growth__season_spend(date,date)'),
  applied as (select exists (select 1 from hist where name = '0257_growth_season_spend_live_posts_only') a257)
select 1 n, '0256 in history' "check",
       case when exists (select 1 from hist where name = '0256_growth_season_spend_till_today') then 'ok' else 'ROLLBACK' end status, '' detail
union all
select 2, 'growth_season_spend prosrc md5 = 0256 file',
       case when (select src from s) = '0f2f1466b3f8ac56703aacf77dc530d4' then 'ok' else 'ROLLBACK' end, (select src from s)
union all
select 3, '0257 in history', case when (select a257 from applied) then 'ok' else 'info' end,
       case when (select a257 from applied) then '' else 'not applied yet (fine between steps 4 and 5)' end
union all
select 4, 'growth__season_spend prosrc md5 = 0257 file (or 0225 before 0257)',
       case when (select src from h) = '72e5091fda2fd6ce01c29d4ca4d6ee29' then 'ok'
            when not (select a257 from applied) and (select src from h) = 'c25c0b84793c33bf99d91ac6705baa56' then 'info'
            else 'ROLLBACK' end, (select src from h)
union all
select 5, 'both: SECURITY DEFINER, search_path empty',
       case when (select bool_and(sd and cfg = array['search_path=""']) from f) then 'ok' else 'ROLLBACK' end,
       (select string_agg(sig || ' ' || sd || ' ' || coalesce(cfg::text, '-'), '; ') from f)
union all
select 6, 'grants: RPC for authenticated only; helper for no browser role; nothing for PUBLIC',
       case when has_function_privilege('authenticated', 'public.growth_season_spend(jsonb)', 'execute')
             and not has_function_privilege('anon', 'public.growth_season_spend(jsonb)', 'execute')
             and not has_function_privilege('anon', 'public.growth__season_spend(date, date)', 'execute')
             and not has_function_privilege('authenticated', 'public.growth__season_spend(date, date)', 'execute')
             and not exists (select 1 from information_schema.routine_privileges where routine_schema = 'public'
                               and routine_name in ('growth_season_spend', 'growth__season_spend') and grantee = 'PUBLIC')
            then 'ok' else 'ROLLBACK' end,
       (select string_agg(sig || ' ' || coalesce(acl, '-'), '; ') from f)
union all
select 7, 'info: functiondef md5 (staging: ef568696… / ee55e67d…; may differ by Postgres version)', 'info',
       (select left(def, 8) from s) || ' / ' || (select left(def, 8) from h)
order by 1;
rollback;
