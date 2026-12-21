-- Rollback of 0231 (Referral Program — Phase 1). 0231 only ADDED objects, so this removes exactly those:
--   the 21 referral functions, the 5 referral tables (their indexes and audit triggers go with them),
--   every coupon 0231 created (vsat_coupons rows with coupon_type 'referral') and the 8 referral settings.
-- No existing function, table or row is changed by 0231, so nothing else needs putting back.
-- Data written while 0231 was live (campus list, invites, rewards) is LOST. audit_log keeps its history rows.

drop function if exists public.referral_admin_reward_set(jsonb);
drop function if exists public.referral_admin_rewards(jsonb);
drop function if exists public.referral_admin_slab_save(jsonb);
drop function if exists public.referral_admin_slabs();
drop function if exists public.referral_admin_set_referrer(jsonb);
drop function if exists public.referral_admin_invites(jsonb);
drop function if exists public.referral_admin_referrers(jsonb);
drop function if exists public.referral_admin_campus_remove(jsonb);
drop function if exists public.referral_admin_campus_import(jsonb);
drop function if exists public.referral_admin_campus_list(jsonb);
drop function if exists public.referral_admin_setting_set(jsonb);
drop function if exists public.referral_admin_settings();
drop function if exists public.referral_my_invites();
drop function if exists public.referral_create_invite(jsonb);
drop function if exists public.referral_my_status();
drop function if exists public.referral__known_contact(text, text);
drop function if exists public.referral__rand(int);
drop function if exists public.referral__eligibility(uuid);
drop function if exists public.referral__eff_status(text, timestamptz);
drop function if exists public.referral__int(text, int, int, int);
drop function if exists public.referral__setting(text, text);

drop table if exists public.referral_rewards;
drop table if exists public.referral_invites;
drop table if exists public.referral_slabs;
drop table if exists public.referral_referrers;
drop table if exists public.referral_campus_students;

delete from public.vsat_coupons where coupon_type = 'referral';

delete from public.app_flags
 where key in ('referral_live', 'referral_valid_hours', 'referral_friend_discount', 'referral_applicant_rule',
               'referral_new_lead_only', 'referral_resend_limit', 'referral_daily_invite_cap', 'referral_live_invite_cap');
