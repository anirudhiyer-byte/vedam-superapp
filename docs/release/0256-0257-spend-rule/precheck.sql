-- 0256 + 0257 · production PRECHECK · read only. Returns one row per check: n | check | status | detail.
-- Counts and amounts only. Run inside a read-only transaction.
begin read only;
with
  t as (select (now() at time zone 'Asia/Kolkata')::date d),
  hist as (select version, name from supabase_migrations.schema_migrations),
  f as (select p.oid::regprocedure::text sig, md5(p.prosrc) src from pg_proc p join pg_namespace n on n.oid = p.pronamespace
         where n.nspname = 'public'
           and p.proname in ('growth_season_spend', 'growth__season_spend', 'growth__season_window', 'growth__offline_spend',
                             'growth__vd_attr', 'growth__tgperf_people', 'growth__admin', 'growth__keys'))
select 1 n, '0255 is applied; 0256 and 0257 are not' "check",
       case when exists (select 1 from hist where name = '0255_growth_offline_spend')
             and not exists (select 1 from hist where name in ('0256_growth_season_spend_till_today', '0257_growth_season_spend_live_posts_only'))
            then 'ok' else 'STOP' end status,
       (select string_agg(name, ', ' order by version) from hist where name ~ '^025[5-7]_') detail
union all
select 2, 'growth_season_spend(jsonb) is the 0255 body 0256 was built on',
       case when (select src from f where sig = 'growth_season_spend(jsonb)') = '79f330df58c1cdd8ff29d843be693b66' then 'ok' else 'STOP' end,
       (select src from f where sig = 'growth_season_spend(jsonb)')
union all
select 3, 'growth__season_spend(date,date) is the 0225 body 0257 was built on',
       case when (select src from f where sig = 'growth__season_spend(date,date)') = 'c25c0b84793c33bf99d91ac6705baa56' then 'ok' else 'STOP' end,
       (select src from f where sig = 'growth__season_spend(date,date)')
union all
select 4, 'helpers used by the two functions match staging (17 Dec 2026)',
       case when (select count(*) from f where (sig, src) in (
                    ('growth__season_window(jsonb)', '500a1d738c842ac9e4a9faa0c1f8bede'),
                    ('growth__offline_spend(date,date)', 'a0fea91ade1e3fd4cf1a695a4880bc93'),
                    ('growth__vd_attr(boolean)', '0ddebdbb113f8dda1c0faccedf208841'),
                    ('growth__tgperf_people(uuid,text)', 'f1832f02a8c10f7b8d6c4c06fb76b817'),
                    ('growth__admin()', '40385c38e1ca0a965263299082416f02'),
                    ('growth__keys(jsonb,text[])', 'b46ca351817d619404094b0a1003974c'))) = 6 then 'ok' else 'DECIDE' end,
       (select string_agg(sig || '=' || left(src, 8), ', ' order by sig) from f
         where sig not in ('growth_season_spend(jsonb)', 'growth__season_spend(date,date)'))
union all
select 5, 'live_status can only be Planned or Live (S2 has nothing else to handle)',
       case when exists (select 1 from pg_constraint where conrelid = 'public.growth_infl_posts'::regclass and contype = 'c'
                          and pg_get_constraintdef(oid) like '%live_status%Planned%Live%') then 'ok' else 'DECIDE' end,
       (select string_agg(pg_get_constraintdef(oid), ' ') from pg_constraint
         where conrelid = 'public.growth_infl_posts'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%live_status%')
union all
select 6, 'info: Planned influencer posts that stop counting (count / ₹)', 'info',
       (select count(*) || ' / ' || coalesce(sum(cost), 0) from public.growth_infl_posts where deleted_at is null and live_status = 'Planned')
union all
select 7, 'info: rows dated after today (ads / influencers / vedantu: count)', 'info',
       (select (select count(*) from public.growth_ad_rows, t where deleted_at is null and live_date > t.d) || ' / '
            || (select count(*) from public.growth_infl_posts, t where deleted_at is null and live_date > t.d) || ' / '
            || (select count(*) from public.growth_vd_rows, t where deleted_at is null and live_date > t.d))
union all
select 8, 'info: rows with no live date (ads / influencers / vedantu: count)', 'info',
       (select (select count(*) from public.growth_ad_rows where deleted_at is null and live_date is null) || ' / '
            || (select count(*) from public.growth_infl_posts where deleted_at is null and live_date is null) || ' / '
            || (select count(*) from public.growth_vd_rows where deleted_at is null and live_date is null))
order by 1;
rollback;
