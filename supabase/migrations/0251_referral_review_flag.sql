-- 0251 · Referral Program · review flag for self-referral with a second number ("second SIM")
--
-- Why: the self-referral check (0231) compares the friend's contact with the referrer's own contacts. A second SIM is a
--      different number, so it passes. This adds two signals an admin sees before approving a reward:
--        same device   the friend's side (link open / checkout) came from the device the invite was made on   (strong)
--        same network  … from the same IP address                                                              (weak: one home
--                      or hostel Wi-Fi is many people, so a real brother or room-mate also shows this)
--      It is a REVIEW FLAG only: nothing is blocked, no reward is held, the invite and payment flow do not change.
--
-- How:
--   1. referral_invite_signals — one private row per invite (primary key = invite id): O(log n) to find.
--      The IP and the device id are stored as sha256 hashes, never as typed. (A hash of an IP is not strong anonymity:
--      IPv4 is small. It only keeps the value from being read at a glance.) The two flags are worked out when a signal
--      is written and are STICKY: once true they stay true.
--   2. referral_note_signal(p) — SERVER ONLY (service role). Called by our routes with the trusted Vercel IP and the
--      httpOnly device cookie:
--        side 'referrer'  once, right after the invite is made in the app   (first write wins)
--        side 'friend'    when the friend opens the link or the referral code is used at checkout
--      The invite is found by id, link token or coupon code — each a unique-index lookup.
--   3. referral_admin_rewards — every row also gets
--        review            { checked, same_device, same_network } for the reward's own invite (null for a milestone reward)
--        referrer_flagged  { same_device, same_network } = how many of this referrer's invites carry each flag
--      checked = false means the invite was not made through the app route (older invite, or a direct database call),
--      so there is nothing to compare with.
--   4. referral__cleanup_logs — after 90 days the hashes are removed; the two flags and the "checked" time stay.
--
-- Security: RLS on, no policies, no grants to anon / authenticated; the function is SECURITY DEFINER with an empty
--           search_path, closed to public / anon / authenticated. Unknown request keys are refused. It answers only
--           { ok, noted } — never the flags, so a caller learns nothing about an invite.
-- Rollback: supabase/rollback/0251_referral_review_flag_down.sql

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. Table
-- ─────────────────────────────────────────────────────────────────────────────
create table if not exists public.referral_invite_signals (
  invite_id     uuid primary key references public.referral_invites(id) on delete cascade,
  ref_ip        text check (ref_ip is null or ref_ip ~ '^[0-9a-f]{64}$'),
  ref_device    text check (ref_device is null or ref_device ~ '^[0-9a-f]{64}$'),
  ref_at        timestamptz,
  friend_ip     text check (friend_ip is null or friend_ip ~ '^[0-9a-f]{64}$'),
  friend_device text check (friend_device is null or friend_device ~ '^[0-9a-f]{64}$'),
  friend_at     timestamptz,
  same_device   boolean not null default false,
  same_network  boolean not null default false
);
alter table public.referral_invite_signals enable row level security;
revoke all on table public.referral_invite_signals from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. Write a signal (server only)
--    p = { side: 'referrer' | 'friend', exactly one of invite_id | token | code, ip?, device? }
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.referral_note_signal(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_side text; v_id uuid; v_ip text; v_dev text; v_iph text; v_devh text; v_n int;
  r public.referral_invite_signals%rowtype;
begin
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_object_keys(p) k where k not in ('side', 'invite_id', 'token', 'code', 'ip', 'device'))
     or exists (select 1 from jsonb_each(p) e where jsonb_typeof(e.value) not in ('string', 'null')) then
    return jsonb_build_object('ok', false, 'error', 'bad_request');
  end if;
  v_side := coalesce(p->>'side', '');
  if v_side not in ('referrer', 'friend') then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;

  -- exactly one way to name the invite
  v_n := (case when nullif(p->>'invite_id', '') is not null then 1 else 0 end)
       + (case when nullif(p->>'token', '') is not null then 1 else 0 end)
       + (case when nullif(p->>'code', '') is not null then 1 else 0 end);
  if v_n <> 1 then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;

  if nullif(p->>'invite_id', '') is not null then
    if lower(p->>'invite_id') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
      return jsonb_build_object('ok', false, 'error', 'bad_request');
    end if;
    select i.id into v_id from public.referral_invites i where i.id = (p->>'invite_id')::uuid;
  elsif nullif(p->>'token', '') is not null then
    if lower(p->>'token') !~ '^[0-9a-f]{32}$' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
    select i.id into v_id from public.referral_invites i where i.token = lower(p->>'token');
  else
    if upper(btrim(p->>'code')) !~ '^REF[A-Z2-9]{7}$' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
    select i.id into v_id from public.referral_invites i where i.coupon_code = upper(btrim(p->>'code'));
  end if;
  if v_id is null then return jsonb_build_object('ok', true, 'noted', false); end if;

  -- a value that is missing or not in the expected shape is simply not used
  v_ip := nullif(btrim(coalesce(p->>'ip', '')), '');
  if v_ip is not null and (char_length(v_ip) > 64 or v_ip !~ '^[0-9A-Fa-f:.]+$') then v_ip := null; end if;
  v_dev := lower(coalesce(p->>'device', ''));
  if v_dev !~ '^[0-9a-f]{32}$' then v_dev := null; end if;
  if v_ip is null and v_dev is null then return jsonb_build_object('ok', true, 'noted', false); end if;
  if v_ip is not null then v_iph := encode(sha256(convert_to('referral:ip:' || lower(v_ip), 'UTF8')), 'hex'); end if;
  if v_dev is not null then v_devh := encode(sha256(convert_to('referral:device:' || v_dev, 'UTF8')), 'hex'); end if;

  insert into public.referral_invite_signals (invite_id) values (v_id) on conflict (invite_id) do nothing;
  select * into r from public.referral_invite_signals s where s.invite_id = v_id for update;

  if v_side = 'referrer' then
    if r.ref_at is not null then return jsonb_build_object('ok', true, 'noted', false); end if;   -- first write wins
    update public.referral_invite_signals s
       set ref_ip = v_iph, ref_device = v_devh, ref_at = now(),
           same_device  = s.same_device  or coalesce(v_devh = s.friend_device, false),
           same_network = s.same_network or coalesce(v_iph = s.friend_ip, false)
     where s.invite_id = v_id;
  else
    update public.referral_invite_signals s
       set friend_ip = coalesce(v_iph, s.friend_ip), friend_device = coalesce(v_devh, s.friend_device), friend_at = now(),
           same_device  = s.same_device  or coalesce(v_devh = s.ref_device, false),
           same_network = s.same_network or coalesce(v_iph = s.ref_ip, false)
     where s.invite_id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'noted', true);
