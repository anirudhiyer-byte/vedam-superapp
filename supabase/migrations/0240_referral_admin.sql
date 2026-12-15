-- 0240 · Referral Program · Phase 6 — admin pages (Growth → Marketing channels → Referral Channel). STAGING FIRST.
--
-- The admin pages use the admin functions of 0231 (referrers, invites, block, slabs, rewards queue, settings, campus list).
-- This migration adds only what those pages still need:
--
--   1. referral_admin_performance(p { from?, to? })   — the numbers for "Referral Performance" (roadmap, "How we measure"):
--        funnel     invites made in the period: sent → opened → signed up → paid → enrolled, plus expired / cancelled / not sent
--        weekly     the same funnel per IST week (Monday) of the invite, last 104 weeks
--        payments   VSAT payments in the period: all vs referred friends (referral share), and per IST week of payment
--        rewards    rewards earned in the period by status, their cost (approved + sent), paid / enrolled friends who earn
--        attempts   refused invite attempts and flagged payment steps in the period by code (which loopholes people try);
--                   successes (OK, PAID, ENROLLED, ALREADY_DONE) are left out
--        lead_to_paid  leads made in the period who referred someone vs who did not, and how many of each paid
--      Staff and test accounts are left out everywhere (roadmap: "All counts leave out staff and test accounts"), with the
--      same predicate as every Growth dashboard: public.app__is_internal_email (0141). For an invite, the friend is staff if
--      the invited e-mail, the bound account's e-mail or its application e-mail is internal (as referral__on_paid, 0239).
--      "Paid" is a vsat_payments row only. Days are IST (Asia/Kolkata); no period = all time.
--   2. referral_admin_rewards — same as 0231, plus the referrer's e-mail, phone and kind, so an admin can send the voucher
--      from the queue (the Listing already shows the same contacts to admins).
--
-- Security: admin only (is_admin(); others get 42501, as every referral_admin_*). SECURITY DEFINER, search_path '',
-- unknown request keys refused, revoked from public/anon, granted to authenticated. Read-only (stable): nothing is written.
-- Cost: one pass over referral_invites, vsat_payments, referral_rewards, the attempt log (created_at index) and the
-- period's lead_manager rows, each joined on primary keys: O(n log n) at worst, counts only are returned.
--
-- Rollback: supabase/rollback/0240_referral_admin_down.sql
-- Tests:    supabase/tests/referral_admin.test.sql

-- 1 · is this invite's friend a staff / test account?  (private)
create or replace function public.referral__friend_internal(p_email text, p_user uuid)
returns boolean language sql stable security definer set search_path to '' as $fn$
  select public.app__is_internal_email(p_email)
      or (p_user is not null and (
            public.app__is_internal_email((select u.email from auth.users u where u.id = p_user))
         or exists (select 1 from public.application_manager am
                     where am.lead_id = p_user and public.app__is_internal_email(am.registered_email))));
$fn$;
revoke all on function public.referral__friend_internal(text, uuid) from public, anon, authenticated;

