-- Referral Program · reward menu for the referrer's page · database tests for migration 0247 — STAGING ONLY
--
-- How to run: apply 0231 … 0240 and 0247 on staging, then paste this whole file into the staging SQL editor or run it
-- through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only: @example.invalid e-mails (plus one @vedam.org address for the staff rule), phones 60000008xx.
-- Refuses to run unless app_flags.environment = 'staging'.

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
  values (p_uid, now(), 'ZZMENU-' || p_uid::text, 'cashfree', 1000);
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
declare v_ord text := 'ZZMENUPAY_' || replace(gen_random_uuid()::text, '-', '');
begin
  insert into public.lead_manager (lead_id) values (p_uid) on conflict (lead_id) do nothing;
  insert into public.vsat_payment_orders (cf_order_id, lead_id, attempt, base_amount, discount, discount_coupon, amount, currency, status)
  values (v_ord, p_uid, 1, 1000, case when p_code is null then 0 else 800 end, p_code,
          case when p_code is null then 1000 else 200 end, 'INR', 'created');
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount)
  values (p_uid, now(), v_ord, 'cashfree', case when p_code is null then 1000 else 200 end);
end $$;

create or replace function pg_temp.menu(p_uid uuid) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, 'select public.referral_my_reward_menu()');
$$;

-- one slab of a menu answer, by its label
create or replace function pg_temp.slab(p jsonb, p_label text) returns jsonb language sql as $$
  select x from jsonb_array_elements(coalesce(p->'slabs', '[]'::jsonb)) x where x->>'label' = p_label limit 1;
$$;

