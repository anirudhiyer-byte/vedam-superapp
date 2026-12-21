-- 0231 · Referral Program — Phase 1: database + security. STAGING FIRST; production only with the owner's OK.
--
-- Plan: "Referral Program on Vedam One: discussion notes and roadmap" (12 Dec 2026). Ma'am's decisions D1–D11 are
-- still open, so every open choice is a SETTING with the recommended default, and the feature ships OFF.
-- Nothing existing is changed: new tables, new functions, new app_flags rows, and new vsat_coupons ROWS only.
--
-- Settings (app_flags; change later with referral_admin_setting_set):
--   referral_live               off | campus | on   off = closed; campus = pilot (campus students only); on = campus + applicants
--   referral_valid_hours        48                  life of an invite link + code (D2: 24 or 48)
--   referral_friend_discount    900                 flat ₹ off the VSAT fee for the friend (D3); locked into each invite when created
--   referral_applicant_rule     paid | registered   which applicants may refer (D1); "paid" = a vsat_payments row
--   referral_new_lead_only      on | off            the friend must not already be known to Vedam (D4)
--   referral_resend_limit       1                   extra invites a referrer may send the SAME friend after an earlier one ended (D8)
--   referral_daily_invite_cap   10                  invites per referrer per rolling 24 hours
--   referral_live_invite_cap    20                  open invites (not expired, not paid) per referrer
--
-- Tables (RLS on, no policies, no browser grants, audit_trigger on each):
--   referral_campus_students  current students allowed to refer; matched to the referrer's VERIFIED login email
--   referral_referrers        one row per referrer: kind campus | applicant, personal code, active | blocked
--   referral_invites          one row per friend invited: contact, link token, one-use coupon, expiry, status
--   referral_slabs            the reward menu (admin edits): each_paid | paid_milestone | each_enrolled
--   referral_rewards          rewards earned (written by the payment step in Phase 5): earned → approved → sent | cancelled
--
-- Coupons: every invite gets its own vsat_coupons row: coupon_type 'referral', max_uses 1, valid_to = invite expiry.
--   Every existing reader filters coupon_type = 'vsat' (src/lib/payments/vsat-fee.ts, vsat_coupon_list, 0223, 0224,
--   0226, 0230), so referral codes do not appear in the Coupon Maker or School Connect / Season numbers, and they do
--   not work at checkout until Phase 4 adds the referral lookup that binds a code to the invited friend.
--
-- Invite status: created → sent → opened → signed_up → paid → enrolled, or cancelled. "expired" is never stored:
--   referral__eff_status() returns it when an open invite is past expires_at.
--
-- Cost: create invite = O(log n) index lookups (token, coupon code, friend phone/email, referrer + 24 h window) plus the
--   "already known to Vedam" check: indexed on auth.users.phone, profiles.phone, lead_manager.registered_mobile,
--   calling_leads.phone10; a scan of application_manager.registered_mobile and of the e-mail columns that have no index
--   (bounded by the daily invite cap). Counts are computed live (no stored counters to drift).
-- Races: advisory locks, always in the order referrer → friend phone → friend e-mail (no deadlock), keep the caps and
--   "one live invite per friend" exact.
--
-- Rollback: supabase/rollback/0231_referral_core_down.sql

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. Settings (never overwrite a value that is already there)
-- ─────────────────────────────────────────────────────────────────────────────
insert into public.app_flags (key, value, updated_by) values
  ('referral_live',             'off',  'migration 0231'),
  ('referral_valid_hours',      '48',   'migration 0231'),
  ('referral_friend_discount',  '900',  'migration 0231'),
  ('referral_applicant_rule',   'paid', 'migration 0231'),
  ('referral_new_lead_only',    'on',   'migration 0231'),
  ('referral_resend_limit',     '1',    'migration 0231'),
  ('referral_daily_invite_cap', '10',   'migration 0231'),
  ('referral_live_invite_cap',  '20',   'migration 0231')
