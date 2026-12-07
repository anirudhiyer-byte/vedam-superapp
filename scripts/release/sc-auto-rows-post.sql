-- School Connect auto rows release (migration 0205) · POST-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written.
-- Run on PRODUCTION right after applying 0205, in the SQL editor as postgres.
--   * Every row with ok = false stops the release: roll back (see docs/release/SCHOOL-CONNECT-AUTO-ROWS-RELEASE.md).
--   * The 'fingerprint' rows must show the SAME values as in sc-auto-rows-pre.sql (the hand-made Listing one only if no admin
--     edited the Listing in between).
--   * The 'made:' rows list every Listing row 0205 has made.

with p as (
  select regexp_replace(public.vsat__norm_utm(public.utm_triple(pl.utm_source, pl.utm_medium, pl.utm_campaign)),
                        '^schoolconnect(/|$)', 'school connect\1') as k,
         (pl.created_at at time zone 'Asia/Kolkata')::date as d
    from public.partner_leads pl),
g as (
  select p.k, public.growth__vd_campaign(p.d) as cid, min(p.d) as live_d
    from p where p.k = 'school connect' or p.k like 'school connect/%'
   group by p.k, public.growth__vd_campaign(p.d)),
gl as (
  select g.*, 'https://one.vedam.org/apply?utm_source=school%20connect'
           || coalesce('&utm_medium='   || replace(nullif(split_part(g.k, '/', 2), ''), ' ', '%20'), '')
           || coalesce('&utm_campaign=' || replace(nullif(split_part(g.k, '/', 3), ''), ' ', '%20'), '') as link
    from g),
left_over as (   -- sessions that should have a row by now but have none
  select gl.* from gl
   where regexp_replace(public.growth__utm_key(gl.link), '^schoolconnect(/|$)', 'school connect\1') is not distinct from gl.k
     and not exists (select 1 from public.growth_sc_auto_seen s
                      where s.utm_key = gl.k
                        and (s.campaign_id is not distinct from gl.cid or public.growth__vd_campaign(s.live_date) is not distinct from gl.cid))
     and public.growth__sc_utm_owner(gl.link, gl.live_d, null) is null),
fn as (select p.* from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'growth__auto_sc_sync'),
fp_names as (
  select p.oid, p.proname from pg_proc p
   where p.pronamespace = 'public'::regnamespace
     and (p.proname ~ '^(growth_sc_|growth__sc_|partner_)'
          or p.proname in ('growth__utm_key', 'vsat__norm_utm', 'utm_triple', 'growth__vd_campaign', 'handle_new_user')))
-- 1. the function
select 'new: function growth__auto_sc_sync exists' as "check", exists (select 1 from fn) as ok, null::text as detail
union all
select 'new: function is SECURITY DEFINER with an empty search_path',
       coalesce((select prosecdef and proconfig = array['search_path=""'] from fn), false), null
union all
select 'new: function cannot be called by public / anon / authenticated',
       coalesce((select not has_function_privilege('public', oid, 'execute') and not has_function_privilege('anon', oid, 'execute')
                        and not has_function_privilege('authenticated', oid, 'execute') from fn), false), null
union all
-- 2. the table
select 'new: table growth_sc_auto_seen has RLS on, no policies, no browser grants',
       coalesce((select c.relrowsecurity and not exists (select 1 from pg_policy pl where pl.polrelid = c.oid)
                        and not has_table_privilege('anon', c.oid, 'select') and not has_table_privilege('authenticated', c.oid, 'select')
                        and not has_table_privilege('authenticated', c.oid, 'insert') and not has_table_privilege('authenticated', c.oid, 'delete')
                   from pg_class c where c.oid = to_regclass('public.growth_sc_auto_seen')), false), null
union all
select 'new: table has no foreign key (the 30-day trash purge keeps working)',
       not exists (select 1 from pg_constraint where conrelid = to_regclass('public.growth_sc_auto_seen') and contype = 'f'), null
union all
-- 3. the job
select 'new: cron job growth-sc-auto-sync is active, every 15 minutes',
       coalesce((select active and schedule = '*/15 * * * *' and command = 'select public.growth__auto_sc_sync()'
                   from cron.job where jobname = 'growth-sc-auto-sync'), false),
       (select schedule || ' · ' || command from cron.job where jobname = 'growth-sc-auto-sync')
union all
select 'new: migration 0205_growth_sc_auto_rows is in the history',
       exists (select 1 from supabase_migrations.schema_migrations where name = '0205_growth_sc_auto_rows'), null
union all
-- 4. what the first run did
select 'result: every row the job noted is in the Listing', not exists (
         select 1 from public.growth_sc_auto_seen s where not exists (select 1 from public.growth_sc_rows r where r.id = s.row_id)), null
union all
select 'result: rows made (live / in trash)', true,
       (select count(*) filter (where r.deleted_at is null) || ' / ' || count(*) filter (where r.deleted_at is not null)
          from public.growth_sc_auto_seen s join public.growth_sc_rows r on r.id = s.row_id)
union all
select 'result: no session is left without a row (failed sessions are not counted here)', not exists (select 1 from left_over),
       (select string_agg(k, ', ') from left_over)
union all
select 'info: job runs so far (succeeded / not succeeded); the first one comes within 15 minutes', true,
       (select count(*) filter (where d.status = 'succeeded') || ' / ' || count(*) filter (where d.status <> 'succeeded')
          from cron.job_run_details d join cron.job j on j.jobid = d.jobid where j.jobname = 'growth-sc-auto-sync')
union all
select 'result: no job run has failed', not exists (
         select 1 from cron.job_run_details d join cron.job j on j.jobid = d.jobid
          where j.jobname = 'growth-sc-auto-sync' and d.status not in ('succeeded', 'running', 'starting')), null
union all
-- 5. fingerprints: must equal sc-auto-rows-pre.sql
select 'fingerprint: functions 0205 must NOT change (School Connect, partner, UTM helpers)', true,
       (select count(*) || ' fns · ' || left(md5(string_agg(proname || ':' || md5(pg_get_functiondef(oid)), ',' order by proname, oid)), 12) from fp_names)
union all
select 'fingerprint: other cron jobs', true,
       (select count(*) || ' jobs · ' || left(md5(string_agg(jobname || '|' || schedule || '|' || command || '|' || active, ',' order by jobname)), 12)
          from cron.job where jobname is distinct from 'growth-sc-auto-sync')
union all
select 'fingerprint: hand-made Listing rows (changes only if an admin edits the Listing meanwhile)', true,
       (select count(*) || ' rows · ' || left(md5(coalesce(string_agg(concat_ws('|', r.id, r.channel, r.live_link, r.utm_link, r.live_date, r.notes, r.extra, r.deleted_at, r.updated_at), ',' order by r.id), '')), 12)
          from public.growth_sc_rows r where not exists (select 1 from public.growth_sc_auto_seen s where s.row_id = r.id))
union all
-- 6. the rows that were made
select 'made: ' || s.utm_key, true,
       coalesce((select c.name from public.vsat_campaigns c where c.id = s.campaign_id), 'no VSAT') || ' · Live Date ' || to_char(s.live_date, 'DD Mon YYYY')
       || case when r.deleted_at is not null then ' · in trash' when r.id is null then ' · deleted' else '' end
  from public.growth_sc_auto_seen s left join public.growth_sc_rows r on r.id = s.row_id
order by 1;
