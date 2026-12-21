-- Referral Program · Phase 1 · database tests for migration 0231 — STAGING ONLY
--
-- How to run: apply 0231 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays (settings included).
-- Fake data only: @example.invalid e-mails, phones 60000001xx / 6000000150 / 600000000x. Refuses to run unless
-- app_flags.environment = 'staging'.
-- Logged-in calls are simulated the way PostgREST does it: SET ROLE authenticated + request.jwt.claims {"sub": <uid>}.

-- ── helpers (session-temporary) ────────────────────────────────────────────────
create or replace function pg_temp.mk_user(p_email text, p_phone text default null, p_confirmed boolean default true)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, phone, aud, role, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
  values (v, p_email, p_phone, 'authenticated', 'authenticated', case when p_confirmed then now() end,
          case when p_phone is not null then now() end, '{}'::jsonb);
  insert into public.profiles (id, email, phone) values (v, p_email, p_phone)
  on conflict (id) do update set email = excluded.email, phone = excluded.phone;
  return v;
end $$;

create or replace function pg_temp.mk_paid(p_uid uuid)
returns void language sql as $$
  insert into public.lead_manager (lead_id) values (p_uid) on conflict (lead_id) do nothing;
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount)
  values (p_uid, now(), 'ZZREF-' || p_uid::text, 'cashfree', 1000);
$$;

create or replace function pg_temp.mk_vsatreg(p_uid uuid, p_email text)
returns void language sql as $$
  insert into public.vsat_registrations (user_id, full_name, email, registered, registered_at, signup_at)
  values (p_uid, 'ZZREF Reg', p_email, true, now(), now());
$$;

create or replace function pg_temp.flag(p_key text, p_val text)
returns void language sql as $$
  insert into public.app_flags (key, value, updated_by) values (p_key, p_val, 'db-test')
  on conflict (key) do update set value = excluded.value, updated_at = now(), updated_by = 'db-test';
$$;

-- run SQL as a logged-in user (or as anon); an error comes back as {"sqlstate": ...}
create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    set local role anon;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate);
end $$;

create or replace function pg_temp.inv(p_uid uuid, p_body jsonb)
returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.referral_create_invite(%L::jsonb)', p_body::text));
$$;

create or replace function pg_temp.adm(p_uid uuid, p_fn text, p_body jsonb default null)
returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, case when p_body is null then format('select to_jsonb(public.%I())', p_fn)
                                     else format('select to_jsonb(public.%I(%L::jsonb))', p_fn, p_body::text) end);
$$;

create or replace function pg_temp.friend(p_name text, p_phone text)
returns jsonb language sql as $$ select jsonb_build_object('friend_name', p_name, 'friend_phone', p_phone); $$;

