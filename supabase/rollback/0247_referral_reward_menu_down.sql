-- Rollback of 0247_referral_reward_menu.sql (reward menu for the referrer's page). STAGING FIRST.
-- Drops the one function 0247 added. Nothing else was changed by 0247, so nothing else is touched; no data changes.
-- Deploy order when rolling back: the web app first (the page reads this function), then this file.
-- (If the function is missing while the page is live, the page still works: it only hides the rewards list.)

drop function if exists public.referral_my_reward_menu();
