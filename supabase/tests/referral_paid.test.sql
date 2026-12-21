-- Referral Program · Phase 5 (paid / enrolled → status, rewards, notice) · database tests for migration 0239 — STAGING ONLY
--
-- How to run: apply 0231, 0232, 0234, 0235, 0238 and 0239 on staging, then paste this whole file into the staging SQL
-- editor or run it through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays (settings, slabs, payments).
-- Fake data only: @example.invalid e-mails (plus one @vedam.org test address for the internal-friend rule),
-- phones 60000006xx. Refuses to run unless app_flags.environment = 'staging'.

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

-- a friend who opened the link: bound through referral_coupon_for (0238), exactly like the checkout does
create or replace function pg_temp.bind(p_uid uuid, p_inv uuid)
returns jsonb language sql as $$
  select public.referral_coupon_for(jsonb_build_object('user_id', p_uid,
           'token', (select token from public.referral_invites where id = p_inv)));
$$;

-- pay the VSAT fee the way vsat-confirm does: the order (with or without the referral code), then vsat_payments
create or replace function pg_temp.pay(p_uid uuid, p_code text)
returns void language plpgsql as $$
declare v_ord text := 'ZZREFPAY_' || replace(gen_random_uuid()::text, '-', '');
begin
  insert into public.lead_manager (lead_id) values (p_uid) on conflict (lead_id) do nothing;
  insert into public.vsat_payment_orders (cf_order_id, lead_id, attempt, base_amount, discount, discount_coupon, amount, currency, status)
  values (v_ord, p_uid, 1, 1000, case when p_code is null then 0 else 800 end, p_code,
          case when p_code is null then 1000 else 200 end, 'INR', 'created');
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount)
  values (p_uid, now(), v_ord, 'cashfree', case when p_code is null then 1000 else 200 end);
end $$;

create or replace function pg_temp.inv_row(p_id uuid) returns public.referral_invites language sql as $$
  select * from public.referral_invites where id = p_id;
$$;