-- 2 · Referral Performance
create or replace function public.referral_admin_performance(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  v_from date; v_to date; t0 timestamptz; t1 timestamptz; v jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_object_keys(p) k where k not in ('from', 'to')) then
    return jsonb_build_object('ok', false, 'error', 'bad_request');
  end if;
  if coalesce(p->>'from', '') !~ '^(\d{4}-\d{2}-\d{2})?$' or coalesce(p->>'to', '') !~ '^(\d{4}-\d{2}-\d{2})?$' then
    return jsonb_build_object('ok', false, 'error', 'bad_date');
  end if;
  begin
    v_from := nullif(p->>'from', '')::date;
    v_to := nullif(p->>'to', '')::date;
  exception when others then return jsonb_build_object('ok', false, 'error', 'bad_date'); end;
  if v_from is not null and v_to is not null and v_from > v_to then return jsonb_build_object('ok', false, 'error', 'bad_date'); end if;
  -- IST day edges; an open end is unbounded
  t0 := coalesce(v_from::timestamp at time zone 'Asia/Kolkata', '-infinity'::timestamptz);
  t1 := coalesce((v_to + 1)::timestamp at time zone 'Asia/Kolkata', 'infinity'::timestamptz);

  with inv as (            -- every non-staff invite, with its live status
    select ri.*, public.referral__eff_status(ri.status, ri.expires_at) es
      from public.referral_invites ri
     where not public.referral__friend_internal(ri.friend_email, ri.friend_user_id)
  ), made as (             -- invites made in the period
    select * from inv where created_at >= t0 and created_at < t1
  ), funnel as (
    select count(*) invites,
           count(*) filter (where send_status = 'sent') sent,
           count(*) filter (where opened_at is not null) opened,
           count(*) filter (where signed_up_at is not null) signed_up,
           count(*) filter (where status in ('paid', 'enrolled')) paid,
           count(*) filter (where status = 'enrolled') enrolled,
           count(*) filter (where es = 'expired') expired,
           count(*) filter (where status = 'cancelled' and cancel_reason = 'not_sent') not_sent,
           count(*) filter (where status = 'cancelled' and cancel_reason is distinct from 'not_sent') cancelled
      from made
  ), weekly as (
    select date_trunc('week', created_at at time zone 'Asia/Kolkata')::date wk,
           count(*) invites, count(*) filter (where send_status = 'sent') sent,
           count(*) filter (where opened_at is not null) opened, count(*) filter (where signed_up_at is not null) signed_up,
           count(*) filter (where status in ('paid', 'enrolled')) paid, count(*) filter (where status = 'enrolled') enrolled,
           count(*) filter (where es = 'expired') expired
      from made group by 1 order by 1 desc limit 104
  ), pay as (              -- every non-staff VSAT payment in the period
    select vp.lead_id, vp.paid_at
      from public.vsat_payments vp
     where vp.paid_at >= t0 and vp.paid_at < t1
       and not public.app__is_internal_email((select u.email from auth.users u where u.id = vp.lead_id))
       and not exists (select 1 from public.application_manager am
                        where am.lead_id = vp.lead_id and public.app__is_internal_email(am.registered_email))
  ), refpay as (           -- referred friends who paid in the period (an invite counts once)
    select distinct on (friend_user_id) friend_user_id, paid_at from inv
     where status in ('paid', 'enrolled') and paid_at >= t0 and paid_at < t1 and friend_user_id is not null
     order by friend_user_id, paid_at
  ), payweek as (
    select wk, sum(a)::int all_paid, sum(r)::int referral_paid from (
      select date_trunc('week', paid_at at time zone 'Asia/Kolkata')::date wk, 1 a, 0 r from pay
      union all
      select date_trunc('week', paid_at at time zone 'Asia/Kolkata')::date, 0, 1 from refpay) z
     group by wk order by wk desc limit 104
  ), rw as (
    select count(*) filter (where status = 'earned') earned, count(*) filter (where status = 'approved') approved,
           count(*) filter (where status = 'sent') sent, count(*) filter (where status = 'cancelled') cancelled,
           coalesce(sum(reward_value) filter (where status in ('approved', 'sent')), 0) cost
      from public.referral_rewards where earned_at >= t0 and earned_at < t1
  ), att as (
    select code, count(*) n from public.referral_invite_attempts
     where created_at >= t0 and created_at < t1
       and code not in ('OK', 'PAID', 'ENROLLED', 'ALREADY_DONE')   -- successes are not refusals
     group by code order by count(*) desc, code limit 30
  ), leads as (            -- non-staff leads made in the period
    select lm.lead_id,
           exists (select 1 from public.referral_invites x where x.referrer_id = lm.lead_id) referred,
           exists (select 1 from public.vsat_payments vp where vp.lead_id = lm.lead_id) paid
      from public.lead_manager lm
     where lm.created_at >= t0 and lm.created_at < t1
       and not public.app__is_internal_email(lm.registered_email)
       and not public.app__is_internal_email((select u.email from auth.users u where u.id = lm.lead_id))
  )
  select jsonb_build_object(
    'ok', true,
    'from', v_from, 'to', v_to,
    'funnel', (select to_jsonb(f) from funnel f),
    'weekly', coalesce((select jsonb_agg(jsonb_build_object('week', w.wk, 'invites', w.invites, 'sent', w.sent, 'opened', w.opened,
                                                           'signed_up', w.signed_up, 'paid', w.paid, 'enrolled', w.enrolled,
                                                           'expired', w.expired) order by w.wk) from weekly w), '[]'::jsonb),
    'payments', jsonb_build_object(
      'all_paid', (select count(*) from pay),
      'referral_paid', (select count(*) from refpay),
      'weekly', coalesce((select jsonb_agg(jsonb_build_object('week', x.wk, 'all_paid', x.all_paid, 'referral_paid', x.referral_paid)
                                           order by x.wk) from payweek x), '[]'::jsonb)),
    'rewards', (select jsonb_build_object('earned', r.earned, 'approved', r.approved, 'sent', r.sent, 'cancelled', r.cancelled,
                                          'cost', r.cost,
                                          'paid_friends', (select count(*) from inv where status in ('paid', 'enrolled')
                                                             and paid_at >= t0 and paid_at < t1 and reward_counted),
                                          'enrolled_friends', (select count(*) from inv where status = 'enrolled'
                                                                 and enrolled_at >= t0 and enrolled_at < t1 and reward_counted))
                  from rw r),
    'attempts', coalesce((select jsonb_agg(jsonb_build_object('code', a.code, 'n', a.n) order by a.n desc, a.code) from att a), '[]'::jsonb),
    'lead_to_paid', (select jsonb_build_object(
                       'referrers', jsonb_build_object('leads', count(*) filter (where referred),
                                                       'paid', count(*) filter (where referred and paid)),
                       'others', jsonb_build_object('leads', count(*) filter (where not referred),
                                                    'paid', count(*) filter (where not referred and paid)))
                       from leads))
  into v;
  return v;
