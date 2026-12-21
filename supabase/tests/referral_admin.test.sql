-- Referral Program · Phase 6 (admin pages) · database tests for migration 0240 — STAGING ONLY
--
-- How to run: apply 0231, 0232, 0234, 0235, 0238, 0239 and 0240 on staging, then paste this whole file into the staging SQL
-- editor or run it through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Other people's staging data may exist, so the numbers are checked as the CHANGE between a reading taken before the
-- fake data and one taken after it. Fake data only: @example.invalid e-mails (plus one @vedam.org address for the staff
-- rule), phones 60000007xx. Refuses to run unless app_flags.environment = 'staging'.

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
  values (p_uid, now(), 'ZZADM-' || p_uid::text, 'cashfree', 1000);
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

create or replace function pg_temp.inv(p_uid uuid, p_body jsonb)
returns uuid language plpgsql as $$
declare r jsonb;
begin
  r := pg_temp.call_as(p_uid, format('select public.referral_create_invite(%L::jsonb)', p_body::text));
  if r->>'code' is distinct from 'OK' then raise exception 'invite setup failed: %', r; end if;
  return (r->>'invite_id')::uuid;
end $$;

create or replace function pg_temp.bind(p_uid uuid, p_inv uuid)
returns jsonb language sql as $$
  select public.referral_coupon_for(jsonb_build_object('user_id', p_uid,
           'token', (select token from public.referral_invites where id = p_inv)));
$$;

create or replace function pg_temp.pay(p_uid uuid, p_code text)
returns void language plpgsql as $$
declare v_ord text := 'ZZADMPAY_' || replace(gen_random_uuid()::text, '-', '');
begin
  insert into public.lead_manager (lead_id) values (p_uid) on conflict (lead_id) do nothing;
  insert into public.vsat_payment_orders (cf_order_id, lead_id, attempt, base_amount, discount, discount_coupon, amount, currency, status)
  values (v_ord, p_uid, 1, 1000, case when p_code is null then 0 else 800 end, p_code,
          case when p_code is null then 1000 else 200 end, 'INR', 'created');
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount)
  values (p_uid, now(), v_ord, 'cashfree', case when p_code is null then 1000 else 200 end);
end $$;

