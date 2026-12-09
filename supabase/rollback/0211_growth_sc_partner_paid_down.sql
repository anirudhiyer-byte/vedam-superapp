-- Rollback of 0211: growth__sc_signups exactly as 0197 wrote it (first-touch UTM only; md5 of the live function on
-- staging and production before 0211: 0ec44e7766e6678904cb4c527ad11d9f). Same signature, so grants stay; the revoke
-- is repeated so this file stands on its own.

create or replace function public.growth__sc_signups(p_keys text[])
returns table (user_id uuid, k text, signup_d date, is_lead boolean, applied_d date, paid_d date, enrolled_d date)
language sql stable security definer set search_path to '' as $fn$
  select p.id,
         regexp_replace(public.vsat__norm_utm(p.utm_primary), '^schoolconnect(/|$)', 'school connect\1') as k,
         (p.created_at at time zone 'Asia/Kolkata')::date as signup_d,
         exists (select 1 from public.lead_manager lm where lm.lead_id = p.id) as is_lead,
         (select (min(a.created_at) at time zone 'Asia/Kolkata')::date
            from public.application_manager a where a.lead_id = p.id) as applied_d,
         (select (min(vp.paid_at) at time zone 'Asia/Kolkata')::date
            from public.vsat_payments vp where vp.lead_id = p.id) as paid_d,
         (select (min(coalesce(a.enrollment_paid_at, a.last_updated_date)) at time zone 'Asia/Kolkata')::date
            from public.application_manager a where a.lead_id = p.id and a.enrollment_stage = 'approved') as enrolled_d
    from public.profiles p
   where regexp_replace(public.vsat__norm_utm(p.utm_primary), '^schoolconnect(/|$)', 'school connect\1') = any (p_keys)
     and not public.app__is_internal_email(p.email)
     and coalesce(p.utm_campaign, '') <> 'zz_dummy_campaign'
     and lower(coalesce(p.utm_medium, '')) <> 'dummy';
$fn$;

revoke all on function public.growth__sc_signups(text[]) from public, anon, authenticated;