on conflict (key) do nothing;

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. Tables
-- ─────────────────────────────────────────────────────────────────────────────
create table if not exists public.referral_campus_students (
  id         uuid primary key default gen_random_uuid(),
  email      text not null unique
             check (email = lower(btrim(email)) and char_length(email) <= 254
                    and email ~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$'),
  full_name  text check (full_name is null or char_length(full_name) <= 120),
  campus     text check (campus is null or char_length(campus) <= 60),
  added_by   uuid,
  added_at   timestamptz not null default now()
);

create table if not exists public.referral_referrers (
  user_id       uuid primary key references auth.users(id) on delete cascade,
  kind          text not null check (kind in ('campus', 'applicant')),
  code          text not null unique check (code ~ '^[A-Z2-9]{8}$'),
  status        text not null default 'active' check (status in ('active', 'blocked')),
  status_reason text check (status_reason is null or char_length(status_reason) <= 300),
  status_by     uuid,
  status_at     timestamptz,
  created_at    timestamptz not null default now()
);

create table if not exists public.referral_invites (
  id              uuid primary key default gen_random_uuid(),
  referrer_id     uuid not null references public.referral_referrers(user_id) on delete cascade,
  friend_name     text not null check (char_length(friend_name) between 1 and 80),
  friend_phone    text check (friend_phone is null or friend_phone ~ '^91[6-9][0-9]{9}$'),
  friend_email    text check (friend_email is null or (friend_email = lower(friend_email) and char_length(friend_email) <= 254)),
  token           text not null unique check (token ~ '^[0-9a-f]{32}$'),
  coupon_id       uuid not null unique references public.vsat_coupons(id) on delete restrict,
  coupon_code     text not null unique,
  discount_amount numeric not null check (discount_amount > 0),
  expires_at      timestamptz not null,
  status          text not null default 'created'
                  check (status in ('created', 'sent', 'opened', 'signed_up', 'paid', 'enrolled', 'cancelled')),
  send_status     text not null default 'pending' check (send_status in ('pending', 'sent', 'failed')),
  send_attempts   integer not null default 0 check (send_attempts >= 0),
  last_send_error text,
  friend_user_id  uuid references auth.users(id) on delete set null,
  opened_at       timestamptz,
  signed_up_at    timestamptz,
  paid_at         timestamptz,
  enrolled_at     timestamptz,
  cancelled_at    timestamptz,
  cancel_reason   text check (cancel_reason is null or char_length(cancel_reason) <= 300),
  created_at      timestamptz not null default now(),
  check (friend_phone is not null or friend_email is not null)
);
create index if not exists referral_invites_referrer_idx on public.referral_invites (referrer_id, created_at desc);
create index if not exists referral_invites_phone_idx on public.referral_invites (friend_phone) where friend_phone is not null;
create index if not exists referral_invites_email_idx on public.referral_invites (friend_email) where friend_email is not null;

create table if not exists public.referral_slabs (
  id           uuid primary key default gen_random_uuid(),
  kind         text not null check (kind in ('each_paid', 'paid_milestone', 'each_enrolled')),
  threshold    integer,
  reward_label text not null check (char_length(btrim(reward_label)) between 1 and 120),
  reward_value numeric check (reward_value is null or reward_value >= 0),
  active       boolean not null default true,
  created_by   uuid,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  check ((kind = 'paid_milestone' and threshold between 1 and 1000) or (kind <> 'paid_milestone' and threshold is null))
);
-- one active "each" reward per kind, one active milestone per count
create unique index if not exists referral_slabs_each_uidx on public.referral_slabs (kind)
  where active and kind in ('each_paid', 'each_enrolled');
create unique index if not exists referral_slabs_milestone_uidx on public.referral_slabs (threshold)
  where active and kind = 'paid_milestone';

create table if not exists public.referral_rewards (
  id           uuid primary key default gen_random_uuid(),
  referrer_id  uuid not null references public.referral_referrers(user_id) on delete cascade,
  slab_id      uuid references public.referral_slabs(id) on delete set null,
  invite_id    uuid references public.referral_invites(id) on delete set null,
  reward_label text not null,
  reward_value numeric,
  status       text not null default 'earned' check (status in ('earned', 'approved', 'sent', 'cancelled')),
  note         text check (note is null or char_length(note) <= 500),
  earned_at    timestamptz not null default now(),
  approved_at  timestamptz,
  approved_by  uuid,
  sent_at      timestamptz,
  sent_by      uuid,
  cancelled_at timestamptz,
  cancelled_by uuid
);
-- a per-friend reward is earned once per invite; a milestone once per referrer
create unique index if not exists referral_rewards_each_uidx on public.referral_rewards (slab_id, invite_id) where invite_id is not null;
create unique index if not exists referral_rewards_milestone_uidx on public.referral_rewards (referrer_id, slab_id) where invite_id is null;
create index if not exists referral_rewards_referrer_idx on public.referral_rewards (referrer_id);

alter table public.referral_campus_students enable row level security;
alter table public.referral_referrers       enable row level security;
alter table public.referral_invites         enable row level security;
alter table public.referral_slabs           enable row level security;
alter table public.referral_rewards         enable row level security;
revoke all on table public.referral_campus_students, public.referral_referrers, public.referral_invites,
                    public.referral_slabs, public.referral_rewards from public, anon, authenticated;

create trigger trg_audit_referral_campus_students after insert or update or delete on public.referral_campus_students
  for each row execute function public.audit_trigger();
create trigger trg_audit_referral_referrers after insert or update or delete on public.referral_referrers
  for each row execute function public.audit_trigger();
create trigger trg_audit_referral_invites after insert or update or delete on public.referral_invites
  for each row execute function public.audit_trigger();
create trigger trg_audit_referral_slabs after insert or update or delete on public.referral_slabs
  for each row execute function public.audit_trigger();
create trigger trg_audit_referral_rewards after insert or update or delete on public.referral_rewards
  for each row execute function public.audit_trigger();

-- the reward menu last discussed for referral.vedam.org (June 2026), as the starting point (D5); admins edit it
insert into public.referral_slabs (kind, threshold, reward_label, reward_value)
select v.kind, v.threshold, v.reward_label, v.reward_value
  from (values
    ('each_paid',      null::int, '₹500 Amazon voucher',                          500::numeric),
    ('paid_milestone', 3,         'Claude Pro subscription (1 month)',             2000),
    ('paid_milestone', 5,         'OnePlus Nord Buds',                             5000),
    ('paid_milestone', 10,        'JBL Flip Bluetooth speaker',                    10000),
    ('paid_milestone', 20,        'Samsung Galaxy Watch 7',                        20000),
    ('each_enrolled',  null,      'Apple iPad A16 or ₹30,000 Amazon gift card',    30000)
  ) v(kind, threshold, reward_label, reward_value)
 where not exists (select 1 from public.referral_slabs);

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. Private helpers (no client access)
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.referral__setting(p_key text, p_default text)
returns text language sql stable security definer set search_path to '' as $fn$
  select coalesce((select nullif(btrim(f.value), '') from public.app_flags f where f.key = p_key), p_default);
$fn$;

-- an integer setting inside [p_min, p_max], else the default
create or replace function public.referral__int(p_key text, p_default int, p_min int, p_max int)
returns int language plpgsql stable security definer set search_path to '' as $fn$
declare v text := public.referral__setting(p_key, null); n int;
begin
  if v ~ '^[0-9]{1,9}$' then
    n := v::int;
    if n between p_min and p_max then return n; end if;
  end if;
  return p_default;
end; $fn$;

-- "expired" is worked out, never stored
create or replace function public.referral__eff_status(p_status text, p_expires timestamptz)
returns text language sql stable set search_path to '' as $fn$
  select case when p_status in ('created', 'sent', 'opened', 'signed_up') and p_expires <= now() then 'expired' else p_status end;
$fn$;

-- 'campus' | 'applicant' | null. Matched by user id and the VERIFIED login e-mail only, never by typed values.
create or replace function public.referral__eligibility(p_uid uuid)
returns text language plpgsql stable security definer set search_path to '' as $fn$
declare v_live text := public.referral__setting('referral_live', 'off'); v_email text; v_rule text;
begin
  if p_uid is null or v_live not in ('campus', 'on') then return null; end if;
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = p_uid and u.email_confirmed_at is not null;
  if v_email is not null and exists (select 1 from public.referral_campus_students c where c.email = v_email) then
    return 'campus';
  end if;
  if v_live <> 'on' then return null; end if;
  if exists (select 1 from public.vsat_payments vp where vp.lead_id = p_uid) then return 'applicant'; end if;
  v_rule := public.referral__setting('referral_applicant_rule', 'paid');
  if v_rule = 'registered'
     and (exists (select 1 from public.application_manager am where am.lead_id = p_uid)
          or exists (select 1 from public.vsat_registrations r where r.user_id = p_uid and r.registered)) then
    return 'applicant';
  end if;
  return null;
end; $fn$;

-- random code from 32 unambiguous characters (no 0/O/1/I); 256 % 32 = 0, so every character is equally likely
create or replace function public.referral__rand(p_len int)
returns text language plpgsql volatile set search_path to '' as $fn$
declare a constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; b bytea := extensions.gen_random_bytes(p_len); s text := ''; i int;
begin
  for i in 0 .. p_len - 1 loop
    s := s || substr(a, (get_byte(b, i) % 32) + 1, 1);
  end loop;
  return s;
end; $fn$;

-- is this phone (91XXXXXXXXXX) or lower-case e-mail already known to Vedam (a login, profile, lead, application
-- or calling-list row)? Used for the "new friends only" rule (D4).
create or replace function public.referral__known_contact(p_phone91 text, p_email text)
returns boolean language plpgsql stable security definer set search_path to '' as $fn$
declare v10 text; f text[];
begin
  if p_phone91 is not null then
    v10 := right(p_phone91, 10);
    f := array['91' || v10, '+91' || v10, v10];
    if exists (select 1 from auth.users u where u.phone = any (f))
       or exists (select 1 from public.profiles pr where pr.phone = any (f))
       or exists (select 1 from public.lead_manager lm where lm.registered_mobile = any (f))
       or exists (select 1 from public.calling_leads cl where cl.phone10 = v10)
       or exists (select 1 from public.application_manager am where public.phone10(am.registered_mobile) = v10) then
      return true;
    end if;
  end if;
  if p_email is not null then
    if exists (select 1 from auth.users u where u.email = p_email)
       or exists (select 1 from public.profiles pr where lower(pr.email) = p_email)
       or exists (select 1 from public.lead_manager lm where lower(lm.registered_email) = p_email)
       or exists (select 1 from public.application_manager am where lower(am.registered_email) = p_email) then
      return true;
    end if;
  end if;
  return false;
end; $fn$;

revoke all on function public.referral__setting(text, text) from public, anon, authenticated;
revoke all on function public.referral__int(text, int, int, int) from public, anon, authenticated;
revoke all on function public.referral__eff_status(text, timestamptz) from public, anon, authenticated;
revoke all on function public.referral__eligibility(uuid) from public, anon, authenticated;
revoke all on function public.referral__rand(int) from public, anon, authenticated;
revoke all on function public.referral__known_contact(text, text) from public, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. Student functions (logged in; everything keyed on auth.uid())
-- ─────────────────────────────────────────────────────────────────────────────

-- Can I refer, and what are my limits? Read-only; creates nothing.
create or replace function public.referral_my_status()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  v_uid uuid := auth.uid(); v_live text := public.referral__setting('referral_live', 'off'); v_kind text;
  r public.referral_referrers%rowtype; n_day int := 0; n_live int := 0;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  v_kind := public.referral__eligibility(v_uid);
  select * into r from public.referral_referrers where user_id = v_uid;
  if r.user_id is not null then
    select count(*) filter (where i.created_at > now() - interval '24 hours'),
           count(*) filter (where public.referral__eff_status(i.status, i.expires_at) in ('created', 'sent', 'opened', 'signed_up'))
      into n_day, n_live
      from public.referral_invites i where i.referrer_id = v_uid;
  end if;
  return jsonb_build_object(
    'ok', true,
    'live', v_live in ('campus', 'on'),
    'eligible', v_kind is not null and coalesce(r.status, 'active') = 'active',
    'kind', v_kind,
    'blocked', coalesce(r.status = 'blocked', false),
    'my_code', r.code,
    'valid_hours', public.referral__int('referral_valid_hours', 48, 1, 720),
    'friend_discount', public.referral__int('referral_friend_discount', 900, 1, 100000),
    'daily_cap', public.referral__int('referral_daily_invite_cap', 10, 1, 100),
    'invites_today', n_day,
    'live_cap', public.referral__int('referral_live_invite_cap', 20, 1, 200),
    'live_invites', n_live);
end; $fn$;

-- Invite a friend. Body: { friend_name, friend_phone?, friend_email? } (at least one contact; unknown keys refused).
-- Returns { ok, code } — code OK | NOT_LOGGED_IN | BAD_REQUEST | REFERRAL_OFF | NOT_ELIGIBLE | BLOCKED | BAD_NAME |
-- CONTACT_REQUIRED | BAD_PHONE | BAD_EMAIL | SELF_REFERRAL | DAILY_LIMIT | LIVE_LIMIT | RESEND_LIMIT | FRIEND_NOT_NEW.
-- The link token and the coupon code are NOT returned: they go only to the friend (sending = Phase 3).
create or replace function public.referral_create_invite(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_uid uuid := auth.uid(); v_kind text; v_ref public.referral_referrers%rowtype;
  v_name text; v_phone text; v_email text; v_raw text; v_self boolean; n int; i int;
  v_hours int; v_disc int; v_exp timestamptz; v_code text; v_token text; v_coupon uuid; v_id uuid;
  c_bad_name constant text := '[[:cntrl:]<>"`\\/@:0-9{}\[\]|$%^*=+~#&;]';
  c_email constant text := '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$';
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e
                 where e.key not in ('friend_name', 'friend_phone', 'friend_email')
                    or jsonb_typeof(e.value) not in ('string', 'null')) then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  v_kind := public.referral__eligibility(v_uid);
  if v_kind is null then
    return jsonb_build_object('ok', false, 'code',
      case when public.referral__setting('referral_live', 'off') in ('campus', 'on') then 'NOT_ELIGIBLE' else 'REFERRAL_OFF' end);
  end if;

  -- one create at a time per referrer, so the caps stay exact (lock order: referrer → phone → e-mail)
  perform pg_advisory_xact_lock(hashtextextended('referral:referrer:' || v_uid::text, 0));

  select * into v_ref from public.referral_referrers where user_id = v_uid;
  if v_ref.user_id is not null and v_ref.status = 'blocked' then
    return jsonb_build_object('ok', false, 'code', 'BLOCKED');
  end if;

  -- input
  v_name := btrim(regexp_replace(coalesce(p->>'friend_name', ''), '\s+', ' ', 'g'));
  if char_length(v_name) not between 1 and 80 or v_name ~ c_bad_name then
    return jsonb_build_object('ok', false, 'code', 'BAD_NAME');
  end if;
  v_raw := nullif(btrim(coalesce(p->>'friend_phone', '')), '');
  if v_raw is not null then
    if char_length(v_raw) > 20 then return jsonb_build_object('ok', false, 'code', 'BAD_PHONE'); end if;
    v_phone := public.comm__phone91(v_raw);
    if v_phone is null then return jsonb_build_object('ok', false, 'code', 'BAD_PHONE'); end if;
  end if;
  v_raw := nullif(lower(btrim(coalesce(p->>'friend_email', ''))), '');
  if v_raw is not null then
    if char_length(v_raw) > 254 or v_raw !~ c_email then return jsonb_build_object('ok', false, 'code', 'BAD_EMAIL'); end if;
    v_email := v_raw;
  end if;
  if v_phone is null and v_email is null then return jsonb_build_object('ok', false, 'code', 'CONTACT_REQUIRED'); end if;

  -- not yourself: compared with the referrer's own login, profile, lead and application contacts
  select exists (
           select 1 from auth.users u where u.id = v_uid
              and ((v_phone is not null and public.phone10(u.phone) = right(v_phone, 10)) or (v_email is not null and lower(u.email) = v_email))
           union all
           select 1 from public.profiles pr where pr.id = v_uid
              and ((v_phone is not null and public.phone10(pr.phone) = right(v_phone, 10)) or (v_email is not null and lower(pr.email) = v_email))
           union all
           select 1 from public.lead_manager lm where lm.lead_id = v_uid
              and ((v_phone is not null and public.phone10(lm.registered_mobile) = right(v_phone, 10)) or (v_email is not null and lower(lm.registered_email) = v_email))
           union all
           select 1 from public.application_manager am where am.lead_id = v_uid
              and ((v_phone is not null and public.phone10(am.registered_mobile) = right(v_phone, 10)) or (v_email is not null and lower(am.registered_email) = v_email)))
    into v_self;
  if v_self then return jsonb_build_object('ok', false, 'code', 'SELF_REFERRAL'); end if;

  -- caps
  select count(*) into n from public.referral_invites ri
   where ri.referrer_id = v_uid and ri.created_at > now() - interval '24 hours';
  if n >= public.referral__int('referral_daily_invite_cap', 10, 1, 100) then
    return jsonb_build_object('ok', false, 'code', 'DAILY_LIMIT');
  end if;
  select count(*) into n from public.referral_invites ri
   where ri.referrer_id = v_uid and public.referral__eff_status(ri.status, ri.expires_at) in ('created', 'sent', 'opened', 'signed_up');
  if n >= public.referral__int('referral_live_invite_cap', 20, 1, 200) then
    return jsonb_build_object('ok', false, 'code', 'LIVE_LIMIT');
  end if;

  -- one live invite per friend across all referrers (serialised per contact)
  if v_phone is not null then perform pg_advisory_xact_lock(hashtextextended('referral:friend:' || v_phone, 0)); end if;
  if v_email is not null then perform pg_advisory_xact_lock(hashtextextended('referral:friend:' || v_email, 0)); end if;

  if exists (select 1 from public.referral_invites ri
              where ((v_phone is not null and ri.friend_phone = v_phone) or (v_email is not null and ri.friend_email = v_email))
                and public.referral__eff_status(ri.status, ri.expires_at) in ('created', 'sent', 'opened', 'signed_up', 'paid', 'enrolled')) then
    return jsonb_build_object('ok', false, 'code', 'FRIEND_NOT_NEW');
  end if;

  -- the same referrer may re-invite a friend whose invite ended, up to referral_resend_limit times
  select count(*) into n from public.referral_invites ri
   where ri.referrer_id = v_uid
     and ((v_phone is not null and ri.friend_phone = v_phone) or (v_email is not null and ri.friend_email = v_email));
  if n > public.referral__int('referral_resend_limit', 1, 0, 5) then
    return jsonb_build_object('ok', false, 'code', 'RESEND_LIMIT');
  end if;

  if public.referral__setting('referral_new_lead_only', 'on') = 'on'
     and n = 0 and public.referral__known_contact(v_phone, v_email) then
    return jsonb_build_object('ok', false, 'code', 'FRIEND_NOT_NEW');
  end if;

  -- referrer row: made by the first invite; its kind follows today's eligibility
  if v_ref.user_id is null then
    for i in 1 .. 5 loop
      begin
        insert into public.referral_referrers (user_id, kind, code) values (v_uid, v_kind, public.referral__rand(8));
        exit;
      exception when unique_violation then
        if i = 5 then raise; end if;
      end;
    end loop;
  elsif v_ref.kind <> v_kind then
    update public.referral_referrers set kind = v_kind where user_id = v_uid;
  end if;

  -- the friend's own one-use coupon, ending with the invite; discount locked in now
  v_hours := public.referral__int('referral_valid_hours', 48, 1, 720);
  v_disc  := public.referral__int('referral_friend_discount', 900, 1, 100000);
  v_exp   := now() + make_interval(hours => v_hours);
  v_token := encode(extensions.gen_random_bytes(16), 'hex');
  for i in 1 .. 5 loop
    v_code := 'REF' || public.referral__rand(7);
    begin
      insert into public.vsat_coupons (code, coupon_type, discount_type, amount, valid_from, valid_to,
                                       max_uses, active, visible_at_checkout, note, created_by)
      values (v_code, 'referral', 'flat', v_disc, now(), v_exp, 1, true, false, 'Referral invite', v_uid)
      returning id into v_coupon;
      exit;
    exception when unique_violation then
      if i = 5 then raise; end if;
    end;
  end loop;

  insert into public.referral_invites (referrer_id, friend_name, friend_phone, friend_email, token,
                                       coupon_id, coupon_code, discount_amount, expires_at)
  values (v_uid, v_name, v_phone, v_email, v_token, v_coupon, v_code, v_disc, v_exp)
  returning id into v_id;
  update public.vsat_coupons set note = 'Referral invite ' || v_id::text where id = v_coupon;

  return jsonb_build_object('ok', true, 'code', 'OK', 'invite_id', v_id, 'expires_at', v_exp, 'discount', v_disc);
end; $fn$;

-- My referrals: totals, each friend (contact masked) and my rewards.
create or replace function public.referral_my_invites()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v jsonb;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  with inv as (
    select ri.*, public.referral__eff_status(ri.status, ri.expires_at) es
      from public.referral_invites ri where ri.referrer_id = v_uid
  )
  select jsonb_build_object(
    'ok', true,
    'totals', jsonb_build_object(
      'referred',  (select count(*) from inv),
      'live',      (select count(*) from inv where es in ('created', 'sent', 'opened', 'signed_up')),
      'signed_up', (select count(*) from inv where signed_up_at is not null),
      'paid',      (select count(*) from inv where es in ('paid', 'enrolled')),
      'enrolled',  (select count(*) from inv where es = 'enrolled'),
      'expired',   (select count(*) from inv where es = 'expired')),
    'invites', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', x.id, 'friend_name', x.friend_name,
               'contact', coalesce(public.comm__mask_phone(x.friend_phone), public.comm__mask_email(x.friend_email)),
               'status', x.es, 'expires_at', x.expires_at, 'created_at', x.created_at,
               'paid_at', x.paid_at, 'enrolled_at', x.enrolled_at) order by x.created_at desc)
        from (select * from inv order by created_at desc limit 200) x), '[]'::jsonb),
    'rewards', coalesce((
      select jsonb_agg(jsonb_build_object('label', w.reward_label, 'status', w.status,
                                          'earned_at', w.earned_at, 'sent_at', w.sent_at) order by w.earned_at desc)
        from public.referral_rewards w where w.referrer_id = v_uid and w.status <> 'cancelled'), '[]'::jsonb))
  into v;
  return v;
