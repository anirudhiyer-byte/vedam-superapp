-- School Connect auto rows release (migration 0205) · PRE-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written.
-- Run on PRODUCTION before applying 0205, in the SQL editor as postgres.
--   * Every row with ok = false stops the release. ("info" and "will …" rows are ok = true and only show facts.)
--   * Copy the 'fingerprint' rows somewhere: sc-auto-rows-post.sql must show the same values.
--   * The 'will make' / 'will skip' rows are the dry run: what 0205's first run will do with the pushes there today.

with p as (
  select regexp_replace(public.vsat__norm_utm(public.utm_triple(pl.utm_source, pl.utm_medium, pl.utm_campaign)),
                        '^schoolconnect(/|$)', 'school connect\1') as k,
         (pl.created_at at time zone 'Asia/Kolkata')::date as d
    from public.partner_leads pl),
g as (
  select p.k, public.growth__vd_campaign(p.d) as cid, min(p.d) as live_d, count(*) as pushes
    from p where p.k = 'school connect' or p.k like 'school connect/%'
   group by p.k, public.growth__vd_campaign(p.d)),
gl as (
  select g.*, 'https://one.vedam.org/apply?utm_source=school%20connect'
           || coalesce('&utm_medium='   || replace(nullif(split_part(g.k, '/', 2), ''), ' ', '%20'), '')
           || coalesce('&utm_campaign=' || replace(nullif(split_part(g.k, '/', 3), ''), ' ', '%20'), '') as link
    from g),
dry as (
  select gl.*,
         regexp_replace(public.growth__utm_key(gl.link), '^schoolconnect(/|$)', 'school connect\1') is not distinct from gl.k as link_ok,
         public.growth__sc_utm_owner(gl.link, gl.live_d, null) as owner
    from gl),
fp_names as (
  select p.oid, p.proname from pg_proc p
   where p.pronamespace = 'public'::regnamespace
     and (p.proname ~ '^(growth_sc_|growth__sc_|partner_)'
          or p.proname in ('growth__utm_key', 'vsat__norm_utm', 'utm_triple', 'growth__vd_campaign', 'handle_new_user')))
-- 1. what 0205 needs
select 'needs: function ' || f as "check", exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = f) as ok, null::text as detail
  from unnest(array['growth__vd_campaign', 'growth__sc_utm_owner', 'growth__sc_save', 'growth__sc_key_trg', 'growth__sc_purge_old',
                    'growth__utm_key', 'vsat__norm_utm', 'utm_triple', 'growth_sc_list']) f
union all
select 'needs: table ' || t, to_regclass('public.' || t) is not null, null from unnest(array['partner_leads', 'growth_sc_rows', 'vsat_campaigns']) t
union all
select 'needs: column ' || c, exists (select 1 from information_schema.columns where table_schema = 'public' and table_name || '.' || column_name = c), null
  from unnest(array['partner_leads.utm_source', 'partner_leads.utm_medium', 'partner_leads.utm_campaign', 'partner_leads.created_at',
                    'growth_sc_rows.channel', 'growth_sc_rows.utm_link', 'growth_sc_rows.live_date', 'growth_sc_rows.notes',
                    'growth_sc_rows.extra', 'growth_sc_rows.created_by', 'growth_sc_rows.deleted_at', 'growth_sc_rows.utm_key']) c
union all
select 'needs: growth_sc_rows has no other required column without a default', not exists (
         select 1 from information_schema.columns where table_schema = 'public' and table_name = 'growth_sc_rows'
            and is_nullable = 'NO' and column_default is null
            and column_name not in ('channel', 'utm_link', 'live_date', 'extra')),
       (select string_agg(column_name, ', ') from information_schema.columns where table_schema = 'public' and table_name = 'growth_sc_rows'
           and is_nullable = 'NO' and column_default is null)