create or replace function pg_temp.run_referral_reward_menu_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  r1 uuid; r2 uuid; nobody uuid; f1 uuid; f2 uuid; fi uuid;
  a uuid; b uuid; e uuid; n_rewards bigint; n_invites bigint;
  m jsonb; m2 jsonb; d text;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    r1     := pg_temp.mk_user('zzmenu-r1@example.invalid', '+916000000801', 'Riya Sharma');  perform pg_temp.mk_paid(r1);
    r2     := pg_temp.mk_user('zzmenu-r2@example.invalid', '+916000000802', 'Second Referrer'); perform pg_temp.mk_paid(r2);
    nobody := pg_temp.mk_user('zzmenu-nobody@example.invalid', '+916000000803');              -- logged in, has not paid: may not refer
    f1 := pg_temp.mk_user('zzmenu-f1@example.invalid', '+916000000810');
    f2 := pg_temp.mk_user('zzmenu-f2@example.invalid', '+916000000811');
    fi := pg_temp.mk_user('zzmenu-staff@vedam.org',    '+916000000812');                      -- staff friend: never counts
    perform pg_temp.flag('referral_live', 'on');
    perform pg_temp.flag('referral_applicant_rule', 'paid');
    perform pg_temp.flag('referral_new_lead_only', 'off');
    perform pg_temp.flag('referral_daily_invite_cap', '20');
    perform pg_temp.flag('referral_live_invite_cap', '20');
    perform pg_temp.flag('referral_friend_discount', '800');
    perform pg_temp.flag('referral_valid_hours', '48');
    perform pg_temp.flag('referral_send', 'off');
    update public.referral_slabs set active = false where active;
    insert into public.referral_slabs (kind, threshold, reward_label, reward_value, active) values
      ('each_enrolled', null, 'T enrolled', 30000, true),      -- inserted out of order on purpose
      ('paid_milestone', 3,   'T three',    2000,  true),
      ('each_paid',      null, 'T each',    500,   true),
      ('paid_milestone', 1,   'T one',      1000,  true),
      ('paid_milestone', 5,   'T off',      5000,  false);     -- switched off: must never be shown

    -- M1 · not logged in
    m := pg_temp.call_as(null, 'select public.referral_my_reward_menu()', true);
    t_name := t_name || text 'M1 anon cannot call the function (42501)'; t_det := t_det || m::text;
    t_pass := t_pass || (m->>'sqlstate' = '42501');

    -- M2 · logged in but may not refer → empty menu, no error
    m := pg_temp.menu(nobody);
    t_name := t_name || text 'M2 a user who may not refer gets ok + an empty menu'; t_det := t_det || m::text;
    t_pass := t_pass || (m->>'ok' = 'true' and jsonb_array_length(m->'slabs') = 0 and m->>'counted_paid' = '0');

    -- M3 · eligible referrer, no friends yet: active slabs only, in reading order
    m := pg_temp.menu(r1);
    d := (select string_agg(x->>'label', ' > ' order by o) from jsonb_array_elements(m->'slabs') with ordinality t(x, o));
    t_name := t_name || text 'M3a active slabs only, ordered: each paid > milestones by count > each enrolled'; t_det := t_det || coalesce(d, m::text);
    t_pass := t_pass || (d = 'T each > T one > T three > T enrolled');
    t_name := t_name || text 'M3b nothing counted or earned before any friend pays';
    t_det := t_det || format('counted %s earned %s', m->>'counted_paid', (select sum((x->>'earned')::int) from jsonb_array_elements(m->'slabs') x));
    t_pass := t_pass || (m->>'counted_paid' = '0' and (select sum((x->>'earned')::int) from jsonb_array_elements(m->'slabs') x) = 0);
    d := (select string_agg(k, ',' order by k) from jsonb_object_keys(m->'slabs'->0) k);
    t_name := t_name || text 'M3c a slab carries only kind, threshold, label, value, earned (no ids)'; t_det := t_det || d;
    t_pass := t_pass || (d = 'earned,kind,label,threshold,value'
                     and (select string_agg(k, ',' order by k) from jsonb_object_keys(m) k) = 'counted_paid,ok,slabs');
    t_name := t_name || text 'M3d value and threshold are the admin''s numbers'; t_det := t_det || pg_temp.slab(m, 'T three')::text;
    t_pass := t_pass || ((pg_temp.slab(m, 'T three')->>'value')::numeric = 2000 and pg_temp.slab(m, 'T three')->>'threshold' = '3'
                     and pg_temp.slab(m, 'T three')->>'kind' = 'paid_milestone' and pg_temp.slab(m, 'T each')->>'threshold' is null);

    -- M4 · one friend pays with the code
    a := pg_temp.inv(r1, '{"friend_name":"Friend One","friend_phone":"6000000810"}');
    b := pg_temp.inv(r1, '{"friend_name":"Friend Two","friend_phone":"6000000811"}');
    e := pg_temp.inv(r1, '{"friend_name":"Friend Staff","friend_phone":"6000000812"}');
    perform pg_temp.bind(f1, a); perform pg_temp.bind(f2, b); perform pg_temp.bind(fi, e);
    perform pg_temp.pay(f1, (select coupon_code from public.referral_invites where id = a));
    m := pg_temp.menu(r1);
    t_name := t_name || text 'M4 one paid friend: counted 1, "each" earned 1, milestone 1 earned, milestone 3 not';
    t_det := t_det || format('counted %s each %s one %s three %s enrolled %s', m->>'counted_paid', pg_temp.slab(m, 'T each')->>'earned',
                             pg_temp.slab(m, 'T one')->>'earned', pg_temp.slab(m, 'T three')->>'earned', pg_temp.slab(m, 'T enrolled')->>'earned');
    t_pass := t_pass || (m->>'counted_paid' = '1' and pg_temp.slab(m, 'T each')->>'earned' = '1' and pg_temp.slab(m, 'T one')->>'earned' = '1'
                     and pg_temp.slab(m, 'T three')->>'earned' = '0' and pg_temp.slab(m, 'T enrolled')->>'earned' = '0');

    -- M5 · a staff friend pays: paid, but never counted
    perform pg_temp.pay(fi, (select coupon_code from public.referral_invites where id = e));
    m := pg_temp.menu(r1);
    t_name := t_name || text 'M5 a staff friend who pays is not counted and earns nothing';
    t_det := t_det || format('counted %s each %s invite %s', m->>'counted_paid', pg_temp.slab(m, 'T each')->>'earned', (select status from public.referral_invites where id = e));
    t_pass := t_pass || (m->>'counted_paid' = '1' and pg_temp.slab(m, 'T each')->>'earned' = '1' and (select status from public.referral_invites where id = e) = 'paid');

    -- M6 · another referrer sees the same menu but only their own counts
    m2 := pg_temp.menu(r2);
    t_name := t_name || text 'M6 another referrer: same menu, own counts (0), nothing of the first referrer';
    t_det := t_det || format('slabs %s counted %s earned %s', jsonb_array_length(m2->'slabs'), m2->>'counted_paid',
                             (select sum((x->>'earned')::int) from jsonb_array_elements(m2->'slabs') x));
    t_pass := t_pass || (jsonb_array_length(m2->'slabs') = 4 and m2->>'counted_paid' = '0'
                     and (select sum((x->>'earned')::int) from jsonb_array_elements(m2->'slabs') x) = 0);

    -- M7 · a cancelled reward no longer shows as earned
    update public.referral_rewards set status = 'cancelled', cancelled_at = now()
     where referrer_id = r1 and slab_id = (select id from public.referral_slabs where reward_label = 'T one' and active);
    m := pg_temp.menu(r1);
    t_name := t_name || text 'M7 a cancelled reward is not counted as earned'; t_det := t_det || format('one %s each %s', pg_temp.slab(m, 'T one')->>'earned', pg_temp.slab(m, 'T each')->>'earned');
    t_pass := t_pass || (pg_temp.slab(m, 'T one')->>'earned' = '0' and pg_temp.slab(m, 'T each')->>'earned' = '1');

    -- M8 · an admin switches a reward off: it leaves the menu at once
    update public.referral_slabs set active = false where reward_label = 'T three';
    m := pg_temp.menu(r1);
    t_name := t_name || text 'M8 a reward switched off by an admin is gone from the menu'; t_det := t_det || (select string_agg(x->>'label', ' > ') from jsonb_array_elements(m->'slabs') x);
    t_pass := t_pass || (pg_temp.slab(m, 'T three') is null and jsonb_array_length(m->'slabs') = 3);

    -- M9 · reading changes nothing
    select count(*) into n_rewards from public.referral_rewards where referrer_id = r1;
    select count(*) into n_invites from public.referral_invites where referrer_id = r1;
    perform pg_temp.menu(r1); perform pg_temp.menu(r1);
    t_name := t_name || text 'M9 reading the menu writes nothing';
    t_det := t_det || format('rewards %s invites %s statuses %s', n_rewards, n_invites, (select string_agg(status, ',' order by status) from public.referral_invites where referrer_id = r1));
    t_pass := t_pass || ((select count(*) from public.referral_rewards where referrer_id = r1) = n_rewards
                     and (select count(*) from public.referral_invites where referrer_id = r1) = n_invites
                     and (select string_agg(status, ',' order by status) from public.referral_invites where referrer_id = r1) = 'paid,paid,signed_up');

    -- M10 · blocked referrer → empty menu
    update public.referral_referrers set status = 'blocked', status_reason = 'db-test' where user_id = r1;
    m := pg_temp.menu(r1);
    t_name := t_name || text 'M10 a blocked referrer gets an empty menu'; t_det := t_det || m::text;
    t_pass := t_pass || (m->>'ok' = 'true' and jsonb_array_length(m->'slabs') = 0 and m->>'counted_paid' = '0');

    -- M11 · program off → empty menu for everyone
    perform pg_temp.flag('referral_live', 'off');
    m2 := pg_temp.menu(r2);
    t_name := t_name || text 'M11 program switched off: empty menu'; t_det := t_det || m2::text;
    t_pass := t_pass || (m2->>'ok' = 'true' and jsonb_array_length(m2->'slabs') = 0);

    -- M12 · how the function is built and who may run it
    t_name := t_name || text 'M12 security definer, stable, empty search_path; anon / public cannot execute, authenticated can';
    select format('secdef %s vol %s cfg %s anon %s auth %s', p.prosecdef, p.provolatile, p.proconfig,
                  has_function_privilege('anon', p.oid, 'execute'), has_function_privilege('authenticated', p.oid, 'execute')) into d
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'referral_my_reward_menu';
    t_det := t_det || coalesce(d, 'function missing');
    t_pass := t_pass || coalesce((select p.prosecdef and p.provolatile = 's' and p.proconfig = array['search_path=""']
                                         and not has_function_privilege('anon', p.oid, 'execute') and has_function_privilege('authenticated', p.oid, 'execute')
                                         and not exists (select 1 from aclexplode(p.proacl) x where x.grantee = 0 and x.privilege_type = 'EXECUTE')
                                    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                                   where n.nspname = 'public' and p.proname = 'referral_my_reward_menu'), false);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_reward_menu_tests();
