-- 0253 · Referral Program — "celebrate a new reward once per account" (owner, 17 Dec 2026). STAGING FIRST.
--
-- The referrer's page plays a short animation on an earned reward the first time it is shown. Until now "already
-- shown" lived in the browser (localStorage), so a new phone or cleared storage played it again, and the browser key
-- (kind-threshold-position) missed a second reward on the same "each paid friend" slab. This keeps it per account.
--
--   1. referral_rewards.seen_at        null = the referrer has not been shown this reward yet. Only written by (3).
--   2. referral_my_reward_menu         same as 0248, plus `unseen` on a slab ONLY when it is above 0 (the number of the
--                                      referrer's own non-cancelled rewards on that slab with seen_at null). A slab with
--                                      nothing unseen keeps exactly the 0248 keys. Still no ids (the page never needs one).
--   3. referral_mark_rewards_seen(p)   the page calls this once the animation starts. Body: { kind, threshold }
--                                      (threshold only for paid_milestone, 1-1000; unknown keys refused). An active slab is
--                                      named by (kind, threshold): the 0231 unique indexes allow one active each_* slab per
--                                      kind and one active milestone per count. Marks ONLY auth.uid()'s own unseen rewards
--                                      on that slab. Returns { ok, code: OK, marked } or { ok: false, code: NOT_LOGGED_IN |
--                                      BAD_REQUEST }. Idempotent: a second call marks 0 rows.
--
-- Security: SECURITY DEFINER, search_path '', anon / public cannot execute, authenticated can. The browser can only
-- set seen_at on its own rows to now(): it cannot choose the time, another user, a status or any other column.
-- No rate limit on (3): after the first call it is an indexed update of 0 rows (same cost as a read).
-- Each row it marks is written to audit_log by the existing trg_audit_referral_rewards trigger.
-- Cost: (2) one lateral count per active slab on referral_rewards_referrer_idx (a referrer has few rewards);
--       (3) one update on the same index. No new index.
-- Existing rewards start with seen_at null, so each referrer sees the animation once for what they already earned.
--
-- Rollback: supabase/rollback/0253_referral_reward_seen_down.sql
-- Tests:    supabase/tests/referral_reward_seen.test.sql

-- 1 · the column
alter table public.referral_rewards add column if not exists seen_at timestamptz;

-- 2 · the referrer's reward menu: 0248 + `unseen` when above 0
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
           'kind', s.kind, 'threshold', s.threshold, 'label', s.reward_label, 'value', s.reward_value, 'earned', c.earned)
           || case when s.image_path is not null then jsonb_build_object('image', s.image_path) else '{}'::jsonb end
           || case when c.unseen > 0 then jsonb_build_object('unseen', c.unseen) else '{}'::jsonb end
           order by case s.kind when 'each_paid' then 0 when 'paid_milestone' then 1 else 2 end,
                    s.threshold nulls last, s.created_at, s.id), '[]'::jsonb)
    into v
    from public.referral_slabs s
    cross join lateral (select count(*) as earned, count(*) filter (where w.seen_at is null) as unseen
                          from public.referral_rewards w
                         where w.referrer_id = v_uid and w.slab_id = s.id and w.status <> 'cancelled') c
   where s.active;

  return jsonb_build_object('ok', true, 'counted_paid', v_count, 'slabs', v);
end; $fn$;
-- (keeps its 0247 grants: CREATE OR REPLACE does not change them)

-- 3 · mark the referrer's own rewards on one slab as shown
create or replace function public.referral_mark_rewards_seen(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_kind text; v_thr int; n int;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key not in ('kind', 'threshold'))
     or jsonb_typeof(p->'kind') is distinct from 'string'
     or (p->>'kind') not in ('each_paid', 'paid_milestone', 'each_enrolled') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_kind := p->>'kind';
  if v_kind = 'paid_milestone' then
    if jsonb_typeof(p->'threshold') is distinct from 'number' or (p->>'threshold') !~ '^[0-9]{1,4}$'
       or (p->>'threshold')::int not between 1 and 1000 then
      return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
    end if;
    v_thr := (p->>'threshold')::int;
  elsif coalesce(jsonb_typeof(p->'threshold'), 'null') <> 'null' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  update public.referral_rewards w set seen_at = now()
   where w.referrer_id = v_uid and w.seen_at is null and w.status <> 'cancelled'
     and w.slab_id in (select s.id from public.referral_slabs s
                        where s.active and s.kind = v_kind and s.threshold is not distinct from v_thr);
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'code', 'OK', 'marked', n);
end; $fn$;

revoke all on function public.referral_mark_rewards_seen(jsonb) from public, anon;
grant execute on function public.referral_mark_rewards_seen(jsonb) to authenticated;