union all
select 'needs: 0197 is on this database (growth__sc_utm_owner reads "schoolconnect" as "school connect")',
       coalesce((select prosrc ~ 'schoolconnect' from pg_proc where pronamespace = 'public'::regnamespace and proname = 'growth__sc_utm_owner' limit 1), false), null
union all
select 'needs: extension pg_cron', exists (select 1 from pg_extension where extname = 'pg_cron'), null
union all
-- 2. 0205 is not there yet
select 'fresh: table growth_sc_auto_seen does not exist yet', to_regclass('public.growth_sc_auto_seen') is null, null
union all
select 'fresh: function growth__auto_sc_sync does not exist yet',
       not exists (select 1 from pg_proc where pronamespace = 'public'::regnamespace and proname = 'growth__auto_sc_sync'), null
union all
select 'fresh: cron job growth-sc-auto-sync does not exist yet',
       not exists (select 1 from pg_extension where extname = 'pg_cron') or not exists (select 1 from cron.job where jobname = 'growth-sc-auto-sync'), null
union all
select 'fresh: no migration named 0205_growth_sc_auto_rows in the history',
       not exists (select 1 from supabase_migrations.schema_migrations where name = '0205_growth_sc_auto_rows'), null
union all
-- 3. facts before the release
select 'info: Listing rows now (live / in trash)', true,
       (select count(*) filter (where deleted_at is null) || ' / ' || count(*) filter (where deleted_at is not null) from public.growth_sc_rows)
union all
select 'info: Listing rows with notes "Auto from Elevate" now (should be 0)', true,
       (select count(*)::text from public.growth_sc_rows where notes = 'Auto from Elevate')
union all
select 'info: partner_leads rows (grows only if Elevate pushes meanwhile; 0205 never writes this table)', true,
       (select count(*) || ' rows, last push ' || coalesce(to_char(max(created_at) at time zone 'Asia/Kolkata', 'DD Mon HH24:MI') || ' IST', '-') from public.partner_leads)
union all
-- 4. fingerprints: sc-auto-rows-post.sql must show exactly these values
select 'fingerprint: functions 0205 must NOT change (School Connect, partner, UTM helpers)', true,
       (select count(*) || ' fns · ' || left(md5(string_agg(proname || ':' || md5(pg_get_functiondef(oid)), ',' order by proname, oid)), 12) from fp_names)
union all
select 'fingerprint: other cron jobs', true,
       (select count(*) || ' jobs · ' || left(md5(string_agg(jobname || '|' || schedule || '|' || command || '|' || active, ',' order by jobname)), 12)
          from cron.job where jobname is distinct from 'growth-sc-auto-sync')
union all
select 'fingerprint: hand-made Listing rows (changes only if an admin edits the Listing meanwhile)', true,
       (select count(*) || ' rows · ' || left(md5(coalesce(string_agg(concat_ws('|', id, channel, live_link, utm_link, live_date, notes, extra, deleted_at, updated_at), ',' order by id), '')), 12)
          from public.growth_sc_rows)
union all
-- 5. dry run: what the first run will do
select 'dry run: School Connect sessions found in partner_leads', true,
       (select count(*) || ' sessions, ' || coalesce(sum(pushes), 0) || ' pushes' from dry)
union all
select 'dry run: rows the first run will make', true, (select count(*)::text from dry where link_ok and owner is null)
union all
select 'dry run: sessions skipped because a live hand-made row already has that UTM in that VSAT', true, (select count(*)::text from dry where link_ok and owner is not null)
union all
select 'dry run: sessions that will fail (an & or # in the medium / campaign; logged, no row)', true, (select count(*)::text from dry where not link_ok)
union all
select case when not link_ok then 'will fail:  ' when owner is not null then 'will skip:  ' else 'will make:  ' end || k, true,
       coalesce((select c.name from public.vsat_campaigns c where c.id = cid), 'no VSAT') || ' · Live Date ' || to_char(live_d, 'DD Mon YYYY') || ' · ' || pushes || ' pushes'
  from dry
order by 1;
