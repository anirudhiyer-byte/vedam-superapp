-- Rollback of 0234_referral_decisions: puts back the 0231/0232 function bodies and the 0231 seeds.
-- Settings are reverted only if 0234 set them and nobody changed them afterwards.

update public.app_flags set value = '900', updated_at = now(), updated_by = 'migration 0231'
 where key = 'referral_friend_discount' and value = '800' and updated_by = 'migration 0234';
update public.app_flags set value = 'on', updated_at = now(), updated_by = 'migration 0231'
 where key = 'referral_new_lead_only' and value = 'off' and updated_by = 'migration 0234';

create or replace function public.referral__invite_core(p jsonb)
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

drop function if exists public.referral__friend_paid(text, text);