end; $fn$;

revoke all on function public.referral_my_status() from public, anon;
revoke all on function public.referral_create_invite(jsonb) from public, anon;
revoke all on function public.referral_my_invites() from public, anon;
grant execute on function public.referral_my_status() to authenticated;
grant execute on function public.referral_create_invite(jsonb) to authenticated;
grant execute on function public.referral_my_invites() to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. Admin functions (is_admin(); bad input → { ok:false, error })
-- ─────────────────────────────────────────────────────────────────────────────

-- every referral setting, with its default when the row is missing
create or replace function public.referral_admin_settings()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  return jsonb_build_object(
    'referral_live',             public.referral__setting('referral_live', 'off'),
    'referral_valid_hours',      public.referral__setting('referral_valid_hours', '48'),
    'referral_friend_discount',  public.referral__setting('referral_friend_discount', '900'),
    'referral_applicant_rule',   public.referral__setting('referral_applicant_rule', 'paid'),
    'referral_new_lead_only',    public.referral__setting('referral_new_lead_only', 'on'),
    'referral_resend_limit',     public.referral__setting('referral_resend_limit', '1'),
    'referral_daily_invite_cap', public.referral__setting('referral_daily_invite_cap', '10'),
    'referral_live_invite_cap',  public.referral__setting('referral_live_invite_cap', '20'));
