-- Rollback of 0216 · Growth → Ads / Influencers extra UTM keys + unmatched paid leads
--
-- Puts growth__leads back exactly as 0142 made it (exact UTM match only), drops the two public RPCs, the five
-- helpers and the growth_utm_aliases table. The aliases saved in it are lost (the audit log keeps their history);
-- if you may want them back, first save them:  create table public._bak_growth_utm_aliases as table public.growth_utm_aliases;
-- After this, rows whose leads came only through an alias show 0 again.
-- Also revert the frontend (src/lib/growth/marketing.ts, src/components/admin/marketing/{listing,dialogs}.tsx,
-- unmatched.tsx) or the Listing shows "Could not load" in the warning box.

-- body is the exact text live on staging/production on 10 Dec 2026 (so md5(pg_get_functiondef) matches the snapshot)
create or replace function public.growth__leads(p_keys text[])
returns table (lead_id uuid, k text, created_d date, paid_d date, enrolled_d date)
language sql stable security definer set search_path to '' as $function$
  select lm.lead_id, q.k,
         (coalesce(lm.user_registration_date, lm.created_at) at time zone 'Asia/Kolkata')::date,
         (select (min(vp.paid_at) at time zone 'Asia/Kolkata')::date from public.vsat_payments vp where vp.lead_id = lm.lead_id),
         (select (min(coalesce(am.enrollment_paid_at, am.last_updated_date)) at time zone 'Asia/Kolkata')::date
            from public.application_manager am where am.lead_id = lm.lead_id and am.enrollment_stage = 'approved')
    from (select distinct u.k from unnest(p_keys) u(k) where u.k is not null) q
   cross join lateral (select l.* from public.lead_manager l where public.vsat__norm_utm(l.primary_utm) = q.k) lm
   where not public.app__is_internal_email(lm.registered_email);
$function$;
revoke all on function public.growth__leads(text[]) from public, anon, authenticated;

drop function if exists public.growth_unmatched_utms(jsonb);
drop function if exists public.growth_row_aliases_save(jsonb);
drop function if exists public.growth__alias_map();
drop function if exists public.growth__row_keys();
drop function if exists public.growth__alias_norm(text);
drop function if exists public.growth__key_forms(text);
drop function if exists public.growth__key_clean(text);
drop table if exists public.growth_utm_aliases;
