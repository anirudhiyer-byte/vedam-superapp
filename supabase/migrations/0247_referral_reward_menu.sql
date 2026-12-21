-- 0247 · Referral Program — the reward menu for the referrer's own page ("Refer a friend"). STAGING FIRST.
--
-- The referrer's page shows which rewards exist and how far the referrer is from the next one. Until now only admins
-- could read the reward menu (referral_admin_slabs, 0231). This migration adds ONE read-only function for referrers:
--
--   referral_my_reward_menu()  →  { ok, counted_paid, slabs: [ { kind, threshold, label, value, earned } ] }
--
--     counted_paid  the caller's own friends who paid and count for rewards (reward_counted, status paid / enrolled):
--                   the same count referral__on_paid (0239) uses for milestones, so the page and the rewards agree.
--     slabs         the ACTIVE rewards only (a reward an admin switched off is never shown), in reading order:
--                   every paid friend → milestones by friend count → every enrolled friend.
--     earned        how many of the caller's own rewards (not cancelled) came from that slab.
--
-- Who gets the menu: the same people who may refer (as referral_my_status → live, eligible, not blocked). Anyone else who
-- is logged in gets an empty menu, not an error. Not logged in → { ok: false, code: 'NOT_LOGGED_IN' }.
-- Nothing personal about other people is returned: the menu is the same for every referrer, and the two counts are the
-- caller's own (auth.uid() only; the function takes no arguments, so there is no id to change).
--
-- Security: SECURITY DEFINER, search_path '', revoked from public / anon, granted to authenticated. Read-only (stable).
-- No table, column, trigger, policy or existing function is changed.
-- Cost: the active slabs (a handful of rows) + the caller's invites through referral_invites_referrer_idx and the
-- caller's rewards through referral_rewards_referrer_idx: O(s + k), a few rows.
--
-- Rollback: supabase/rollback/0247_referral_reward_menu_down.sql
-- Tests:    supabase/tests/referral_reward_menu.test.sql

create or replace function public.referral_my_reward_menu()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_count int := 0; v jsonb;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;

  -- same rule as "may refer" in referral_my_status: program on, eligible, not blocked
  if public.referral__setting('referral_live', 'off') not in ('campus', 'on')
     or public.referral__eligibility(v_uid) is null
     or exists (select 1 from public.referral_referrers x where x.user_id = v_uid and x.status = 'blocked') then
    return jsonb_build_object('ok', true, 'counted_paid', 0, 'slabs', '[]'::jsonb);
  end if;

  select count(*) into v_count from public.referral_invites i
   where i.referrer_id = v_uid and i.reward_counted and i.status in ('paid', 'enrolled');

  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', s.kind, 'threshold', s.threshold, 'label', s.reward_label, 'value', s.reward_value,
           'earned', (select count(*) from public.referral_rewards w
                       where w.referrer_id = v_uid and w.slab_id = s.id and w.status <> 'cancelled'))
           order by case s.kind when 'each_paid' then 0 when 'paid_milestone' then 1 else 2 end,
                    s.threshold nulls last, s.created_at, s.id), '[]'::jsonb)
    into v
    from public.referral_slabs s where s.active;

  return jsonb_build_object('ok', true, 'counted_paid', v_count, 'slabs', v);
end; $fn$;

revoke all on function public.referral_my_reward_menu() from public, anon;
grant execute on function public.referral_my_reward_menu() to authenticated;