end; $fn$;

-- { key, value }. A changed discount or validity applies to NEW invites only (each invite keeps its own coupon).
create or replace function public.referral_admin_setting_set(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_key text := p->>'key'; v_val text := lower(nullif(btrim(p->>'value'), '')); v_fee int; n int; ok boolean;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if v_key is null or v_key not in ('referral_live', 'referral_applicant_rule', 'referral_new_lead_only', 'referral_valid_hours',
                                    'referral_friend_discount', 'referral_resend_limit', 'referral_daily_invite_cap',
                                    'referral_live_invite_cap') then
    return jsonb_build_object('ok', false, 'error', 'bad_key');
  end if;
  if v_val is null then return jsonb_build_object('ok', false, 'error', 'bad_value'); end if;
  if v_key = 'referral_live' then ok := v_val in ('off', 'campus', 'on');
  elsif v_key = 'referral_applicant_rule' then ok := v_val in ('paid', 'registered');
  elsif v_key = 'referral_new_lead_only' then ok := v_val in ('on', 'off');
  elsif v_val !~ '^[0-9]{1,7}$' then ok := false;
  else
    n := v_val::int;
    v_fee := public.referral__int('vsat_fee', 1000, 1, 1000000);
    ok := case v_key
      when 'referral_valid_hours'      then n between 1 and 720
      when 'referral_friend_discount'  then n between 1 and v_fee
      when 'referral_resend_limit'     then n between 0 and 5
      when 'referral_daily_invite_cap' then n between 1 and 100
      when 'referral_live_invite_cap'  then n between 1 and 200 end;
    v_val := n::text;  -- "048" -> "48"
  end if;
  if not coalesce(ok, false) then return jsonb_build_object('ok', false, 'error', 'bad_value'); end if;
  insert into public.app_flags (key, value, updated_at, updated_by)
  values (v_key, v_val, now(), coalesce(auth.uid()::text, 'admin'))
  on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at, updated_by = excluded.updated_by;
  return jsonb_build_object('ok', true, 'key', v_key, 'value', v_val);
end; $fn$;

-- campus list: { search?, limit?, offset? }
create or replace function public.referral_admin_campus_list(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  v_s text := lower(nullif(btrim(coalesce(p->>'search', '')), ''));
  v_lim int := case when p->>'limit' ~ '^[0-9]{1,4}$' then least(greatest((p->>'limit')::int, 1), 1000) else 200 end;
  v_off int := case when p->>'offset' ~ '^[0-9]{1,6}$' then (p->>'offset')::int else 0 end;
  v jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  with f as (
    select c.* from public.referral_campus_students c
     where v_s is null or position(v_s in c.email) > 0 or position(v_s in lower(coalesce(c.full_name, ''))) > 0
  )
  select jsonb_build_object(
    'ok', true,
    'total', (select count(*) from f),
    'rows', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'email', x.email, 'full_name', x.full_name,
                                                          'campus', x.campus, 'added_at', x.added_at) order by x.email)
                        from (select * from f order by email limit v_lim offset v_off) x), '[]'::jsonb))
  into v;
  return v;