create or replace function pg_temp.run_referral_paid_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  r1 uuid; r2 uuid; adm uuid; f1 uuid; f2 uuid; f3 uuid; f4 uuid; fi uuid; fb uuid; fn uuid;
  a uuid; b uuid; c uuid; d uuid; e uuid; g uuid; h uuid;
  s_each uuid; s_two uuid; s_enr uuid;
  i public.referral_invites%rowtype; r jsonb; r2j jsonb; n int; n2 int; ok boolean;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zzpaid-adm@example.invalid', '+916000000601');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    r1 := pg_temp.mk_user('zzpaid-r1@example.invalid', '+916000000602', 'Riya Sharma');  perform pg_temp.mk_paid(r1);
    r2 := pg_temp.mk_user('zzpaid-r2@example.invalid', '+916000000603', 'Aman Gupta');   perform pg_temp.mk_paid(r2);
    f1 := pg_temp.mk_user('zzpaid-f1@example.invalid', '+916000000610');
    f2 := pg_temp.mk_user('zzpaid-f2@example.invalid', '+916000000611');
    f3 := pg_temp.mk_user('zzpaid-f3@example.invalid', '+916000000612');
    f4 := pg_temp.mk_user('zzpaid-f4@example.invalid', '+916000000613');
    fi := pg_temp.mk_user('zzpaid-staff@vedam.org',    '+916000000614');   -- internal friend
    fb := pg_temp.mk_user('zzpaid-fb@example.invalid', '+916000000615');   -- friend of a referrer who gets blocked
    fn := pg_temp.mk_user('zzpaid-fn@example.invalid', '+916000000616');   -- pays without any invite
    perform pg_temp.flag('referral_live', 'on');
    perform pg_temp.flag('referral_applicant_rule', 'paid');
    perform pg_temp.flag('referral_new_lead_only', 'off');
    perform pg_temp.flag('referral_daily_invite_cap', '20');
    perform pg_temp.flag('referral_live_invite_cap', '20');
    perform pg_temp.flag('referral_friend_discount', '800');
    perform pg_temp.flag('referral_valid_hours', '48');
    perform pg_temp.flag('referral_send', 'off');
    delete from public.app_flags where key in ('referral_paid_wa_template', 'referral_test_email', 'referral_test_phone');
    -- leave other people's staging notices out of the claim tests
    update public.referral_notifications set status = 'sent' where status in ('pending', 'failed', 'sending');
    -- a known reward menu for this run
    update public.referral_slabs set active = false where active;
    insert into public.referral_slabs (kind, threshold, reward_label, reward_value) values ('each_paid', null, 'T each', 500) returning id into s_each;
    insert into public.referral_slabs (kind, threshold, reward_label, reward_value) values ('paid_milestone', 2, 'T two', 2000) returning id into s_two;
    insert into public.referral_slabs (kind, threshold, reward_label, reward_value) values ('each_enrolled', null, 'T enrol', 30000) returning id into s_enr;

    a := pg_temp.inv(r1, '{"friend_name":"Friend One","friend_phone":"6000000610"}');
    b := pg_temp.inv(r1, '{"friend_name":"Friend Two","friend_phone":"6000000611"}');
    c := pg_temp.inv(r1, '{"friend_name":"Friend Three","friend_phone":"6000000612"}');
    d := pg_temp.inv(r1, '{"friend_name":"Friend Four","friend_phone":"6000000613"}');
    e := pg_temp.inv(r1, '{"friend_name":"Friend Staff","friend_phone":"6000000614"}');
    g := pg_temp.inv(r2, '{"friend_name":"Friend Bee","friend_phone":"6000000615"}');
    perform pg_temp.bind(f1, a); perform pg_temp.bind(f2, b); perform pg_temp.bind(f3, c);
    perform pg_temp.bind(f4, d); perform pg_temp.bind(fi, e); perform pg_temp.bind(fb, g);

    -- P1 · access
    r := pg_temp.call_as(r1, 'select public.referral_notify_claim(''{}''::jsonb)');
    r2j := pg_temp.call_as(null, 'select public.referral_notify_done(''{}''::jsonb)', true);
    t_name := t_name || text 'P1a notify claim / done: logged-in user and anon refused'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r2j->>'sqlstate' = '42501');
    r := pg_temp.call_as(r1, format('select to_jsonb(public.referral__on_paid(%L::uuid, %L))', f1, 'x'));
    r2j := pg_temp.call_as(r1, format('select to_jsonb(public.referral__on_enrolled(%L::uuid))', f1));
    t_name := t_name || text 'P1b private paid / enrolled steps: a logged-in user is refused'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r2j->>'sqlstate' = '42501');

    -- P2 · friend pays WITH the referral code
    perform pg_temp.pay(f1, (select coupon_code from public.referral_invites where id = a));
    i := pg_temp.inv_row(a);
    select count(*) into n from public.referral_rewards w where w.invite_id = a and w.slab_id = s_each and w.status = 'earned';
    t_name := t_name || text 'P2a paid with the code: invite paid + counted, ₹500-style reward earned'; t_det := t_det || (i.status || ' ' || i.reward_counted || ' rewards=' || n);
    t_pass := t_pass || (i.status = 'paid' and i.paid_at is not null and i.reward_counted and n = 1);
    select used_count, active into n, ok from public.vsat_coupons where id = i.coupon_id;
    t_name := t_name || text 'P2b its coupon counted once and switched off'; t_det := t_det || (n || ' ' || ok);
    t_pass := t_pass || (n = 1 and not ok);
    select count(*) into n from public.referral_notifications x where x.invite_id = a and x.kind = 'friend_paid' and x.status = 'pending' and x.paid_count = 1;
    select count(*) into n2 from public.referral_invite_attempts x where x.user_id = f1 and x.code = 'PAID' and x.source = 'db';
    t_name := t_name || text 'P2c a "friend paid" notice is queued (count 1) and the step is logged'; t_det := t_det || (n || ' ' || n2);
    t_pass := t_pass || (n = 1 and n2 = 1);
    select count(*) into n from public.referral_rewards w where w.referrer_id = r1 and w.slab_id = s_two;
    t_name := t_name || text 'P2d no milestone at 1 paid friend'; t_det := t_det || n::text;
    t_pass := t_pass || (n = 0);

    -- P3 · second friend pays WITHOUT the code but while the invite is live → counts; milestone 2 earned once
    perform pg_temp.pay(f2, null);
    i := pg_temp.inv_row(b);
    select count(*) into n from public.referral_rewards w where w.referrer_id = r1 and w.slab_id = s_two and w.invite_id is null;
    select used_count into n2 from public.vsat_coupons where id = i.coupon_id;
    t_name := t_name || text 'P3a paid without the code while live: counted; milestone 2 earned; coupon not counted as used';
    t_det := t_det || (i.status || ' milestone=' || n || ' used=' || n2);
    t_pass := t_pass || (i.status = 'paid' and i.reward_counted and n = 1 and n2 = 0);
    select paid_count into n from public.referral_notifications where invite_id = b;
    t_name := t_name || text 'P3b the notice carries the paid count (2)'; t_det := t_det || coalesce(n::text, 'null');
    t_pass := t_pass || (n = 2);

    -- P4 · paid after the invite expired, without the code → no credit (invite stays, shows expired)
    update public.referral_invites set expires_at = now() - interval '1 minute' where id = c;
    perform pg_temp.pay(f3, null);
    i := pg_temp.inv_row(c);
    select count(*) into n from public.referral_rewards w where w.invite_id = c;
    t_name := t_name || text 'P4 paid after expiry without the code: no credit, no reward'; t_det := t_det || (i.status || ' rewards=' || n);
    t_pass := t_pass || (i.status = 'signed_up' and not i.reward_counted and n = 0);

    -- P5 · third counted friend: milestone 2 is NOT earned again; each_paid is
    perform pg_temp.pay(f4, (select coupon_code from public.referral_invites where id = d));
    select count(*) into n from public.referral_rewards w where w.referrer_id = r1 and w.slab_id = s_two;
    select count(*) into n2 from public.referral_rewards w where w.referrer_id = r1 and w.slab_id = s_each;
    t_name := t_name || text 'P5 a milestone is earned once; each paid friend earns their own reward'; t_det := t_det || (n || ' ' || n2);
    t_pass := t_pass || (n = 1 and n2 = 3);

    -- P6 · internal (@vedam.org) friend: invite paid, but never counts
    perform pg_temp.pay(fi, (select coupon_code from public.referral_invites where id = e));
    i := pg_temp.inv_row(e);
    select count(*) into n from public.referral_rewards w where w.invite_id = e;
    select count(*) into n2 from public.referral_notifications x where x.invite_id = e;
    t_name := t_name || text 'P6 internal friend: paid, not counted, no reward, no notice'; t_det := t_det || (i.status || ' ' || i.reward_counted || ' ' || n || ' ' || n2);
    t_pass := t_pass || (i.status = 'paid' and not i.reward_counted and n = 0 and n2 = 0);

    -- P7 · blocked referrer: invite paid, no reward, no notice
    update public.referral_referrers set status = 'blocked', status_reason = 'test' where user_id = r2;
    perform pg_temp.pay(fb, null);
    i := pg_temp.inv_row(g);
    select count(*) into n from public.referral_rewards w where w.invite_id = g;
    select count(*) into n2 from public.referral_notifications x where x.invite_id = g;
    t_name := t_name || text 'P7 blocked referrer: paid, not counted, no reward, no notice'; t_det := t_det || (i.status || ' ' || i.reward_counted || ' ' || n || ' ' || n2);
    t_pass := t_pass || (i.status = 'paid' and not i.reward_counted and n = 0 and n2 = 0);
    update public.referral_referrers set status = 'active', status_reason = null where user_id = r2;

    -- P8 · a payment with no invite changes nothing and logs nothing; running the step again changes nothing
    perform pg_temp.pay(fn, null);
    select count(*) into n from public.referral_invite_attempts x where x.user_id = fn;
    r := to_jsonb(public.referral__on_paid(f1, 'again'));
    select count(*) into n2 from public.referral_rewards w where w.referrer_id = r1;
    t_name := t_name || text 'P8 no invite → nothing; the paid step repeated → no new reward'; t_det := t_det || (n || ' ' || r::text || ' rewards=' || n2);
    t_pass := t_pass || (n = 0 and r #>> '{}' = 'NO_INVITE' and n2 = 4);

    -- P9 · enrolment approved → enrolled + enrolment reward, once
    insert into public.application_manager (application_id, lead_id) values ('ZZREF-' || left(f1::text, 8), f1);
    update public.application_manager set enrollment_stage = 'approved' where lead_id = f1;
    i := pg_temp.inv_row(a);
    select count(*) into n from public.referral_rewards w where w.invite_id = a and w.slab_id = s_enr;
    update public.application_manager set enrollment_stage = 'failed' where lead_id = f1;
    update public.application_manager set enrollment_stage = 'approved' where lead_id = f1;
    select count(*) into n2 from public.referral_rewards w where w.invite_id = a and w.slab_id = s_enr;
    t_name := t_name || text 'P9 enrolment approved: enrolled, enrolment reward earned once'; t_det := t_det || (i.status || ' ' || n || ' ' || n2);
    t_pass := t_pass || (i.status = 'enrolled' and i.enrolled_at is not null and n = 1 and n2 = 1);
    insert into public.application_manager (application_id, lead_id) values ('ZZREF-' || left(fi::text, 8), fi);
    update public.application_manager set enrollment_stage = 'approved' where lead_id = fi;
    i := pg_temp.inv_row(e);
    select count(*) into n from public.referral_rewards w where w.invite_id = e;
    t_name := t_name || text 'P9b internal friend enrols: enrolled, still no reward'; t_det := t_det || (i.status || ' ' || n);
    t_pass := t_pass || (i.status = 'enrolled' and n = 0);

    -- P10 · My referrals sees it
    r := pg_temp.call_as(r1, 'select public.referral_my_invites()');
    t_name := t_name || text 'P10 referrer sees paid 4, enrolled 2 and 5 rewards'; t_det := t_det || ((r->'totals')::text || ' rewards=' || jsonb_array_length(r->'rewards'));
    t_pass := t_pass || ((r->'totals'->>'paid')::int = 4 and (r->'totals'->>'enrolled')::int = 2 and jsonb_array_length(r->'rewards') = 5);

    -- P11 · the notice outbox
    r := public.referral_notify_claim('{}');
    t_name := t_name || text 'P11a sending off → mode off, nothing claimed'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'mode' = 'off' and jsonb_array_length(r->'jobs') = 0);
    perform pg_temp.flag('referral_send', 'test');
    r := public.referral_notify_claim('{}');
    t_name := t_name || text 'P11b test mode without a test recipient → off'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'why' = 'no_test_recipient');
    perform pg_temp.flag('referral_test_email', 'zzpaid-test@example.invalid');
    r := public.referral_notify_claim('{"limit":10}');
    t_name := t_name || text 'P11c test mode: our 3 notices claimed, sent to the test address, no WhatsApp without a template';
    t_det := t_det || left(r::text, 300);
    t_pass := t_pass || (jsonb_array_length(r->'jobs') = 3
                         and not exists (select 1 from jsonb_array_elements(r->'jobs') j where j->>'email' <> 'zzpaid-test@example.invalid' or j->>'phone' is not null)
                         and exists (select 1 from jsonb_array_elements(r->'jobs') j where j->>'friend_name' = 'Friend One' and j->>'referrer_name' = 'Riya Sharma' and j->>'kind' = 'friend_paid'));
    r2j := public.referral_notify_claim('{}');
    t_name := t_name || text 'P11d a claimed notice is not handed out twice'; t_det := t_det || r2j::text;
    t_pass := t_pass || (jsonb_array_length(r2j->'jobs') = 0);
    r2j := public.referral_notify_done(jsonb_build_object('id', r->'jobs'->0->>'id', 'claimed_at', '2001-01-01', 'sent', '["email"]'::jsonb, 'failed', '[]'::jsonb));
    t_name := t_name || text 'P11e done with a wrong claim time → not_claimed'; t_det := t_det || r2j::text;
    t_pass := t_pass || (r2j->>'error' = 'not_claimed');
    r2j := public.referral_notify_done(jsonb_build_object('id', r->'jobs'->0->>'id', 'claimed_at', r->'jobs'->0->>'claimed_at', 'sent', '["email"]'::jsonb, 'failed', '[]'::jsonb));
    select count(*) into n from public.referral_notifications x where x.id = (r->'jobs'->0->>'id')::uuid and x.status = 'sent' and x.test and 'email' = any (x.sent_channels);
    t_name := t_name || text 'P11f done: sent, marked as a test send'; t_det := t_det || (r2j::text || ' ' || n);
    t_pass := t_pass || (r2j->>'ok' = 'true' and n = 1);
    r2j := public.referral_notify_done(jsonb_build_object('id', r->'jobs'->1->>'id', 'claimed_at', r->'jobs'->1->>'claimed_at', 'sent', '[]'::jsonb, 'failed', '["email"]'::jsonb, 'error', 'SMTP 500: Boom!'));
    select count(*) into n from public.referral_notifications x where x.id = (r->'jobs'->1->>'id')::uuid and x.status = 'failed' and x.last_error = 'smtp 500: boom';
    t_name := t_name || text 'P11g done with a failure: failed, error code cleaned'; t_det := t_det || (r2j::text || ' ' || n);
    t_pass := t_pass || (n = 1);
    r2j := public.referral_notify_done('{"id":"x","claimed_at":"y","sent":[],"failed":[]}');
    t_name := t_name || text 'P11h done with bad input → bad_request'; t_det := t_det || r2j::text;
    t_pass := t_pass || (r2j->>'error' = 'bad_request');

    -- P12 · the new setting
    r := pg_temp.call_as(adm, 'select public.referral_admin_setting_set(''{"key":"referral_paid_wa_template","value":"vedam_referral_friend_paid"}''::jsonb)');
    r2j := pg_temp.call_as(adm, 'select public.referral_admin_setting_set(''{"key":"referral_paid_wa_template","value":"Bad Name!"}''::jsonb)');
    t_name := t_name || text 'P12a admin sets the paid template; a bad name is refused'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'ok' = 'true' and r2j->>'error' = 'bad_value');
    r := pg_temp.call_as(adm, 'select public.referral_admin_settings()');
    r2j := pg_temp.call_as(r1, 'select public.referral_admin_setting_set(''{"key":"referral_paid_wa_template","value":"none"}''::jsonb)');
    t_name := t_name || text 'P12b settings list it; a non-admin cannot change it'; t_det := t_det || (coalesce(r->>'referral_paid_wa_template', 'null') || ' ' || r2j::text);
    t_pass := t_pass || (r->>'referral_paid_wa_template' = 'vedam_referral_friend_paid' and r2j->>'sqlstate' = '42501');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_paid_tests();