end; $fn$;
revoke all on function public.referral_admin_performance(jsonb) from public, anon;
grant execute on function public.referral_admin_performance(jsonb) to authenticated;

-- 3 · rewards queue: 0231, plus the referrer's contact and kind (to send the voucher)
create or replace function public.referral_admin_rewards(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  v_ref uuid; v_status text := nullif(p->>'status', '');
  v_lim int := case when p->>'limit' ~ '^[0-9]{1,4}$' then least(greatest((p->>'limit')::int, 1), 500) else 100 end;
  v_off int := case when p->>'offset' ~ '^[0-9]{1,6}$' then (p->>'offset')::int else 0 end;
  v jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  begin v_ref := nullif(p->>'referrer_id', '')::uuid;
  exception when others then return jsonb_build_object('ok', false, 'error', 'bad_referrer_id'); end;
  with f as (
    select w.*, r.code referrer_code, r.kind referrer_kind, coalesce(pr.full_name, u.email) referrer_name,
           u.email referrer_email, u.phone referrer_phone, ri.friend_name
      from public.referral_rewards w
      join public.referral_referrers r on r.user_id = w.referrer_id
      left join public.profiles pr on pr.id = w.referrer_id
      left join auth.users u on u.id = w.referrer_id
      left join public.referral_invites ri on ri.id = w.invite_id
     where (v_ref is null or w.referrer_id = v_ref)
  )
  select jsonb_build_object(
    'ok', true,
    'counts', jsonb_build_object(
      'earned', (select count(*) from f where status = 'earned'), 'approved', (select count(*) from f where status = 'approved'),
      'sent', (select count(*) from f where status = 'sent'), 'cancelled', (select count(*) from f where status = 'cancelled')),
    'total', (select count(*) from f where v_status is null or f.status = v_status),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', x.id, 'referrer_id', x.referrer_id, 'referrer_name', x.referrer_name, 'referrer_code', x.referrer_code,
               'referrer_kind', x.referrer_kind, 'referrer_email', x.referrer_email, 'referrer_phone', x.referrer_phone,
               'friend_name', x.friend_name, 'reward_label', x.reward_label, 'reward_value', x.reward_value,
               'status', x.status, 'note', x.note, 'earned_at', x.earned_at, 'approved_at', x.approved_at,
               'sent_at', x.sent_at, 'cancelled_at', x.cancelled_at) order by x.earned_at desc)
        from (select * from f where v_status is null or f.status = v_status order by earned_at desc limit v_lim offset v_off) x),
      '[]'::jsonb))
  into v;
  return v;
end; $fn$;
-- (keeps its 0231 grants: CREATE OR REPLACE does not change them)