end; $fn$;

-- { rows: [ { email, full_name?, campus? } ] } — up to 5000 rows; adds new e-mails, updates name/campus of known ones
create or replace function public.referral_admin_campus_import(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  r jsonb; v_email text; v_name text; v_campus text; v_new boolean; n_ins int := 0; n_upd int := 0; idx int := 0;
  bad jsonb := '[]'::jsonb;
  c_email constant text := '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$';
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p->'rows') <> 'array' then return jsonb_build_object('ok', false, 'error', 'missing_rows'); end if;
  if jsonb_array_length(p->'rows') > 5000 then return jsonb_build_object('ok', false, 'error', 'too_many_rows'); end if;
  for r in select value from jsonb_array_elements(p->'rows') loop
    idx := idx + 1;
    if jsonb_typeof(r) <> 'object' then
      bad := bad || jsonb_build_object('row', idx, 'reason', 'not_an_object'); continue;
    end if;
    v_email := lower(btrim(coalesce(r->>'email', '')));
    if char_length(v_email) > 254 or v_email !~ c_email then
      bad := bad || jsonb_build_object('row', idx, 'email', left(v_email, 80), 'reason', 'bad_email'); continue;
    end if;
    v_name := left(nullif(btrim(coalesce(r->>'full_name', '')), ''), 120);
    v_campus := left(nullif(btrim(coalesce(r->>'campus', '')), ''), 60);
    insert into public.referral_campus_students (email, full_name, campus, added_by)
    values (v_email, v_name, v_campus, auth.uid())
    on conflict (email) do update
      set full_name = coalesce(excluded.full_name, public.referral_campus_students.full_name),
          campus    = coalesce(excluded.campus, public.referral_campus_students.campus)
    returning (xmax = 0) into v_new;
    if v_new then n_ins := n_ins + 1; else n_upd := n_upd + 1; end if;
  end loop;
  return jsonb_build_object('ok', true, 'inserted', n_ins, 'updated', n_upd, 'invalid', bad);
