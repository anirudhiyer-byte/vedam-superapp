-- 0211 · Growth → School Connect: a student Elevate marked paid counts under their Elevate UTM
--
-- Problem (production, 9 Dec 2026): Elevate shows 103 paid forms, the Season Dashboard shows 103 School Connect paid
-- (0201: a payment with provider 'partner' is School Connect), but the School Connect Listing and Performance showed
-- 91. Those two pages credit a student only by their FIRST-TOUCH UTM (profiles.utm_primary). 12 Elevate-paid students
-- already had a Vedam One account from WhatsApp / the website before Elevate pushed them, so their first touch is not
-- School Connect and the pages missed them.
--
-- Rule (same as 0201, for the School Connect pages):
--   • A student with an Elevate payment (vsat_payments.provider = 'partner') counts under the UTM key of their FIRST
--     Elevate push with a School Connect key (partner_leads, the same key 0205 uses to make the auto Listing rows).
--   • Everyone else keeps the first-touch key, exactly as before (0197).
--   • Sign-up day: the account day when the first touch is School Connect (as before); otherwise the day of that first
--     Elevate push (the day they came in through School Connect), so In Window follows the VSAT of the push.
--   • The internal-email and dummy filters apply to everyone, as before.
-- On production data this adds exactly the 12 students; the other 91 Elevate-paid students already sit on the same
-- key with the same day, so no existing number moves. Each student still has exactly one key.
--
-- Only growth__sc_signups changes. Its two callers (growth__sc_attr → growth_sc_list = Listing; growth__scperf_people
-- → Performance cards and drill) pick it up unchanged. Signature, SECURITY DEFINER, search_path '' and grants are
-- unchanged (create or replace keeps them; the revoke is repeated so this file stands on its own).
-- NOT changed: Season Dashboard, Elevate intake, auto rows (0205), any other channel.
--
-- Rollback: supabase/rollback/0211_growth_sc_partner_paid_down.sql (the 0197 body)
-- Tests:    supabase/tests/growth_sc_partner_paid.test.sql

create or replace function public.growth__sc_signups(p_keys text[])
returns table (user_id uuid, k text, signup_d date, is_lead boolean, applied_d date, paid_d date, enrolled_d date)
language sql stable security definer set search_path to '' as $fn$
  with el as (
    -- Elevate-paid students: the key and day of their first Elevate push that carries a School Connect key
    select distinct on (x.id) x.id, x.k, x.d
      from (select pl.claimed_by as id, pl.created_at, pl.id as pl_id,
                   regexp_replace(public.vsat__norm_utm(public.utm_triple(pl.utm_source, pl.utm_medium, pl.utm_campaign)),
                                  '^schoolconnect(/|$)', 'school connect\1') as k,
                   (pl.created_at at time zone 'Asia/Kolkata')::date as d
              from public.partner_leads pl
             where pl.claimed_by is not null
               and exists (select 1 from public.vsat_payments vp
                            where vp.lead_id = pl.claimed_by and vp.provider = 'partner')) x
     where x.k ~ '^school connect(/|$)'
     order by x.id, x.created_at, x.pl_id
  ), pp as (
    select p.id, p.created_at,
           regexp_replace(public.vsat__norm_utm(p.utm_primary), '^schoolconnect(/|$)', 'school connect\1') as ft
      from public.profiles p
     where not public.app__is_internal_email(p.email)
       and coalesce(p.utm_campaign, '') <> 'zz_dummy_campaign'
       and lower(coalesce(p.utm_medium, '')) <> 'dummy'
  ), who as (
    select pp.id,
           coalesce(el.k, pp.ft) as k,
           case when coalesce(pp.ft, '') ~ '^school connect(/|$)' or el.id is null
                then (pp.created_at at time zone 'Asia/Kolkata')::date
                else el.d end as signup_d
      from pp left join el on el.id = pp.id
  )
  select w.id,
         w.k,
         w.signup_d,
         exists (select 1 from public.lead_manager lm where lm.lead_id = w.id) as is_lead,
         (select (min(a.created_at) at time zone 'Asia/Kolkata')::date
            from public.application_manager a where a.lead_id = w.id) as applied_d,
         (select (min(vp.paid_at) at time zone 'Asia/Kolkata')::date
            from public.vsat_payments vp where vp.lead_id = w.id) as paid_d,
         (select (min(coalesce(a.enrollment_paid_at, a.last_updated_date)) at time zone 'Asia/Kolkata')::date
            from public.application_manager a where a.lead_id = w.id and a.enrollment_stage = 'approved') as enrolled_d
    from who w
   where w.k = any (p_keys);
$fn$;

revoke all on function public.growth__sc_signups(text[]) from public, anon, authenticated;
