-- Insights School Connect bucket release (migration 0206) · PRE-CHECK
-- READ ONLY. Safe on staging and production: SELECT only, nothing is written.
-- Run on PRODUCTION before applying 0206, in the SQL editor as postgres.
--   * Every row with ok = false stops the release. ("info" rows are ok = true and only show facts.)
--   * Save the 'fingerprint' row: ins-sc-bucket-post.sql must show the same value.

with cases(src, med, want) as (values
  ('google', null, 'Google'), ('paid', 'Google CPC', 'Google'), ('meta', null, 'Meta'), ('paid', 'fb', 'Meta'), ('paid', null, 'Meta'),
  ('youtube', null, 'Influencers'), ('instagram', null, 'Influencers'), ('telegram', null, 'Telegram'), ('whatsapp', null, 'WhatsApp'),
  ('community', null, 'WhatsApp'), ('vedam_website', null, 'Website'), ('organic_search', null, 'Website'), ('organic', null, 'Website'),
  ('email', null, 'Email'), ('schoolconnect', null, 'School Connect'), ('vsatoffline', null, 'School Connect'), (null, null, 'Direct/Unknown'),
  ('', null, 'Direct/Unknown'), ('unknown', null, 'Direct/Unknown'), ('direct', null, 'Direct/Unknown'), ('consultant', null, 'Other'),
  ('education_fair', null, 'Other'), ('schoolconnectx', null, 'Other'), ('school_connectx', null, 'Other'),
  ('x_school_connect', null, 'Other'), ('school', 'connect', 'Other')),
fn as (select p.* from pg_proc p where p.oid = to_regprocedure('public.ins__bucket(text, text)'))
-- 1. what 0206 needs
select 'needs: function ' || f as "check", to_regprocedure(f) is not null as ok, null::text as detail
  from unnest(array['public.ins__bucket(text, text)', 'public.ins__src(text)', 'public.ins_source_split(text, timestamptz, timestamptz, uuid)']) f
union all
select 'needs: ins__bucket is exactly the version the rollback restores (md5 7d9a4c655a24)',
       coalesce((select left(md5(pg_get_functiondef(oid)), 12) = '7d9a4c655a24' from fn), false),
       (select left(md5(pg_get_functiondef(oid)), 12) from fn)
union all
select 'needs: ins__bucket grants: authenticated only (not anon / public)',
       coalesce((select has_function_privilege('authenticated', oid, 'execute') and not has_function_privilege('anon', oid, 'execute')
                        and not has_function_privilege('public', oid, 'execute') from fn), false),
       (select proacl::text from fn)
union all
-- 2. 0206 is not there yet
select 'fresh: "school_connect" still goes to Other', public.ins__bucket('school_connect', null) = 'Other', public.ins__bucket('school_connect', null)
union all
select 'fresh: no migration named 0206_ins_bucket_school_connect in the history',
       not exists (select 1 from supabase_migrations.schema_migrations where name = '0206_ins_bucket_school_connect'), null
union all
select 'now: the 26 other source / medium cases give the expected bucket',
       not exists (select 1 from cases where public.ins__bucket(src, med) is distinct from want),
       (select string_agg(coalesce(src, 'null') || '→' || public.ins__bucket(src, med), ', ') from cases where public.ins__bucket(src, med) is distinct from want)
union all
-- 3. what will move from "Other" to "School Connect" (all time, same filters as the Source split tab)
select 'info: Vedam One sign-ups that will move to School Connect', true,
       (select count(*)::text from public.profiles p
         where public.ins__src(coalesce(nullif(split_part(coalesce(p.utm_primary, ''), '/', 1), ''), p.utm_source)) = 'school_connect'
           and not public.app__is_internal_email(p.email)
           and coalesce(p.utm_campaign, '') <> 'zz_dummy_campaign' and lower(coalesce(p.utm_medium, '')) <> 'dummy')
union all
select 'info: VSAT applications that will move to School Connect', true,
       (select count(*)::text from public.application_manager am where public.ins__src(am.primary_utm_source) = 'school_connect')
union all
-- 4. fingerprint: ins-sc-bucket-post.sql must show exactly this value
select 'fingerprint: other Insights functions 0206 must NOT change', true,
       (select count(*) || ' fns · ' || left(md5(string_agg(proname || ':' || md5(pg_get_functiondef(oid)), ',' order by proname, oid)), 12)
          from pg_proc where pronamespace = 'public'::regnamespace and proname ~ '^ins_' and proname <> 'ins__bucket')
order by 1;