end; $fn$;

-- { ids: [uuid] } — removing a student stops NEW invites; invites already sent stay valid
create or replace function public.referral_admin_campus_remove(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_ids uuid[]; n int;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p->'ids') <> 'array' then return jsonb_build_object('ok', false, 'error', 'missing_ids'); end if;
  begin
    select array_agg(x::uuid) into v_ids from jsonb_array_elements_text(p->'ids') x;
  exception when others then return jsonb_build_object('ok', false, 'error', 'bad_id'); end;
  delete from public.referral_campus_students where id = any (coalesce(v_ids, '{}'));
  get diagnostics n = row_count;
  return jsonb_build_object('ok', true, 'removed', n);
end; $fn$;

-- referrers with live counts: { search?, kind?, status?, limit?, offset? }
create or replace function public.referral_admin_referrers(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  v_s text := lower(nullif(btrim(coalesce(p->>'search', '')), ''));
  v_kind text := nullif(p->>'kind', ''); v_status text := nullif(p->>'status', '');
  v_lim int := case when p->>'limit' ~ '^[0-9]{1,4}$' then least(greatest((p->>'limit')::int, 1), 500) else 100 end;
  v_off int := case when p->>'offset' ~ '^[0-9]{1,6}$' then (p->>'offset')::int else 0 end;
  v jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  with agg as (
    select ri.referrer_id,
           count(*) invites,
           count(*) filter (where public.referral__eff_status(ri.status, ri.expires_at) in ('created', 'sent', 'opened', 'signed_up')) live,
           count(*) filter (where ri.signed_up_at is not null) signed_up,
           count(*) filter (where ri.status in ('paid', 'enrolled')) paid,
           count(*) filter (where ri.status = 'enrolled') enrolled,
           count(*) filter (where public.referral__eff_status(ri.status, ri.expires_at) = 'expired') expired,
           max(ri.created_at) last_invite_at
      from public.referral_invites ri group by ri.referrer_id
  ), rw as (
    select w.referrer_id,
           count(*) filter (where w.status = 'earned') earned,
           count(*) filter (where w.status = 'approved') approved,
           count(*) filter (where w.status = 'sent') sent,
           coalesce(sum(w.reward_value) filter (where w.status in ('approved', 'sent')), 0) cost
      from public.referral_rewards w group by w.referrer_id
  ), f as (
    select r.*, u.email, u.phone,
           coalesce(pr.full_name, (select am.registered_name from public.application_manager am where am.lead_id = r.user_id limit 1)) full_name
      from public.referral_referrers r
      left join auth.users u on u.id = r.user_id
      left join public.profiles pr on pr.id = r.user_id
     where (v_kind is null or r.kind = v_kind) and (v_status is null or r.status = v_status)
  ), g as (
    select * from f
     where v_s is null or position(v_s in lower(coalesce(f.full_name, ''))) > 0
        or position(v_s in lower(coalesce(f.email, ''))) > 0 or position(v_s in lower(f.code)) > 0
  )
  select jsonb_build_object(
    'ok', true,
    'total', (select count(*) from g),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object(
               'user_id', x.user_id, 'full_name', x.full_name, 'email', x.email, 'phone', x.phone,
               'kind', x.kind, 'code', x.code, 'status', x.status, 'status_reason', x.status_reason,
               'created_at', x.created_at, 'last_invite_at', a.last_invite_at,
               'invites', coalesce(a.invites, 0), 'live', coalesce(a.live, 0), 'signed_up', coalesce(a.signed_up, 0),
               'paid', coalesce(a.paid, 0), 'enrolled', coalesce(a.enrolled, 0), 'expired', coalesce(a.expired, 0),
               'rewards_earned', coalesce(w.earned, 0), 'rewards_approved', coalesce(w.approved, 0),
               'rewards_sent', coalesce(w.sent, 0), 'reward_cost', coalesce(w.cost, 0)) order by x.created_at desc)
        from (select * from g order by created_at desc limit v_lim offset v_off) x
        left join agg a on a.referrer_id = x.user_id
        left join rw w on w.referrer_id = x.user_id), '[]'::jsonb))
  into v;
  return v;
