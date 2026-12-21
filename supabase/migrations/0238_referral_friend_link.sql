-- 0238 · Referral Program — Phase 4: the friend's link and the referral code at checkout. STAGING FIRST.
--
-- Plan: "Referral Program on Vedam One: discussion notes and roadmap", Phase 4 + the loophole table.
-- New functions only (no table or column changes). Both are for the SERVER (service_role); browsers never call them.
--
--   referral_link_open(p)   {token, bot?}           /r/<token> opened → the invite's state (never the code or contact).
--                                                     A human open moves created|sent → opened (bots/link previews don't).
--   referral_coupon_for(p)  {user_id, code|token}   may THIS logged-in user use this referral code? If yes, the coupon
--                                                     (+ who referred, when it ends) and the invite is bound to the user.
--
-- Who may use a referral code (all checked here, never in the browser):
--   · the invite is live (not cancelled / paid / enrolled / expired), its coupon is active, in date and unused,
--     the referrer is not blocked and referral_live is not 'off';
--   · the user is not the referrer and has not paid for the VSAT (D4);
--   · the invite is already bound to this user, OR the user's VERIFIED login phone = the invited phone, OR the user's
--     VERIFIED login e-mail = the invited e-mail, OR (e-mail-only invite, opened through its link) the first logged-in
--     account claims it. A pasted code never claims an e-mail-only invite: the e-mail must match.
--   On success the invite is bound (friend_user_id) and moves to signed_up.
--
-- Cost: one unique-index lookup (token or coupon_code) + the invite row locked FOR UPDATE (two accounts racing for an
-- e-mail-only invite: the second waits and then sees the first one's binding) + primary-key reads. O(log n).
--
-- Rollback: supabase/rollback/0238_referral_friend_link_down.sql

-- 1 · /r/<token> opened
create or replace function public.referral_link_open(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_token text := lower(btrim(coalesce(p->>'token', '')));
  v_bot   boolean := coalesce(p->>'bot', '') = 'true';
  r       record;
  v_eff   text;
begin
  if p is null or jsonb_typeof(p) <> 'object' or v_token !~ '^[0-9a-f]{32}$' then
    return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
  end if;
  if public.referral__setting('referral_live', 'off') not in ('campus', 'on') then
    return jsonb_build_object('ok', false, 'code', 'CLOSED');
  end if;

  select i.id, i.status, i.expires_at, i.referrer_id into r
    from public.referral_invites i where i.token = v_token for update;
  if not found then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;

  v_eff := public.referral__eff_status(r.status, r.expires_at);
  if v_eff = 'cancelled' or exists (select 1 from public.referral_referrers x where x.user_id = r.referrer_id and x.status = 'blocked') then
    return jsonb_build_object('ok', false, 'code', 'CANCELLED');
  end if;
  if v_eff = 'expired' then return jsonb_build_object('ok', false, 'code', 'EXPIRED'); end if;
  if v_eff in ('paid', 'enrolled') then return jsonb_build_object('ok', false, 'code', 'USED'); end if;

  if not v_bot and r.status in ('created', 'sent') then
    update public.referral_invites set status = 'opened', opened_at = coalesce(opened_at, now()) where id = r.id;
  end if;
  return jsonb_build_object('ok', true, 'code', 'OK', 'expires_at', r.expires_at);
end; $fn$;

-- 2 · may this user use this referral code?
create or replace function public.referral_coupon_for(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_uid   uuid;
  v_code  text := upper(btrim(coalesce(p->>'code', '')));
  v_token text := lower(btrim(coalesce(p->>'token', '')));
  v_via_link boolean;
  r       record;
  c       record;
  v_eff   text;
  v_phone text;
  v_email text;
  v_match boolean;
begin
  if p is null or jsonb_typeof(p) <> 'object' then return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST'); end if;
  if exists (select 1 from jsonb_object_keys(p) k where k not in ('user_id', 'code', 'token')) then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  begin v_uid := (p->>'user_id')::uuid; exception when others then v_uid := null; end;
  if v_uid is null or not exists (select 1 from auth.users u where u.id = v_uid) then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  -- exactly one of code / token, each in its own shape
  if (v_code <> '') = (v_token <> '') then return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST'); end if;
  if v_code <> '' and v_code !~ '^REF[A-Z2-9]{7}$' then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;
  if v_token <> '' and v_token !~ '^[0-9a-f]{32}$' then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;
  v_via_link := v_token <> '';

  if public.referral__setting('referral_live', 'off') not in ('campus', 'on') then
    return jsonb_build_object('ok', false, 'code', 'CLOSED');
  end if;

  select i.* into r from public.referral_invites i
   where (v_via_link and i.token = v_token) or (not v_via_link and i.coupon_code = v_code)
   for update;
  if not found then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;

  v_eff := public.referral__eff_status(r.status, r.expires_at);
  if v_eff = 'cancelled' or exists (select 1 from public.referral_referrers x where x.user_id = r.referrer_id and x.status = 'blocked') then
    return jsonb_build_object('ok', false, 'code', 'CANCELLED');
  end if;
  if v_eff = 'expired' then return jsonb_build_object('ok', false, 'code', 'EXPIRED'); end if;
  if v_eff in ('paid', 'enrolled') then return jsonb_build_object('ok', false, 'code', 'USED'); end if;

  select vc.code, vc.amount, vc.discount_type, vc.active, vc.valid_from, vc.valid_to, vc.max_uses, vc.used_count into c
    from public.vsat_coupons vc where vc.id = r.coupon_id and vc.coupon_type = 'referral';
  if not found or not c.active then return jsonb_build_object('ok', false, 'code', 'CANCELLED'); end if;
  if c.valid_to is not null and c.valid_to <= now() then return jsonb_build_object('ok', false, 'code', 'EXPIRED'); end if;
  if c.valid_from is not null and c.valid_from > now() then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;
  if c.max_uses is not null and c.used_count >= c.max_uses then return jsonb_build_object('ok', false, 'code', 'USED'); end if;

  if v_uid = r.referrer_id then return jsonb_build_object('ok', false, 'code', 'SELF'); end if;
  if exists (select 1 from public.vsat_payments vp where vp.lead_id = v_uid) then
    return jsonb_build_object('ok', false, 'code', 'ALREADY_PAID');
  end if;

  if r.friend_user_id is not null then
    v_match := r.friend_user_id = v_uid;
  else
    select regexp_replace(coalesce(u.phone, ''), '\D', '', 'g') into v_phone
      from auth.users u where u.id = v_uid and u.phone_confirmed_at is not null;
    select lower(btrim(u.email)) into v_email
      from auth.users u where u.id = v_uid and u.email_confirmed_at is not null;
    v_match := (r.friend_phone is not null and v_phone = r.friend_phone)
            or (r.friend_email is not null and v_email = r.friend_email)
            or (r.friend_phone is null and r.friend_email is not null and v_via_link);
  end if;
  if not coalesce(v_match, false) then return jsonb_build_object('ok', false, 'code', 'NOT_YOURS'); end if;

  update public.referral_invites
     set friend_user_id = v_uid,
         status = case when status in ('created', 'sent', 'opened') then 'signed_up' else status end,
         signed_up_at = coalesce(signed_up_at, now())
   where id = r.id;

  return jsonb_build_object(
    'ok', true, 'code', 'OK',
    'invite_id', r.id,
    'coupon_code', c.code,
    'amount', c.amount,
    'discount_type', c.discount_type,
    'expires_at', least(r.expires_at, coalesce(c.valid_to, r.expires_at)),
    'referrer_name', public.referral__display_name(r.referrer_id));
end; $fn$;

revoke all on function public.referral_link_open(jsonb)  from public, anon, authenticated;
revoke all on function public.referral_coupon_for(jsonb) from public, anon, authenticated;
grant execute on function public.referral_link_open(jsonb)  to service_role;
grant execute on function public.referral_coupon_for(jsonb) to service_role;