-- ── the tests ──────────────────────────────────────────────────────────────────
create or replace function pg_temp.run_referral_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; camp uuid; campu uuid; paid uuid; paid2 uuid; reg uuid; nonev uuid; known uuid;
  r jsonb; r2 jsonb; n int; n2 int; s text; v_id uuid; v_id2 uuid; v_rw uuid; ok boolean;
  i public.referral_invites%rowtype; c public.vsat_coupons%rowtype;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    adm   := pg_temp.mk_user('zzref-adm@example.invalid',   '+916000000001');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    camp  := pg_temp.mk_user('zzref-camp@example.invalid',  '+916000000002');
    paid  := pg_temp.mk_user('zzref-paid@example.invalid',  '+916000000003');  perform pg_temp.mk_paid(paid);
    campu := pg_temp.mk_user('zzref-campu@example.invalid', '+916000000004', false);
    reg   := pg_temp.mk_user('zzref-reg@example.invalid',   '+916000000005');  perform pg_temp.mk_vsatreg(reg, 'zzref-reg@example.invalid');
    paid2 := pg_temp.mk_user('zzref-paid2@example.invalid', '+916000000006');  perform pg_temp.mk_paid(paid2);
    nonev := pg_temp.mk_user('zzref-none@example.invalid',  '+916000000007');
    known := pg_temp.mk_user('zzref-known@example.invalid', '+916000000150');
    perform pg_temp.flag('referral_new_lead_only', 'on');
    perform pg_temp.flag('referral_applicant_rule', 'paid');
    perform pg_temp.flag('referral_resend_limit', '1');
    perform pg_temp.flag('referral_daily_invite_cap', '10');
    perform pg_temp.flag('referral_live_invite_cap', '20');
    perform pg_temp.flag('referral_valid_hours', '48');
    perform pg_temp.flag('referral_friend_discount', '900');

    -- 0 · test friends are really unknown on this database
    select count(*) into n from unnest(array['916000000101','916000000102','916000000111','916000000112','916000000113',
                                             '916000000120','916000000121']) f where public.referral__known_contact(f, null);
    t_name := t_name || text '0 test friend phones are not already known'; t_det := t_det || ('known=' || n); t_pass := t_pass || (n = 0);

    -- 1 · access
    r := pg_temp.call_as(null, 'select public.referral_create_invite(''{}''::jsonb)', true);
    t_name := t_name || text '1a anon cannot call referral_create_invite'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(paid, 'select to_jsonb(count(*)) from public.referral_invites');
    t_name := t_name || text '1b a logged-in user cannot read referral_invites directly'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(paid, 'select to_jsonb(public.referral__eligibility(auth.uid()))');
    t_name := t_name || text '1c a logged-in user cannot call a private helper'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.adm(paid, 'referral_admin_settings');
    t_name := t_name || text '1d a non-admin cannot call admin functions'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    select count(*) into n from public.app_flags where key like 'referral\_%';
    t_name := t_name || text '1e the 8 referral settings exist'; t_det := t_det || ('rows=' || n); t_pass := t_pass || (n = 8);

    -- 2 · switch OFF
    perform pg_temp.flag('referral_live', 'off');
    r := pg_temp.inv(camp, pg_temp.friend('Friend Off', '6000000101'));
    r2 := pg_temp.call_as(camp, 'select public.referral_my_status()');
    t_name := t_name || text '2 feature off: REFERRAL_OFF and status live=false'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || (r->>'code' = 'REFERRAL_OFF' and (r2->>'live')::boolean = false and (r2->>'eligible')::boolean = false);

    -- 3 · campus list import (e-mail normalised, bad rows reported)
    r := pg_temp.adm(adm, 'referral_admin_campus_import', jsonb_build_object('rows', jsonb_build_array(
           jsonb_build_object('email', ' ZZREF-Camp@Example.Invalid ', 'full_name', 'Camp One', 'campus', 'Pune'),
           jsonb_build_object('email', 'zzref-campu@example.invalid'),
           jsonb_build_object('email', 'not-an-email'))));
    select count(*) into n from public.referral_campus_students where email in ('zzref-camp@example.invalid', 'zzref-campu@example.invalid');
    t_name := t_name || text '3 campus import: 2 added (lower-cased), 1 invalid'; t_det := t_det || (r::text || ' rows=' || n);
    t_pass := t_pass || ((r->>'inserted')::int = 2 and jsonb_array_length(r->'invalid') = 1 and n = 2);

    -- 4 · pilot mode (campus only)
    perform pg_temp.flag('referral_live', 'campus');
    r := pg_temp.call_as(camp, 'select public.referral_my_status()');
    t_name := t_name || text '4a campus mode: listed student with verified e-mail is eligible (campus)'; t_det := t_det || r::text;
    t_pass := t_pass || ((r->>'eligible')::boolean and r->>'kind' = 'campus');
    r := pg_temp.inv(paid, pg_temp.friend('Friend A', '6000000101'));
    t_name := t_name || text '4b campus mode: a paid applicant is NOT_ELIGIBLE'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'NOT_ELIGIBLE');
    r := pg_temp.inv(campu, pg_temp.friend('Friend A', '6000000101'));
    t_name := t_name || text '4c listed e-mail but not verified: NOT_ELIGIBLE'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'NOT_ELIGIBLE');

    -- 5 · open to applicants
    perform pg_temp.flag('referral_live', 'on');
    r := pg_temp.inv(paid, jsonb_build_object('friend_name', 'Friend One', 'friend_phone', '+91 60000 00101'));
    v_id := (r->>'invite_id')::uuid;
    select * into i from public.referral_invites where id = v_id;
    select * into c from public.vsat_coupons where id = i.coupon_id;
    t_name := t_name || text '5a paid applicant invites: OK, no token or code in the reply'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'code' = 'OK' and not (r ? 'token') and not (r ? 'coupon_code') and (r->>'discount')::int = 900);
    t_name := t_name || text '5b invite row: phone normalised, status created, 48 h expiry'; t_det := t_det || coalesce(i.friend_phone || ' ' || i.status || ' ' || i.expires_at::text, 'no row');
    t_pass := t_pass || (i.friend_phone = '916000000101' and i.status = 'created' and i.expires_at = now() + interval '48 hours' and i.token ~ '^[0-9a-f]{32}$');
    t_name := t_name || text '5c own coupon: type referral, 1 use, ₹900, ends with the invite'; t_det := t_det || coalesce(c.code || ' ' || c.coupon_type || ' ' || c.max_uses || ' ' || c.amount, 'no coupon');
    t_pass := t_pass || (c.coupon_type = 'referral' and c.max_uses = 1 and c.amount = 900 and c.active and c.valid_to = i.expires_at
                         and c.code = i.coupon_code and c.code ~ '^REF[A-Z2-9]{7}$');
    select count(*) into n from public.referral_referrers where user_id = paid and kind = 'applicant' and code ~ '^[A-Z2-9]{8}$';
    t_name := t_name || text '5d first invite creates the referrer row'; t_det := t_det || ('rows=' || n); t_pass := t_pass || (n = 1);
    r := pg_temp.adm(adm, 'vsat_coupon_list');
    select count(*) into n from jsonb_array_elements(r) e where e->>'code' = c.code;
    t_name := t_name || text '5e Coupon Maker list does not show referral codes'; t_det := t_det || ('found=' || n); t_pass := t_pass || (n = 0);

    r := pg_temp.inv(reg, pg_temp.friend('Friend Reg', '6000000120'));
    r2 := pg_temp.inv(nonev, pg_temp.friend('Friend Reg', '6000000120'));
    t_name := t_name || text '5f rule "paid": registered-only and no-VSAT users are NOT_ELIGIBLE'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || (r->>'code' = 'NOT_ELIGIBLE' and r2->>'code' = 'NOT_ELIGIBLE');
    perform pg_temp.flag('referral_applicant_rule', 'registered');
    r := pg_temp.inv(reg, pg_temp.friend('Friend Reg', '6000000120'));
    t_name := t_name || text '5g rule "registered": a registered applicant can refer'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'OK');
    perform pg_temp.flag('referral_applicant_rule', 'paid');

    -- 6 · input checks
    r := pg_temp.inv(paid, jsonb_build_object('friend_name', 'X', 'friend_phone', '6000000111', 'discount', '1000'));
    t_name := t_name || text '6a unknown key: BAD_REQUEST'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'BAD_REQUEST');
    r := pg_temp.inv(paid, jsonb_build_object('friend_name', 'X', 'friend_phone', 6000000111));
    t_name := t_name || text '6b non-text value: BAD_REQUEST'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'BAD_REQUEST');
    r := pg_temp.inv(paid, pg_temp.friend('<b>Rahul</b>', '6000000111'));
    r2 := pg_temp.inv(paid, pg_temp.friend('Rahul 99', '6000000111'));
    t_name := t_name || text '6c HTML or digits in the name: BAD_NAME'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || (r->>'code' = 'BAD_NAME' and r2->>'code' = 'BAD_NAME');
    r := pg_temp.inv(paid, pg_temp.friend('Rahul', '12345'));
    t_name := t_name || text '6d bad phone: BAD_PHONE'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'BAD_PHONE');
    r := pg_temp.inv(paid, jsonb_build_object('friend_name', 'Rahul', 'friend_email', 'x@y'));
    t_name := t_name || text '6e bad e-mail: BAD_EMAIL'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'BAD_EMAIL');
    r := pg_temp.inv(paid, jsonb_build_object('friend_name', 'Rahul', 'friend_phone', ' ', 'friend_email', null));
    t_name := t_name || text '6f no contact: CONTACT_REQUIRED'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'CONTACT_REQUIRED');

    -- 7 · new friends only, and not yourself
    r := pg_temp.inv(paid, pg_temp.friend('Known Person', '6000000150'));
    t_name := t_name || text '7a friend already known to Vedam: FRIEND_NOT_NEW'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'FRIEND_NOT_NEW');
    perform pg_temp.flag('referral_new_lead_only', 'off');
    r := pg_temp.inv(paid, pg_temp.friend('Me Myself', '6000000003'));
    t_name := t_name || text '7b own phone (rule off): SELF_REFERRAL'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'SELF_REFERRAL');
    r := pg_temp.inv(paid, pg_temp.friend('Known Person', '6000000150'));
    t_name := t_name || text '7c rule off: a known contact can be invited'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'OK');
    perform pg_temp.flag('referral_new_lead_only', 'on');

    -- 8 · one live invite per friend; free again after expiry
    r := pg_temp.inv(paid2, pg_temp.friend('Friend One', '6000000101'));
    t_name := t_name || text '8a second referrer while the first invite is live: FRIEND_NOT_NEW'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'FRIEND_NOT_NEW');
    update public.referral_invites set expires_at = now() - interval '1 minute' where id = v_id;
    r := pg_temp.inv(paid2, pg_temp.friend('Friend One', '6000000101'));
    r2 := pg_temp.call_as(paid, 'select public.referral_my_invites()');
    select count(*) into n from jsonb_array_elements(r2->'invites') e where e->>'id' = v_id::text and e->>'status' = 'expired';
    t_name := t_name || text '8b after expiry another referrer can invite; first shows "expired"'; t_det := t_det || (r::text || ' expired_rows=' || n);
    t_pass := t_pass || (r->>'code' = 'OK' and n = 1);

    -- 9 · one re-send to the same friend
    r := pg_temp.inv(paid, pg_temp.friend('Friend Two', '6000000102'));
    update public.referral_invites set expires_at = now() - interval '1 minute' where id = (r->>'invite_id')::uuid;
    r := pg_temp.inv(paid, pg_temp.friend('Friend Two', '6000000102'));
    t_name := t_name || text '9a re-send after expiry: OK'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'OK');
    update public.referral_invites set expires_at = now() - interval '1 minute' where id = (r->>'invite_id')::uuid;
    r := pg_temp.inv(paid, pg_temp.friend('Friend Two', '6000000102'));
    t_name := t_name || text '9b third invite to the same friend: RESEND_LIMIT'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'RESEND_LIMIT');

    -- 10 · caps
    perform pg_temp.flag('referral_daily_invite_cap', '2');
    r := pg_temp.inv(camp, pg_temp.friend('Friend Eleven', '6000000111'));
    r2 := pg_temp.inv(camp, pg_temp.friend('Friend Twelve', '6000000112'));
    s := pg_temp.inv(camp, pg_temp.friend('Friend Thirteen', '6000000113'))->>'code';
    t_name := t_name || text '10a daily cap 2: third invite DAILY_LIMIT'; t_det := t_det || ((r->>'code') || ' ' || (r2->>'code') || ' ' || s);
    t_pass := t_pass || (r->>'code' = 'OK' and r2->>'code' = 'OK' and s = 'DAILY_LIMIT');
    perform pg_temp.flag('referral_daily_invite_cap', '10');
    perform pg_temp.flag('referral_live_invite_cap', '2');
    r := pg_temp.inv(camp, pg_temp.friend('Friend Thirteen', '6000000113'));
    t_name := t_name || text '10b live cap 2: LIVE_LIMIT'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'LIVE_LIMIT');
    perform pg_temp.flag('referral_live_invite_cap', '20');

    -- 11 · e-mail invites
    r := pg_temp.inv(camp, jsonb_build_object('friend_name', 'Mail Friend', 'friend_email', ' ZZRef-Friend1@Example.Invalid '));
    select * into i from public.referral_invites where id = (r->>'invite_id')::uuid;
    r2 := pg_temp.call_as(camp, 'select public.referral_my_invites()');
    select count(*) into n from jsonb_array_elements(r2->'invites') e where e->>'contact' = 'z***@***.invalid';
    t_name := t_name || text '11a e-mail invite: stored lower-case, shown masked'; t_det := t_det || (r->>'code' || ' ' || coalesce(i.friend_email, '-') || ' masked=' || n);
    t_pass := t_pass || (r->>'code' = 'OK' and i.friend_email = 'zzref-friend1@example.invalid' and i.friend_phone is null and n = 1);
    r := pg_temp.inv(camp, jsonb_build_object('friend_name', 'Paid Person', 'friend_email', 'zzref-paid@example.invalid'));
    t_name := t_name || text '11b known e-mail: FRIEND_NOT_NEW'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'FRIEND_NOT_NEW');

    -- 12 · discount is locked into each invite
    perform pg_temp.flag('referral_friend_discount', '500');
    r := pg_temp.inv(camp, pg_temp.friend('Friend Twenty One', '6000000121'));
    select discount_amount into n from public.referral_invites where id = v_id;
    t_name := t_name || text '12 new discount applies to new invites only'; t_det := t_det || (r::text || ' old=' || n);
    t_pass := t_pass || (r->>'code' = 'OK' and (r->>'discount')::int = 500 and n = 900);
    perform pg_temp.flag('referral_friend_discount', '900');

    -- 13 · admin settings are validated
    r := pg_temp.adm(adm, 'referral_admin_setting_set', '{"key":"vsat_fee","value":"1"}');
    r2 := pg_temp.adm(adm, 'referral_admin_setting_set', '{"key":"referral_live","value":"maybe"}');
    t_name := t_name || text '13a setting: other keys and bad values refused'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || (r->>'error' = 'bad_key' and r2->>'error' = 'bad_value');
    r := pg_temp.adm(adm, 'referral_admin_setting_set', '{"key":"referral_friend_discount","value":"5000"}');
    r2 := pg_temp.adm(adm, 'referral_admin_setting_set', '{"key":"referral_valid_hours","value":"024"}');
    t_name := t_name || text '13b discount above the VSAT fee refused; "024" saved as 24'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || (r->>'error' = 'bad_value' and r2->>'value' = '24' and public.referral__setting('referral_valid_hours', '') = '24');
    perform pg_temp.flag('referral_valid_hours', '48');

    -- 14 · admin lists
    r := pg_temp.adm(adm, 'referral_admin_referrers', jsonb_build_object('search', 'zzref-paid2'));
    t_name := t_name || text '14a referrers list: live counts for paid2'; t_det := t_det || coalesce((r->'rows'->0)::text, r::text);
    t_pass := t_pass || ((r->>'total')::int = 1 and (r->'rows'->0->>'invites')::int = 1 and (r->'rows'->0->>'live')::int = 1);
    r := pg_temp.adm(adm, 'referral_admin_invites', jsonb_build_object('referrer_id', paid, 'status', 'expired'));
    t_name := t_name || text '14b invites list: paid has 3 expired'; t_det := t_det || ('total=' || coalesce(r->>'total', r::text));
    t_pass := t_pass || ((r->>'total')::int = 3);

    -- 15 · blocking a referrer
    select count(*) into n2 from public.referral_invites where referrer_id = paid and public.referral__eff_status(status, expires_at) in ('created', 'sent', 'opened', 'signed_up');
    r := pg_temp.adm(adm, 'referral_admin_set_referrer', jsonb_build_object('user_id', paid, 'status', 'blocked', 'reason', 'test'));
    select count(*) into n from public.vsat_coupons vc join public.referral_invites ri on ri.coupon_id = vc.id
     where ri.referrer_id = paid and ri.cancel_reason = 'referrer_blocked' and not vc.active;
    t_name := t_name || text '15a block: open invites cancelled and their coupons switched off'; t_det := t_det || (r::text || ' open_before=' || n2 || ' off=' || n);
    t_pass := t_pass || ((r->>'cancelled_invites')::int = n2 and n2 = 1 and n = 1);
    r := pg_temp.inv(paid, pg_temp.friend('Friend Late', '6000000113'));
    r2 := pg_temp.call_as(paid, 'select public.referral_my_status()');
    t_name := t_name || text '15b blocked referrer: BLOCKED, status not eligible'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || (r->>'code' = 'BLOCKED' and (r2->>'blocked')::boolean and not (r2->>'eligible')::boolean);

    -- 16 · my referrals show only my own invites
    r := pg_temp.call_as(camp, 'select public.referral_my_invites()');
    select count(*) into n from jsonb_array_elements(r->'invites') e where e->>'friend_name' = 'Friend One';
    t_name := t_name || text '16 my referrals: only my own invites (camp has 4)'; t_det := t_det || (r->'totals')::text;
    t_pass := t_pass || ((r->'totals'->>'referred')::int = 4 and n = 0);

    -- 17 · reward menu
    r := pg_temp.adm(adm, 'referral_admin_slab_save', '{"kind":"paid_milestone","threshold":"3","reward_label":"Duplicate"}');
    r2 := pg_temp.adm(adm, 'referral_admin_slab_save', '{"kind":"paid_milestone","threshold":"7","reward_label":"ZZ test seven","reward_value":"700"}');
    t_name := t_name || text '17a slabs: a second active milestone at 3 refused; 7 added'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || (r->>'error' = 'duplicate_slab' and (r2->>'ok')::boolean);
    r := pg_temp.adm(adm, 'referral_admin_slab_save', jsonb_build_object('id', r2->>'id', 'kind', 'paid_milestone', 'threshold', '7',
                                                                         'reward_label', 'ZZ test seven', 'active', 'false'));
    select active into ok from public.referral_slabs where id = (r2->>'id')::uuid;
    t_name := t_name || text '17b slabs: switch one off'; t_det := t_det || r::text; t_pass := t_pass || ((r->>'ok')::boolean and not ok);

    -- 18 · reward steps
    insert into public.referral_rewards (referrer_id, reward_label, reward_value) values (paid2, 'ZZ test reward', 1) returning id into v_rw;
    r := pg_temp.adm(adm, 'referral_admin_reward_set', jsonb_build_object('id', v_rw, 'status', 'approved'));
    r2 := pg_temp.adm(adm, 'referral_admin_reward_set', jsonb_build_object('id', v_rw, 'status', 'approved'));
    t_name := t_name || text '18a reward: earned -> approved; approving again refused'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || ((r->>'ok')::boolean and r2->>'error' = 'bad_transition');
    r := pg_temp.adm(adm, 'referral_admin_reward_set', jsonb_build_object('id', v_rw, 'status', 'sent'));
    r2 := pg_temp.adm(adm, 'referral_admin_reward_set', jsonb_build_object('id', v_rw, 'status', 'cancelled'));
    t_name := t_name || text '18b reward: approved -> sent; sent is final'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || ((r->>'ok')::boolean and r2->>'error' = 'bad_transition');

    -- 19 · removing a campus student stops new invites
    select id into v_id2 from public.referral_campus_students where email = 'zzref-camp@example.invalid';
    r := pg_temp.adm(adm, 'referral_admin_campus_remove', jsonb_build_object('ids', jsonb_build_array(v_id2)));
    r2 := pg_temp.inv(camp, pg_temp.friend('Friend Late', '6000000113'));
    t_name := t_name || text '19 removed from campus list: NOT_ELIGIBLE'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || ((r->>'removed')::int = 1 and r2->>'code' = 'NOT_ELIGIBLE');

    -- 20 · every change is in audit_log
    select count(*) into n from public.audit_log where table_name = 'referral_invites' and new_data->>'referrer_id' = paid::text;
    t_name := t_name || text '20 audit_log has the invite rows'; t_det := t_det || ('rows=' || n); t_pass := t_pass || (n >= 4);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_tests();