-- a number inside a performance answer, by path ("funnel,paid")
create or replace function pg_temp.num(p jsonb, p_path text) returns numeric language sql as $$
  select coalesce((p #>> string_to_array(p_path, ','))::numeric, 0);
$$;

-- how often a code appears in the attempts list
create or replace function pg_temp.att(p jsonb, p_code text) returns numeric language sql as $$
  select coalesce((select (x->>'n')::numeric from jsonb_array_elements(p->'attempts') x where x->>'code' = p_code), 0);
$$;

create or replace function pg_temp.run_referral_admin_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; r1 uuid; f1 uuid; f2 uuid; f3 uuid; fi uuid;
  a uuid; b uuid; c uuid; e uuid; s_each uuid; w_id uuid;
  p0 jsonb; p1 jsonb; r jsonb; r2j jsonb; v_today text; v_future text; d text;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zzadm-adm@example.invalid', '+916000000701');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    -- reading BEFORE any fake referral data (all time)
    p0 := pg_temp.call_as(adm, 'select public.referral_admin_performance(''{}''::jsonb)');

    r1 := pg_temp.mk_user('zzadm-r1@example.invalid', '+916000000702', 'Riya Sharma');  perform pg_temp.mk_paid(r1);
    f1 := pg_temp.mk_user('zzadm-f1@example.invalid', '+916000000710');
    f2 := pg_temp.mk_user('zzadm-f2@example.invalid', '+916000000711');
    f3 := pg_temp.mk_user('zzadm-f3@example.invalid', '+916000000712');
    fi := pg_temp.mk_user('zzadm-staff@vedam.org',    '+916000000713');   -- staff friend: left out of every number
    perform pg_temp.flag('referral_live', 'on');
    perform pg_temp.flag('referral_applicant_rule', 'paid');
    perform pg_temp.flag('referral_new_lead_only', 'off');
    perform pg_temp.flag('referral_daily_invite_cap', '20');
    perform pg_temp.flag('referral_live_invite_cap', '20');
    perform pg_temp.flag('referral_friend_discount', '800');
    perform pg_temp.flag('referral_valid_hours', '48');
    perform pg_temp.flag('referral_send', 'off');
    update public.referral_slabs set active = false where active;
    insert into public.referral_slabs (kind, threshold, reward_label, reward_value) values ('each_paid', null, 'T each', 500) returning id into s_each;

    a := pg_temp.inv(r1, '{"friend_name":"Friend One","friend_phone":"6000000710"}');
    b := pg_temp.inv(r1, '{"friend_name":"Friend Two","friend_phone":"6000000711"}');
    c := pg_temp.inv(r1, '{"friend_name":"Friend Three","friend_phone":"6000000712"}');
    e := pg_temp.inv(r1, '{"friend_name":"Friend Staff","friend_phone":"6000000713"}');
    perform pg_temp.bind(f1, a); perform pg_temp.bind(f2, b); perform pg_temp.bind(fi, e);
    insert into public.lead_manager (lead_id) values (f2) on conflict (lead_id) do nothing;   -- a lead who has not paid
    perform pg_temp.pay(f1, (select coupon_code from public.referral_invites where id = a));   -- friend pays with the code
    perform pg_temp.pay(fi, (select coupon_code from public.referral_invites where id = e));   -- staff friend pays
    update public.referral_invites set expires_at = now() - interval '1 minute' where id = c;  -- never opened, ran out
    insert into public.referral_invite_attempts (user_id, code, source) values (r1, 'ZZ_TEST_CODE', 'db');

    -- A1 · access
    r := pg_temp.call_as(r1, 'select public.referral_admin_performance(''{}''::jsonb)');
    r2j := pg_temp.call_as(null, 'select public.referral_admin_performance(''{}''::jsonb)', true);
    t_name := t_name || text 'A1a performance: a logged-in non-admin and anon are refused'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r2j->>'sqlstate' = '42501');
    r := pg_temp.call_as(r1, 'select to_jsonb(public.referral__friend_internal(''x@vedam.org'', null))');
    t_name := t_name || text 'A1b the private staff helper cannot be called from a browser'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(r1, 'select public.referral_admin_rewards(''{}''::jsonb)');
    t_name := t_name || text 'A1c rewards queue: a non-admin is refused'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');

    -- A2 · bad input
    r := pg_temp.call_as(adm, 'select public.referral_admin_performance(''{"from":"2026-12-01","limit":5}''::jsonb)');
    t_name := t_name || text 'A2a unknown request key → bad_request'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'error' = 'bad_request');
    r := pg_temp.call_as(adm, 'select public.referral_admin_performance(''{"from":"2026-13-45"}''::jsonb)');
    r2j := pg_temp.call_as(adm, 'select public.referral_admin_performance(''{"from":"1 Dec"}''::jsonb)');
    t_name := t_name || text 'A2b impossible or wrongly written date → bad_date'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'error' = 'bad_date' and r2j->>'error' = 'bad_date');
    r := pg_temp.call_as(adm, 'select public.referral_admin_performance(''{"from":"2026-12-10","to":"2026-12-01"}''::jsonb)');
    r2j := pg_temp.call_as(adm, 'select public.referral_admin_performance(''[1]''::jsonb)');
    t_name := t_name || text 'A2c from after to → bad_date; not an object → bad_request'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'error' = 'bad_date' and r2j->>'error' = 'bad_request');

    -- reading AFTER (all time)
    p1 := pg_temp.call_as(adm, 'select public.referral_admin_performance(''{}''::jsonb)');

    -- A3 · funnel (staff friend left out)
    d := format('invites %s signed_up %s paid %s expired %s sent %s',
                pg_temp.num(p1, 'funnel,invites') - pg_temp.num(p0, 'funnel,invites'),
                pg_temp.num(p1, 'funnel,signed_up') - pg_temp.num(p0, 'funnel,signed_up'),
                pg_temp.num(p1, 'funnel,paid') - pg_temp.num(p0, 'funnel,paid'),
                pg_temp.num(p1, 'funnel,expired') - pg_temp.num(p0, 'funnel,expired'),
                pg_temp.num(p1, 'funnel,sent') - pg_temp.num(p0, 'funnel,sent'));
    t_name := t_name || text 'A3a funnel: +3 invites (staff one left out), +2 signed up, +1 paid, +1 expired, 0 sent'; t_det := t_det || d;
    t_pass := t_pass || (d = 'invites 3 signed_up 2 paid 1 expired 1 sent 0');
    t_name := t_name || text 'A3b this week is in the weekly list with the new invites';
    t_det := t_det || coalesce((select x::text from jsonb_array_elements(p1->'weekly') x
                                 where x->>'week' = date_trunc('week', now() at time zone 'Asia/Kolkata')::date::text), 'missing');
    t_pass := t_pass || exists (select 1 from jsonb_array_elements(p1->'weekly') x
                                 where x->>'week' = date_trunc('week', now() at time zone 'Asia/Kolkata')::date::text
                                   and (x->>'invites')::int >= 3);

    -- A4 · payments: referral share (staff payment left out)
    d := format('all %s referral %s', pg_temp.num(p1, 'payments,all_paid') - pg_temp.num(p0, 'payments,all_paid'),
                pg_temp.num(p1, 'payments,referral_paid') - pg_temp.num(p0, 'payments,referral_paid'));
    t_name := t_name || text 'A4 payments: +2 in all (referrer + friend; staff left out), +1 referred'; t_det := t_det || d;
    t_pass := t_pass || (d = 'all 2 referral 1');

    -- A5 · rewards and their cost
    d := format('earned %s paid_friends %s cost %s', pg_temp.num(p1, 'rewards,earned') - pg_temp.num(p0, 'rewards,earned'),
                pg_temp.num(p1, 'rewards,paid_friends') - pg_temp.num(p0, 'rewards,paid_friends'),
                pg_temp.num(p1, 'rewards,cost') - pg_temp.num(p0, 'rewards,cost'));
    t_name := t_name || text 'A5a one reward earned for the paying friend (none for staff); no cost until approved'; t_det := t_det || d;
    t_pass := t_pass || (d = 'earned 1 paid_friends 1 cost 0');
    select id into w_id from public.referral_rewards where invite_id = a and slab_id = s_each;
    r := pg_temp.call_as(adm, format('select public.referral_admin_reward_set(%L::jsonb)', jsonb_build_object('id', w_id, 'status', 'approved')::text));
    r2j := pg_temp.call_as(adm, 'select public.referral_admin_performance(''{}''::jsonb)');
    d := format('approved %s cost %s', pg_temp.num(r2j, 'rewards,approved') - pg_temp.num(p0, 'rewards,approved'),
                pg_temp.num(r2j, 'rewards,cost') - pg_temp.num(p0, 'rewards,cost'));
    t_name := t_name || text 'A5b after approval the ₹500 counts as cost'; t_det := t_det || (r::text || ' ' || d);
    t_pass := t_pass || (r->>'ok' = 'true' and d = 'approved 1 cost 500');

    -- A6 · refused attempts by code
    t_name := t_name || text 'A6 refused attempts are listed by code; successes (OK, PAID) are not; staff payment is flagged';
    t_det := t_det || format('zz %s ok %s paid %s internal %s', pg_temp.att(p1, 'ZZ_TEST_CODE') - pg_temp.att(p0, 'ZZ_TEST_CODE'),
                             pg_temp.att(p1, 'OK'), pg_temp.att(p1, 'PAID'), pg_temp.att(p1, 'PAID_INTERNAL') - pg_temp.att(p0, 'PAID_INTERNAL'));
    t_pass := t_pass || (pg_temp.att(p1, 'ZZ_TEST_CODE') - pg_temp.att(p0, 'ZZ_TEST_CODE') = 1 and pg_temp.att(p1, 'OK') = 0
                     and pg_temp.att(p1, 'PAID') = 0 and pg_temp.att(p1, 'PAID_INTERNAL') - pg_temp.att(p0, 'PAID_INTERNAL') = 1);

    -- A7 · lead-to-paid: users who referred vs those who did not
    d := format('ref leads %s ref paid %s other paid %s other leads %s',
                pg_temp.num(p1, 'lead_to_paid,referrers,leads') - pg_temp.num(p0, 'lead_to_paid,referrers,leads'),
                pg_temp.num(p1, 'lead_to_paid,referrers,paid') - pg_temp.num(p0, 'lead_to_paid,referrers,paid'),
                pg_temp.num(p1, 'lead_to_paid,others,paid') - pg_temp.num(p0, 'lead_to_paid,others,paid'),
                pg_temp.num(p1, 'lead_to_paid,others,leads') - pg_temp.num(p0, 'lead_to_paid,others,leads'));
    t_name := t_name || text 'A7 lead-to-paid: the referrer is +1 lead / +1 paid; others +1 paid (friend), ≥ +2 leads; staff left out';
    t_det := t_det || d;
    t_pass := t_pass || (pg_temp.num(p1, 'lead_to_paid,referrers,leads') - pg_temp.num(p0, 'lead_to_paid,referrers,leads') = 1
                     and pg_temp.num(p1, 'lead_to_paid,referrers,paid') - pg_temp.num(p0, 'lead_to_paid,referrers,paid') = 1
                     and pg_temp.num(p1, 'lead_to_paid,others,paid') - pg_temp.num(p0, 'lead_to_paid,others,paid') = 1
                     and pg_temp.num(p1, 'lead_to_paid,others,leads') - pg_temp.num(p0, 'lead_to_paid,others,leads') >= 2);

    -- A8 · the period
    v_today := (now() at time zone 'Asia/Kolkata')::date::text;
    v_future := ((now() at time zone 'Asia/Kolkata')::date + 30)::text;
    r := pg_temp.call_as(adm, format('select public.referral_admin_performance(%L::jsonb)', jsonb_build_object('from', v_today, 'to', v_today)::text));
    t_name := t_name || text 'A8a today (IST) holds the new invites and payments'; t_det := t_det || coalesce(r->>'funnel', r::text);
    t_pass := t_pass || (pg_temp.num(r, 'funnel,invites') >= 3 and pg_temp.num(r, 'payments,referral_paid') >= 1 and r->>'from' = v_today);
    r := pg_temp.call_as(adm, format('select public.referral_admin_performance(%L::jsonb)', jsonb_build_object('from', v_future)::text));
    t_name := t_name || text 'A8b a period in the future is empty'; t_det := t_det || coalesce(r->>'funnel', r::text);
    t_pass := t_pass || (pg_temp.num(r, 'funnel,invites') = 0 and pg_temp.num(r, 'payments,all_paid') = 0 and pg_temp.num(r, 'rewards,earned') = 0);

    -- A9 · rewards queue carries the referrer's contact (to send the voucher)
    r := pg_temp.call_as(adm, format('select public.referral_admin_rewards(%L::jsonb)', jsonb_build_object('referrer_id', r1)::text));
    t_name := t_name || text 'A9 rewards queue row has the referrer e-mail, phone and kind'; t_det := t_det || coalesce(r->'rows'->0->>'referrer_email', r::text);
    t_pass := t_pass || (r->'rows'->0->>'referrer_email' = 'zzadm-r1@example.invalid' and r->'rows'->0->>'referrer_phone' is not null
                     and r->'rows'->0->>'referrer_kind' = 'applicant' and r->'counts'->>'approved' = '1');

    -- A10 · reading changes nothing
    t_name := t_name || text 'A10 the performance reading does not change any invite';
    t_det := t_det || (select string_agg(status, ',' order by status) from public.referral_invites where referrer_id = r1);
    t_pass := t_pass || ((select string_agg(status, ',' order by status) from public.referral_invites where referrer_id = r1)
                          = 'created,paid,paid,signed_up');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_admin_tests();
