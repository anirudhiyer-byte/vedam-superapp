-- Rollback of 0253_referral_reward_seen.sql ("celebrate a new reward once per account"). STAGING FIRST.
-- Deploy order when rolling back: the web app first (it calls referral_mark_rewards_seen and reads `unseen`), then this.
--
-- Puts back the exact 0248 referral_my_reward_menu (its grants are unchanged because CREATE OR REPLACE keeps them),
-- drops referral_mark_rewards_seen, then drops referral_rewards.seen_at.
-- Data note: dropping seen_at forgets which rewards were already shown. The page then falls back to showing no
-- animation (it only plays on `unseen`), so nothing replays; nothing else is lost.

-- 0248 · the referrer's reward menu (exact text)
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
           || case when s.image_path is not null then jsonb_build_object('image', s.image_path) else '{}'::jsonb end
           order by case s.kind when 'each_paid' then 0 when 'paid_milestone' then 1 else 2 end,
                    s.threshold nulls last, s.created_at, s.id), '[]'::jsonb)
    into v
    from public.referral_slabs s where s.active;

  return jsonb_build_object('ok', true, 'counted_paid', v_count, 'slabs', v);
end; $fn$;

drop function if exists public.referral_mark_rewards_seen(jsonb);

alter table public.referral_rewards drop column if exists seen_at;
