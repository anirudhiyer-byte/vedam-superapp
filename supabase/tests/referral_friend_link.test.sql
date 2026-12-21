-- Referral Program · Phase 4 (friend link + checkout code) · database tests for migration 0238 — STAGING ONLY
--
-- How to run: apply 0231, 0232, 0234, 0235 and 0238 on staging, then paste this whole file into the staging SQL editor or
-- run it through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays (settings included).
-- Fake data only: @example.invalid e-mails, phones 60000005xx. Refuses to run unless app_flags.environment = 'staging'.
-- referral_link_open / referral_coupon_for are for the server (service_role); here they are called as the owner, and F1
-- checks that logged-in users and anon are refused.

create or replace function pg_temp.mk_user(p_email text, p_phone text, p_name text default null)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, phone, aud, role, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
  values (v, p_email, p_phone, 'authenticated', 'authenticated', now(), now(), '{}'::jsonb);
  insert into public.profiles (id, email, phone, full_name) values (v, p_email, p_phone, p_name)
  on conflict (id) do update set email = excluded.email, phone = excluded.phone, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.mk_paid(p_uid uuid)
returns void language sql as $$
  insert into public.lead_manager (lead_id) values (p_uid) on conflict (lead_id) do nothing;
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount)
  values (p_uid, now(), 'ZZSEND-' || p_uid::text, 'cashfree', 1000);
$$;

create or replace function pg_temp.flag(p_key text, p_val text)
returns void language sql as $$
  insert into public.app_flags (key, value, updated_by) values (p_key, p_val, 'db-test')
  on conflict (key) do update set value = excluded.value, updated_at = now(), updated_by = 'db-test';
$$;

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

-- make an invite the normal way (as the referrer) and return its id
create or replace function pg_temp.inv(p_uid uuid, p_body jsonb)
returns uuid language plpgsql as $$
declare r jsonb;
begin
  r := pg_temp.call_as(p_uid, format('select public.referral_create_invite(%L::jsonb)', p_body::text));
  if r->>'code' is distinct from 'OK' then raise exception 'invite setup failed: %', r; end if;
  return (r->>'invite_id')::uuid;
end $$;

create or replace function pg_temp.lo(p jsonb) returns jsonb language sql as $$ select public.referral_link_open(p); $$;
create or replace function pg_temp.cf(p jsonb) returns jsonb language sql as $$ select public.referral_coupon_for(p); $$;
create or replace function pg_temp.tok(p_id uuid) returns text language sql as $$ select token from public.referral_invites where id = p_id; $$;
create or replace function pg_temp.code(p_id uuid) returns text language sql as $$ select coupon_code from public.referral_invites where id = p_id; $$;