end; $fn$;

-- invites, full contact details: { referrer_id?, status?, search?, limit?, offset? }; status may be 'expired'
create or replace function public.referral_admin_invites(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  v_ref uuid; v_status text := nullif(p->>'status', '');
  v_s text := lower(nullif(btrim(coalesce(p->>'search', '')), ''));
  v_lim int := case when p->>'limit' ~ '^[0-9]{1,4}$' then least(greatest((p->>'limit')::int, 1), 500) else 100 end;
  v_off int := case when p->>'offset' ~ '^[0-9]{1,6}$' then (p->>'offset')::int else 0 end;
  v jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  begin v_ref := nullif(p->>'referrer_id', '')::uuid;
  exception when others then return jsonb_build_object('ok', false, 'error', 'bad_referrer_id'); end;
  with f as (
    select ri.*, public.referral__eff_status(ri.status, ri.expires_at) es, r.code referrer_code,
           coalesce(pr.full_name, u.email) referrer_name
      from public.referral_invites ri
      join public.referral_referrers r on r.user_id = ri.referrer_id
      left join public.profiles pr on pr.id = ri.referrer_id
      left join auth.users u on u.id = ri.referrer_id
     where (v_ref is null or ri.referrer_id = v_ref)
  ), g as (
    select * from f
     where (v_status is null or f.es = v_status)
       and (v_s is null or position(v_s in lower(f.friend_name)) > 0 or position(v_s in coalesce(f.friend_phone, '')) > 0
            or position(v_s in coalesce(f.friend_email, '')) > 0 or position(v_s in lower(f.coupon_code)) > 0)
  )
  select jsonb_build_object(
    'ok', true,
    'total', (select count(*) from g),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', x.id, 'referrer_id', x.referrer_id, 'referrer_name', x.referrer_name, 'referrer_code', x.referrer_code,
               'friend_name', x.friend_name, 'friend_phone', x.friend_phone, 'friend_email', x.friend_email,
               'coupon_code', x.coupon_code, 'discount', x.discount_amount, 'status', x.es, 'send_status', x.send_status,
               'expires_at', x.expires_at, 'created_at', x.created_at, 'opened_at', x.opened_at,
               'signed_up_at', x.signed_up_at, 'paid_at', x.paid_at, 'enrolled_at', x.enrolled_at,
               'cancelled_at', x.cancelled_at, 'cancel_reason', x.cancel_reason) order by x.created_at desc)
        from (select * from g order by created_at desc limit v_lim offset v_off) x), '[]'::jsonb))
  into v;
  return v;
end; $fn$;

-- { user_id, status: active|blocked, reason? } — blocking also cancels the referrer's open invites and switches off their coupons
create or replace function public.referral_admin_set_referrer(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_uid uuid; v_status text := p->>'status'; v_reason text := left(nullif(btrim(coalesce(p->>'reason', '')), ''), 300); n int := 0;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  begin v_uid := (p->>'user_id')::uuid; exception when others then return jsonb_build_object('ok', false, 'error', 'bad_user_id'); end;
  if v_status is null or v_status not in ('active', 'blocked') then return jsonb_build_object('ok', false, 'error', 'bad_status'); end if;
  update public.referral_referrers
     set status = v_status, status_reason = v_reason, status_by = auth.uid(), status_at = now()
   where user_id = v_uid;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if v_status = 'blocked' then
    with c as (
      update public.referral_invites ri
         set status = 'cancelled', cancelled_at = now(), cancel_reason = 'referrer_blocked'
       where ri.referrer_id = v_uid and public.referral__eff_status(ri.status, ri.expires_at) in ('created', 'sent', 'opened', 'signed_up')
      returning ri.coupon_id
    )
    update public.vsat_coupons vc set active = false from c where vc.id = c.coupon_id;
    get diagnostics n = row_count;
  end if;
  return jsonb_build_object('ok', true, 'status', v_status, 'cancelled_invites', n);
end; $fn$;

-- the reward menu, active first
create or replace function public.referral_admin_slabs()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', s.id, 'kind', s.kind, 'threshold', s.threshold, 'reward_label', s.reward_label,
                                        'reward_value', s.reward_value, 'active', s.active, 'updated_at', s.updated_at)
                     order by s.active desc, s.kind, s.threshold nulls first)
      from public.referral_slabs s), '[]'::jsonb);