end; $fn$;
revoke all on function public.referral_note_signal(jsonb) from public, anon, authenticated;
grant execute on function public.referral_note_signal(jsonb) to service_role;

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. Rewards queue (0240 + review, referrer_flagged). Everything else is the 0240 text.
--    The two new values are read only for the rows of the page (at most 500): primary-key lookups plus the
--    referrer's invites through referral_invites_referrer_idx.
-- ─────────────────────────────────────────────────────────────────────────────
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
               'sent_at', x.sent_at, 'cancelled_at', x.cancelled_at,
               'review', case when x.invite_id is null then null else (
                 select jsonb_build_object('checked', coalesce(s.ref_at is not null, false),
                                           'same_device', coalesce(s.same_device, false), 'same_network', coalesce(s.same_network, false))
                   from (select 1) one left join public.referral_invite_signals s on s.invite_id = x.invite_id) end,
               'referrer_flagged', (
                 select jsonb_build_object('same_device', count(*) filter (where s.same_device), 'same_network', count(*) filter (where s.same_network))
                   from public.referral_invites i join public.referral_invite_signals s on s.invite_id = i.id
                  where i.referrer_id = x.referrer_id)) order by x.earned_at desc)
        from (select * from f where v_status is null or f.status = v_status order by earned_at desc limit v_lim offset v_off) x),
      '[]'::jsonb))
  into v;
  return v;
end; $fn$;
-- (keeps its 0231 grants: CREATE OR REPLACE does not change them)

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. Cleanup (0232 + the hashes): after 90 days only the two flags and the "checked" time remain
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.referral__cleanup_logs()
returns integer language plpgsql security definer set search_path to '' as $fn$
declare n int;
begin
  delete from public.referral_invite_attempts where created_at < now() - interval '90 days';
  get diagnostics n = row_count;
  update public.referral_invite_signals
     set ref_ip = null, ref_device = null, friend_ip = null, friend_device = null
   where coalesce(friend_at, ref_at) < now() - interval '90 days'
     and (ref_ip is not null or ref_device is not null or friend_ip is not null or friend_device is not null);
  return n;
end; $fn$;
revoke all on function public.referral__cleanup_logs() from public, anon, authenticated, service_role;