create or replace function pg_temp.run_referral_friend_link_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  r1 uuid; r2 uuid; fa uuid; fb uuid; fc uuid; fd uuid; fp uuid; fu uuid;
  a uuid; b uuid; c uuid; d uuid; e uuid; g uuid; h uuid; k uuid;
  r jsonb; r2j jsonb; i public.referral_invites%rowtype;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    r1 := pg_temp.mk_user('zzlink-r1@example.invalid', '+916000000502', 'Riya Sharma');  perform pg_temp.mk_paid(r1);
    r2 := pg_temp.mk_user('zzlink-r2@example.invalid', '+916000000503', 'Aman Gupta');   perform pg_temp.mk_paid(r2);
    fa := pg_temp.mk_user('zzlink-fa@example.invalid', '+916000000510');   -- friend A (invited by phone)
    fb := pg_temp.mk_user('zzlink-other@example.invalid', '+916000000599'); -- someone else
    fc := pg_temp.mk_user('zzlink-fc@example.invalid', null);              -- friend C (invited by e-mail)
    fd := pg_temp.mk_user('zzlink-fd@example.invalid', '+916000000513');   -- has the invited phone, NOT verified
    update auth.users set phone_confirmed_at = null where id = fd;
    fp := pg_temp.mk_user('zzlink-fp@example.invalid', '+916000000514');   -- pays after being invited (F7)
    fu := pg_temp.mk_user('zzlink-fu@example.invalid', null);              -- first to open C2's link
    perform pg_temp.flag('referral_live', 'on');
    perform pg_temp.flag('referral_applicant_rule', 'paid');
    perform pg_temp.flag('referral_new_lead_only', 'off');
    perform pg_temp.flag('referral_daily_invite_cap', '20');
    perform pg_temp.flag('referral_live_invite_cap', '20');
    perform pg_temp.flag('referral_friend_discount', '800');
    perform pg_temp.flag('referral_valid_hours', '48');
    perform pg_temp.flag('referral_send', 'off');

    a := pg_temp.inv(r1, '{"friend_name":"Friend A","friend_phone":"6000000510"}');
    c := pg_temp.inv(r1, '{"friend_name":"Friend C","friend_email":"zzlink-fc@example.invalid"}');
    d := pg_temp.inv(r1, '{"friend_name":"Friend D","friend_phone":"6000000513"}');
    e := pg_temp.inv(r1, '{"friend_name":"Friend E","friend_phone":"6000000520"}');
    g := pg_temp.inv(r1, '{"friend_name":"Friend P","friend_phone":"6000000514"}');
    h := pg_temp.inv(r2, '{"friend_name":"Friend Cee","friend_email":"zzlink-c2@example.invalid"}');
    k := pg_temp.inv(r2, '{"friend_name":"Friend K","friend_phone":"6000000530"}');
    update public.referral_invites set status = 'sent' where id in (a, c, d, e, g, h, k);
    perform pg_temp.mk_paid(fp); -- invited first (0234 refuses a paid friend at invite time), then pays

    -- F1 · access: only the server may call either function
    r := pg_temp.call_as(fa, 'select public.referral_link_open(''{}''::jsonb)');
    r2j := pg_temp.call_as(null, 'select public.referral_coupon_for(''{}''::jsonb)', true);
    t_name := t_name || text 'F1a link_open / coupon_for: logged-in user and anon refused'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r2j->>'sqlstate' = '42501');
    r := pg_temp.call_as(fa, 'select public.referral_coupon_for(''{}''::jsonb)');
    r2j := pg_temp.call_as(null, 'select public.referral_link_open(''{}''::jsonb)', true);
    t_name := t_name || text 'F1b the other way round also refused'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r2j->>'sqlstate' = '42501');

    -- F2 · link_open: bad and unknown tokens
    r := pg_temp.lo('{"token":"../../etc"}'); r2j := pg_temp.lo(jsonb_build_object('token', repeat('a', 32)));
    t_name := t_name || text 'F2 bad-shape and unknown token → NOT_FOUND'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'NOT_FOUND' and r2j->>'code' = 'NOT_FOUND');

    -- F3 · a bot (link preview) does not mark it opened; a human does, and only gets the state + end time
    r := pg_temp.lo(jsonb_build_object('token', pg_temp.tok(a), 'bot', true));
    select * into i from public.referral_invites where id = a;
    t_name := t_name || text 'F3a bot open: ok, status stays sent'; t_det := t_det || (r::text || ' ' || i.status);
    t_pass := t_pass || (r->>'code' = 'OK' and i.status = 'sent' and i.opened_at is null);
    r := pg_temp.lo(jsonb_build_object('token', upper(pg_temp.tok(a))));
    select * into i from public.referral_invites where id = a;
    t_name := t_name || text 'F3b human open: sent → opened, answer has no code / contact / name'; t_det := t_det || (r::text || ' ' || i.status);
    t_pass := t_pass || (r->>'code' = 'OK' and i.status = 'opened' and i.opened_at is not null and r ? 'expires_at'
                         and not (r ? 'coupon_code') and not (r ? 'friend_phone') and not (r ? 'friend_name') and r::text !~ 'REF');

    -- F4 · coupon_for by code: the invited phone (verified) gets it, the invite is bound and signed_up
    r := pg_temp.cf(jsonb_build_object('user_id', fa, 'code', lower(pg_temp.code(a))));
    select * into i from public.referral_invites where id = a;
    t_name := t_name || text 'F4a invited phone (verified), lower-case code: ok ₹800, bound, signed_up'; t_det := t_det || (r::text || ' ' || i.status);
    t_pass := t_pass || (r->>'code' = 'OK' and (r->>'amount')::numeric = 800 and r->>'discount_type' = 'flat'
                         and r->>'coupon_code' = pg_temp.code(a) and r->>'referrer_name' = 'Riya Sharma'
                         and i.friend_user_id = fa and i.status = 'signed_up' and i.signed_up_at is not null);
    r := pg_temp.cf(jsonb_build_object('user_id', fa, 'token', pg_temp.tok(a)));
    t_name := t_name || text 'F4b same user again through the link: still ok'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'code' = 'OK');

    -- F5 · the Reddit case: anyone else with the code or the link is refused
    r := pg_temp.cf(jsonb_build_object('user_id', fb, 'code', pg_temp.code(a)));
    r2j := pg_temp.cf(jsonb_build_object('user_id', fb, 'token', pg_temp.tok(a)));
    t_name := t_name || text 'F5a another account with the code / link → NOT_YOURS'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'NOT_YOURS' and r2j->>'code' = 'NOT_YOURS');
    r := pg_temp.cf(jsonb_build_object('user_id', fb, 'code', pg_temp.code(e)));
    select * into i from public.referral_invites where id = e;
    t_name := t_name || text 'F5b unbound phone invite, wrong phone → NOT_YOURS, nothing bound'; t_det := t_det || (r::text || ' ' || i.status);
    t_pass := t_pass || (r->>'code' = 'NOT_YOURS' and i.friend_user_id is null and i.status = 'sent');

    -- F6 · an unverified phone never matches
    r := pg_temp.cf(jsonb_build_object('user_id', fd, 'code', pg_temp.code(d)));
    t_name := t_name || text 'F6 invited phone but NOT verified → NOT_YOURS'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'code' = 'NOT_YOURS');

    -- F7 · the referrer cannot use it; a friend who already paid is refused (D4) and not bound
    r := pg_temp.cf(jsonb_build_object('user_id', r1, 'code', pg_temp.code(e)));
    r2j := pg_temp.cf(jsonb_build_object('user_id', fp, 'code', pg_temp.code(g)));
    select * into i from public.referral_invites where id = g;
    t_name := t_name || text 'F7 referrer → SELF; already-paid friend → ALREADY_PAID, not bound'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'SELF' and r2j->>'code' = 'ALREADY_PAID' and i.friend_user_id is null);

    -- F8 · e-mail invites: a pasted code needs the verified e-mail; the link claims for the first logged-in account
    r := pg_temp.cf(jsonb_build_object('user_id', fb, 'code', pg_temp.code(c)));
    r2j := pg_temp.cf(jsonb_build_object('user_id', fc, 'code', pg_temp.code(c)));
    t_name := t_name || text 'F8a e-mail invite by code: other e-mail NOT_YOURS, invited e-mail ok'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'NOT_YOURS' and r2j->>'code' = 'OK');
    r := pg_temp.cf(jsonb_build_object('user_id', fb, 'code', pg_temp.code(h)));
    r2j := pg_temp.cf(jsonb_build_object('user_id', fu, 'token', pg_temp.tok(h)));
    select * into i from public.referral_invites where id = h;
    t_name := t_name || text 'F8b e-mail-only invite: pasted code by a stranger refused; first account through the link claims it';
    t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'NOT_YOURS' and r2j->>'code' = 'OK' and i.friend_user_id = fu and r2j->>'referrer_name' = 'Aman Gupta');
    r := pg_temp.cf(jsonb_build_object('user_id', fb, 'token', pg_temp.tok(h)));
    t_name := t_name || text 'F8c after the claim, a second account through the same link → NOT_YOURS'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'code' = 'NOT_YOURS');

    -- F9 · bad requests
    r := pg_temp.cf(jsonb_build_object('user_id', fa, 'code', pg_temp.code(a), 'token', pg_temp.tok(a)));
    r2j := pg_temp.cf(jsonb_build_object('user_id', fa));
    t_name := t_name || text 'F9a code AND token, or neither → BAD_REQUEST'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'BAD_REQUEST' and r2j->>'code' = 'BAD_REQUEST');
    r := pg_temp.cf(jsonb_build_object('user_id', fa, 'code', pg_temp.code(a), 'amount', 1));
    r2j := pg_temp.cf('{"user_id":"not-a-uuid","code":"REFAAAAAAA"}');
    t_name := t_name || text 'F9b unknown key (amount from the client) or a bad user id → BAD_REQUEST'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'BAD_REQUEST' and r2j->>'code' = 'BAD_REQUEST');
    r := pg_temp.cf(jsonb_build_object('user_id', gen_random_uuid(), 'code', pg_temp.code(a)));
    r2j := pg_temp.cf(jsonb_build_object('user_id', fa, 'code', 'SUMMER500'));
    t_name := t_name || text 'F9c unknown user → BAD_REQUEST; a non-referral code shape → NOT_FOUND'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'BAD_REQUEST' and r2j->>'code' = 'NOT_FOUND');
    r := pg_temp.cf('null'::jsonb); r2j := pg_temp.cf('[1]'::jsonb);
    t_name := t_name || text 'F9d JSON null / array → BAD_REQUEST'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'BAD_REQUEST' and r2j->>'code' = 'BAD_REQUEST');

    -- F10 · dead invites and coupons
    update public.referral_invites set expires_at = now() - interval '1 minute' where id = k;
    r := pg_temp.cf(jsonb_build_object('user_id', fb, 'code', pg_temp.code(k)));
    r2j := pg_temp.lo(jsonb_build_object('token', pg_temp.tok(k)));
    t_name := t_name || text 'F10a expired invite → EXPIRED (code and link)'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'EXPIRED' and r2j->>'code' = 'EXPIRED');
    update public.referral_invites set status = 'cancelled', cancelled_at = now(), cancel_reason = 'test' where id = e;
    r := pg_temp.cf(jsonb_build_object('user_id', fb, 'code', pg_temp.code(e)));
    r2j := pg_temp.lo(jsonb_build_object('token', pg_temp.tok(e)));
    t_name := t_name || text 'F10b cancelled invite → CANCELLED'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'CANCELLED' and r2j->>'code' = 'CANCELLED');
    update public.vsat_coupons set used_count = 1 where id = (select coupon_id from public.referral_invites where id = a);
    r := pg_temp.cf(jsonb_build_object('user_id', fa, 'code', pg_temp.code(a)));
    update public.vsat_coupons set used_count = 0, active = false where id = (select coupon_id from public.referral_invites where id = a);
    r2j := pg_temp.cf(jsonb_build_object('user_id', fa, 'code', pg_temp.code(a)));
    t_name := t_name || text 'F10c coupon used up → USED; coupon switched off → CANCELLED'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'USED' and r2j->>'code' = 'CANCELLED');
    update public.referral_invites set status = 'paid', paid_at = now() where id = d;
    r := pg_temp.lo(jsonb_build_object('token', pg_temp.tok(d)));
    t_name := t_name || text 'F10d paid invite link → USED'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'code' = 'USED');

    -- F11 · a blocked referrer's invites stop working
    update public.referral_referrers set status = 'blocked', status_reason = 'test' where user_id = r1;
    r := pg_temp.cf(jsonb_build_object('user_id', fc, 'code', pg_temp.code(c)));
    r2j := pg_temp.lo(jsonb_build_object('token', pg_temp.tok(c)));
    t_name := t_name || text 'F11 blocked referrer → CANCELLED (code and link)'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'CANCELLED' and r2j->>'code' = 'CANCELLED');

    -- F12 · switch off → closed
    perform pg_temp.flag('referral_live', 'off');
    r := pg_temp.cf(jsonb_build_object('user_id', fu, 'token', pg_temp.tok(h)));
    r2j := pg_temp.lo(jsonb_build_object('token', pg_temp.tok(h)));
    t_name := t_name || text 'F12 referral_live off → CLOSED (code and link)'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'code' = 'CLOSED' and r2j->>'code' = 'CLOSED');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_friend_link_tests();
