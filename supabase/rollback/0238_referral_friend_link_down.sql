-- Rollback of 0238_referral_friend_link: removes the two Phase 4 functions. No table, column or data was changed by
-- 0238; invites it moved to opened / signed_up (and their friend_user_id) stay as they are, which 0231–0235 accept.
drop function if exists public.referral_coupon_for(jsonb);
drop function if exists public.referral_link_open(jsonb);
