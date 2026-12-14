-- 0237 · Growth role — Growth access without admin.
-- STAGING FIRST; production only with the owner's OK. Nobody gets the role from this migration.
--
-- Why: the Growth modules (Season, Cohort, VSAT Campaign Report, Campaigns, Ads, Influencers, Telegram,
-- Vedantu, School Connect, Consultants, College Predictor / Code Sprint / Events costs) were admin-only,
-- so giving a teammate Growth meant giving them full admin. Ma'am's list (14 Dec 2026) gives Growth to
-- people who must not be admins.
--
-- What:
--   * app_role gets a 'growth' value (same pattern as 'caller', 0070).
--   * is_growth(): the signed-in user has a 'growth' row in user_roles (auth.uid() only).
--   * growth__admin() — the one guard every browser-callable growth_* function calls — now lets in
--     admin OR growth. Same errors as before (NOT_SIGNED_IN / FORBIDDEN, 42501).
-- Not changed: Calling (calling_* functions check is_admin / is_caller themselves, so Calling stays with
-- admins and callers), every VSAT / admin function, is_admin().
--
-- Cost: one lookup on the unique (user_id, role) index per call: O(1).
--
-- Rollback: supabase/rollback/0237_growth_role_down.sql (the enum value stays: Postgres cannot drop one).

alter type public.app_role add value if not exists 'growth';

-- role::text, not the enum literal: the new value cannot be used in the same transaction that adds it
create or replace function public.is_growth()
returns boolean language sql stable security definer set search_path to '' as $fn$
  select exists (select 1 from public.user_roles where user_id = auth.uid() and role::text = 'growth');
$fn$;
revoke all on function public.is_growth() from public, anon;
grant execute on function public.is_growth() to authenticated;

-- keeps its grants (postgres / service_role only: it runs inside the growth_* functions, never from a browser)
create or replace function public.growth__admin()
returns void language plpgsql stable security definer set search_path to '' as $function$
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if not (public.is_admin() or public.is_growth()) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
end $function$;
