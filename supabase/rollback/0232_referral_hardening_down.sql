-- Rollback of 0232 (Referral hardening). Puts back exactly what 0231 left:
--   drops the two wrappers, renames the untouched 0231 cores back to their public names and restores their grants
--   (in the original order: authenticated, then service_role), removes the cleanup job + function and the attempt log.
-- The attempt log rows are LOST. Limiter rows (pp_rate_limits keys "ref_invite:…") are removed too.

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron')
     and exists (select 1 from cron.job where jobname = 'referral-log-cleanup') then
    perform cron.unschedule('referral-log-cleanup');
  end if;
end $$;
drop function if exists public.referral__cleanup_logs();

drop function if exists public.referral_admin_set_referrer(jsonb);
alter function public.referral__set_referrer_core(jsonb) rename to referral_admin_set_referrer;
revoke all on function public.referral_admin_set_referrer(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.referral_admin_set_referrer(jsonb) to authenticated;
grant execute on function public.referral_admin_set_referrer(jsonb) to service_role;

drop function if exists public.referral_create_invite(jsonb);
alter function public.referral__invite_core(jsonb) rename to referral_create_invite;
revoke all on function public.referral_create_invite(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.referral_create_invite(jsonb) to authenticated;
grant execute on function public.referral_create_invite(jsonb) to service_role;

drop table if exists public.referral_invite_attempts;
delete from public.pp_rate_limits where key like 'ref\_invite:%';