end; $fn$;

-- { id?, kind, threshold?, reward_label, reward_value?, active? } — creates without id, updates with id (switch off = active false)
create or replace function public.referral_admin_slab_save(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_id uuid; v_kind text := p->>'kind'; v_thr int; v_label text := btrim(coalesce(p->>'reward_label', ''));
  v_val numeric; v_active boolean;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  begin
    v_active := coalesce(nullif(p->>'active', '')::boolean, true);
    v_id := nullif(p->>'id', '')::uuid;
    v_thr := nullif(p->>'threshold', '')::int;
    v_val := nullif(p->>'reward_value', '')::numeric;
  exception when others then return jsonb_build_object('ok', false, 'error', 'bad_value'); end;
  if v_kind is null or v_kind not in ('each_paid', 'paid_milestone', 'each_enrolled') then return jsonb_build_object('ok', false, 'error', 'bad_kind'); end if;
  if v_kind = 'paid_milestone' and (v_thr is null or v_thr not between 1 and 1000) then return jsonb_build_object('ok', false, 'error', 'bad_threshold'); end if;
  if v_kind <> 'paid_milestone' then v_thr := null; end if;
  if char_length(v_label) not between 1 and 120 then return jsonb_build_object('ok', false, 'error', 'bad_label'); end if;
  if v_val is not null and v_val < 0 then return jsonb_build_object('ok', false, 'error', 'bad_value'); end if;
  begin
    if v_id is null then
      insert into public.referral_slabs (kind, threshold, reward_label, reward_value, active, created_by)
      values (v_kind, v_thr, v_label, v_val, v_active, auth.uid()) returning id into v_id;
    else
      update public.referral_slabs set kind = v_kind, threshold = v_thr, reward_label = v_label, reward_value = v_val,
                                       active = v_active, updated_at = now()
       where id = v_id;
      if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
    end if;
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'duplicate_slab');
  end;
  return jsonb_build_object('ok', true, 'id', v_id);
end; $fn$;

-- rewards queue: { status?, referrer_id?, limit?, offset? }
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
    select w.*, r.code referrer_code, coalesce(pr.full_name, u.email) referrer_name, ri.friend_name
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
               'friend_name', x.friend_name, 'reward_label', x.reward_label, 'reward_value', x.reward_value,
               'status', x.status, 'note', x.note, 'earned_at', x.earned_at, 'approved_at', x.approved_at,
               'sent_at', x.sent_at, 'cancelled_at', x.cancelled_at) order by x.earned_at desc)
        from (select * from f where v_status is null or f.status = v_status order by earned_at desc limit v_lim offset v_off) x),
      '[]'::jsonb))
  into v;
  return v;
end; $fn$;

-- { id, status: approved|sent|cancelled, note? } — earned → approved | cancelled; approved → sent | cancelled; sent and cancelled are final
create or replace function public.referral_admin_reward_set(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_id uuid; v_to text := p->>'status'; v_from text; v_note text := left(nullif(btrim(coalesce(p->>'note', '')), ''), 500);
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  begin v_id := (p->>'id')::uuid; exception when others then return jsonb_build_object('ok', false, 'error', 'bad_id'); end;
  select status into v_from from public.referral_rewards where id = v_id for update;
  if v_from is null then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not ((v_from = 'earned' and v_to in ('approved', 'cancelled')) or (v_from = 'approved' and v_to in ('sent', 'cancelled'))) then
    return jsonb_build_object('ok', false, 'error', 'bad_transition', 'from', v_from);
  end if;
  update public.referral_rewards set
    status       = v_to,
    note         = coalesce(v_note, note),
    approved_at  = case when v_to = 'approved' then now() else approved_at end,
    approved_by  = case when v_to = 'approved' then auth.uid() else approved_by end,
    sent_at      = case when v_to = 'sent' then now() else sent_at end,
    sent_by      = case when v_to = 'sent' then auth.uid() else sent_by end,
    cancelled_at = case when v_to = 'cancelled' then now() else cancelled_at end,
    cancelled_by = case when v_to = 'cancelled' then auth.uid() else cancelled_by end
  where id = v_id;
  return jsonb_build_object('ok', true, 'status', v_to);
end; $fn$;

revoke all on function public.referral_admin_settings() from public, anon;
revoke all on function public.referral_admin_setting_set(jsonb) from public, anon;
revoke all on function public.referral_admin_campus_list(jsonb) from public, anon;
revoke all on function public.referral_admin_campus_import(jsonb) from public, anon;
revoke all on function public.referral_admin_campus_remove(jsonb) from public, anon;
revoke all on function public.referral_admin_referrers(jsonb) from public, anon;
revoke all on function public.referral_admin_invites(jsonb) from public, anon;
revoke all on function public.referral_admin_set_referrer(jsonb) from public, anon;
revoke all on function public.referral_admin_slabs() from public, anon;
revoke all on function public.referral_admin_slab_save(jsonb) from public, anon;
revoke all on function public.referral_admin_rewards(jsonb) from public, anon;
revoke all on function public.referral_admin_reward_set(jsonb) from public, anon;
grant execute on function public.referral_admin_settings() to authenticated;
grant execute on function public.referral_admin_setting_set(jsonb) to authenticated;
grant execute on function public.referral_admin_campus_list(jsonb) to authenticated;
grant execute on function public.referral_admin_campus_import(jsonb) to authenticated;
grant execute on function public.referral_admin_campus_remove(jsonb) to authenticated;
grant execute on function public.referral_admin_referrers(jsonb) to authenticated;
grant execute on function public.referral_admin_invites(jsonb) to authenticated;
grant execute on function public.referral_admin_set_referrer(jsonb) to authenticated;
grant execute on function public.referral_admin_slabs() to authenticated;
grant execute on function public.referral_admin_slab_save(jsonb) to authenticated;
grant execute on function public.referral_admin_rewards(jsonb) to authenticated;
grant execute on function public.referral_admin_reward_set(jsonb) to authenticated;
