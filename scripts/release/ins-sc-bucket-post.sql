-- Insights School Connect bucket release (migration 0206) · POST-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written.
-- Run on PRODUCTION right after applying 0206, in the SQL editor as postgres.
--   * Every row with ok = false stops the release: roll back (see docs/release/INSIGHTS-SC-BUCKET-RELEASE.md).
--   * The 'fingerprint' row must show the SAME value as in ins-sc-bucket-pre.sql.

with cases(src, med, want) as (values
  ('google', null, 'Google'), ('paid', 'Google CPC', 'Google'), ('meta', null, 'Meta'), ('paid', 'fb', 'Meta'), ('paid', null, 'Meta'),
  ('youtube', null, 'Influencers'), ('instagram', null, 'Influencers'), ('telegram', null, 'Telegram'), ('whatsapp', null, 'WhatsApp'),
  ('community', null, 'WhatsApp'), ('vedam_website', null, 'Website'), ('organic_search', null, 'Website'), ('organic', null, 'Website'),
  ('email', null, 'Email'), ('schoolconnect', null, 'School Connect'), ('vsatoffline', null, 'School Connect'), (null, null, 'Direct/Unknown'),
  ('', null, 'Direct/Unknown'), ('unknown', null, 'Direct/Unknown'), ('direct', null, 'Direct/Unknown'), ('consultant', null, 'Other'),
  ('education_fair', null, 'Other'), ('schoolconnectx', null, 'Other'), ('school_connectx', null, 'Other'),
  ('x_school_connect', null, 'Other'), ('school', 'connect', 'Other')),
fn as (select p.* from pg_proc p where p.oid = to_regprocedure('public.ins__bucket(text, text)'))
-- 1. the fix
select 'new: "school_connect" goes to School Connect' as "check", public.ins__bucket('school_connect', null) = 'School Connect' as ok,
       public.ins__bucket('school_connect', null) as detail
union all
select 'new: every spelling of School Connect goes to School Connect',
       (select bool_and(public.ins__bucket(public.ins__src(v), null) = 'School Connect')
          from unnest(array['school connect', 'School Connect', 'school-connect', 'schoolconnect', 'SchoolConnect', 'vsatoffline']) v), null
union all
select 'new: ins__bucket is the 0206 version (md5 956b645c856e, same as staging)',
       coalesce((select left(md5(pg_get_functiondef(oid)), 12) = '956b645c856e' from fn), false),
       (select left(md5(pg_get_functiondef(oid)), 12) from fn)
union all
select 'new: migration 0206_ins_bucket_school_connect is in the history',
       exists (select 1 from supabase_migrations.schema_migrations where name = '0206_ins_bucket_school_connect'), null
union all
-- 2. nothing else moved
select 'same: the 26 other source / medium cases give the same bucket as before',
       not exists (select 1 from cases where public.ins__bucket(src, med) is distinct from want),
       (select string_agg(coalesce(src, 'null') || '→' || public.ins__bucket(src, med), ', ') from cases where public.ins__bucket(src, med) is distinct from want)
union all
select 'same: ins__bucket is SQL, immutable, not SECURITY DEFINER, empty search_path',
       coalesce((select prolang = (select oid from pg_language where lanname = 'sql') and provolatile = 'i' and not prosecdef
                        and proconfig = array['search_path=""'] from fn), false), null
union all
select 'same: ins__bucket grants: authenticated only (not anon / public)',
       coalesce((select has_function_privilege('authenticated', oid, 'execute') and not has_function_privilege('anon', oid, 'execute')
                        and not has_function_privilege('public', oid, 'execute') from fn), false),
       (select proacl::text from fn)
union all
-- 3. fingerprint: must equal ins-sc-bucket-pre.sql
select 'fingerprint: other Insights functions 0206 must NOT change', true,
       (select count(*) || ' fns · ' || left(md5(string_agg(proname || ':' || md5(pg_get_functiondef(oid)), ',' order by proname, oid)), 12)
          from pg_proc where pronamespace = 'public'::regnamespace and proname ~ '^ins_' and proname <> 'ins__bucket')
union all
select 'info: Vedam One sign-ups now under School Connect because of 0206', true,
       (select count(*)::text from public.profiles p
         where public.ins__src(coalesce(nullif(split_part(coalesce(p.utm_primary, ''), '/', 1), ''), p.utm_source)) = 'school_connect'
           and not public.app__is_internal_email(p.email)
           and coalesce(p.utm_campaign, '') <> 'zz_dummy_campaign' and lower(coalesce(p.utm_medium, '')) <> 'dummy')
order by 1;
