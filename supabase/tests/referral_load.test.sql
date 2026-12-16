-- Referral Program · Phase 7 · load check at volume — STAGING ONLY
--
-- What it does (docs/playbooks/test-security.md → "Load"):
--   builds a synthetic volume far above the pilot (1,000 referrers, ~20,500 invites with their coupons, 2,000 rewards,
--   50,000 attempt-log rows, 1,000 notices, 5,000 campus students), refreshes the planner statistics, then
--   · times every function a student, an admin and the server call (5 runs each: fastest / slowest, in ms) against a budget,
--   · checks with EXPLAIN that the hot lookups use an index (no full scan of the big tables),
--   · fires a burst of 30 invite attempts from one referrer: the daily cap and the attempt limit must hold.
--
-- Limits of this check: it runs on ONE database connection, so it measures the cost of each call at volume, not the
-- contention between many users at the same moment, and not the Vercel routes in front of the database.
--
-- How to run: paste this whole file into the staging SQL editor or run it through the Supabase MCP (takes well under a minute).
-- The last statement returns one row per check: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only: zzload-*@example.invalid, phones 60001xxxxx – 6010xxxxxx. Refuses to run unless app_flags.environment = 'staging'.

create or replace function pg_temp.flag(p_key text, p_val text)
returns void language sql as $$
  insert into public.app_flags (key, value, updated_by) values (p_key, p_val, 'db-test')
  on conflict (key) do update set value = excluded.value, updated_at = now(), updated_by = 'db-test';
$$;

-- Runs one statement p_runs times as a role and reports the fastest and the slowest run (ms).
create or replace function pg_temp.tm(p_role text, p_uid uuid, p_sql text, p_runs int default 5,
                                      out best numeric, out worst numeric, out last jsonb, out st text)
language plpgsql as $$
declare t0 timestamptz; ms numeric; i int;
begin
  worst := 0; st := '00000';
  for i in 1 .. p_runs loop
    if p_role = 'service' then
      perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
      set local role service_role;
    elsif p_role = 'user' then
      perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
      set local role authenticated;
    end if;
    t0 := clock_timestamp();
    begin
      execute p_sql into last;
    exception when others then st := sqlstate;
    end;
    ms := extract(epoch from clock_timestamp() - t0) * 1000;
    reset role;
    perform set_config('request.jwt.claims', '', true);
    best := least(coalesce(best, ms), ms); worst := greatest(worst, ms);
  end loop;
  best := round(best, 1); worst := round(worst, 1);
end $$;

-- The plan of a query as one text.
create or replace function pg_temp.plan_of(p_sql text)
returns text language plpgsql as $$
declare rec record; out text := '';
begin
  for rec in execute 'explain ' || p_sql loop out := out || rec."QUERY PLAN" || ' / '; end loop;
  return out;
end $$;

-- A short code part from a number, using only the characters a referral code may have (A–Z, 2–9).
create or replace function pg_temp.codepart(p_n bigint, p_len int)
returns text language sql immutable as $$
  select translate(upper(lpad(to_hex(p_n), p_len, '0')), '01', 'GH');
$$;

create or replace function pg_temp.run_referral_load_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  n_ref constant int := 1000; per constant int := 20; n_heavy constant int := 480;
  adm uuid; u_h uuid; u_l uuid; u_b uuid; slab uuid; z record; z2 record; z3 record; z4 record; d text; i int; r jsonb;
  t0 timestamptz; ms numeric; worst numeric; n_ok int := 0; n_cap int := 0; n_rl int := 0; codes text := '';
  plans text := ''; bad_plans text := ''; q text; f record; imp jsonb;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    t0 := clock_timestamp();
    perform pg_temp.flag('referral_live', 'campus');
    perform pg_temp.flag('referral_daily_invite_cap', '10');
    perform pg_temp.flag('referral_live_invite_cap', '20');
    perform pg_temp.flag('referral_send', 'test');
    perform pg_temp.flag('referral_test_email', 'zzload-test@example.invalid');

    -- accounts: 1,000 referrers + 1 admin + 5 friends who will pay
    insert into auth.users (id, email, phone, aud, role, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
    select gen_random_uuid(), 'zzload-' || lpad(g::text, 4, '0') || '@example.invalid', '9160001' || lpad(g::text, 5, '0'),
           'authenticated', 'authenticated', now(), now(), '{}'::jsonb
      from generate_series(1, n_ref) g;
    create temp table zzl_ref on commit drop as
      select u.id, row_number() over (order by u.email)::int as g from auth.users u where u.email like 'zzload-____@example.invalid';
    insert into public.profiles (id, email, full_name)
    select r.id, 'zzload-' || lpad(r.g::text, 4, '0') || '@example.invalid', 'Load Referrer ' || r.g from zzl_ref r
    on conflict (id) do update set full_name = excluded.full_name;
    adm := gen_random_uuid();
    insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (adm, 'zzload-adm@example.invalid', 'authenticated', 'authenticated', now(), '{}'::jsonb);
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    select id into u_h from zzl_ref where g = 1;   -- heavy referrer: 500 invites
    select id into u_l from zzl_ref where g = 2;   -- normal referrer, used for new invites
    select id into u_b from zzl_ref where g = 4;   -- burst referrer

    insert into public.referral_referrers (user_id, kind, code)
    select id, case when g % 2 = 0 or g = 1 then 'campus' else 'applicant' end, 'ZZL' || pg_temp.codepart(g, 5) from zzl_ref;

    -- campus list: 5,000 students; the three referrers we act as are on it and linked
    insert into public.referral_campus_students (email, mobile, full_name, campus)
    select 'zzlc-' || g || '@example.invalid', '6002' || lpad(g::text, 6, '0'), 'Load Student ' || g, case when g % 2 = 0 then 'Pune' else 'Gurugram' end
      from generate_series(1, 5000) g;
    insert into public.referral_campus_students (email, full_name, campus, user_id, linked_at)
    select 'zzload-' || lpad(r.g::text, 4, '0') || '@example.invalid', 'Load Referrer ' || r.g, 'Pune', r.id, now() from zzl_ref r where r.g in (1, 2, 4);

    -- invites (+ one coupon each): 20 per referrer, 10 of them still live, 4 of those waiting in the send queue
    create temp table zzl_inv on commit drop as
      select gen_random_uuid() as id, gen_random_uuid() as coupon_id, r.id as referrer_id, r.g, s as k, ((r.g - 1) * per + s)::bigint as n
        from zzl_ref r, generate_series(1, per) s
      union all
      select gen_random_uuid(), gen_random_uuid(), r.id, r.g, 20, (900000 + s)::bigint
        from zzl_ref r, generate_series(1, n_heavy) s where r.g = 1;
    insert into public.vsat_coupons (id, code, coupon_type, discount_type, amount, valid_from, valid_to, active, max_uses, used_count, visible_at_checkout, note)
    select coupon_id, 'REFZZ' || pg_temp.codepart(n, 5), 'referral', 'flat', 800, now() - interval '8 days', now() + interval '2 days', true, 1, 0, false, 'zzload'
      from zzl_inv;
    insert into public.referral_invites (id, referrer_id, friend_name, friend_phone, friend_email, token, coupon_id, coupon_code, discount_amount,
                                         expires_at, status, send_status, created_at, paid_at, reward_counted)
    select id, referrer_id, 'Load Friend', '91' || (6010000000 + n)::text, case when n % 3 = 0 then 'zzlf-' || n || '@example.invalid' end,
           md5('zzload-token-' || n), coupon_id, 'REFZZ' || pg_temp.codepart(n, 5), 800,
           case when k <= 10 then now() + interval '18 hours' else now() - interval '5 days' end,
           case when k <= 4 then 'created' when k <= 8 then 'sent' when k <= 10 then 'opened' when k <= 14 then 'sent'
                when k <= 16 then 'signed_up' when k <= 18 then 'paid' else 'cancelled' end,
           case when k <= 4 then 'pending' else 'sent' end,
           case when k <= 10 then now() - interval '30 hours' else now() - interval '7 days' end,
           case when k in (17, 18) then now() - interval '6 days' end, k in (17, 18)
      from zzl_inv;

    select s.id into slab from public.referral_slabs s where s.kind = 'each_paid' and s.active limit 1;
    insert into public.referral_rewards (referrer_id, slab_id, invite_id, reward_label, reward_value, status)
    select referrer_id, slab, id, 'Load reward', 500, 'earned' from zzl_inv where k in (17, 18);
    insert into public.referral_notifications (invite_id, referrer_id, kind, paid_count)
    select id, referrer_id, 'friend_paid', 1 from zzl_inv where k = 17;
    insert into public.referral_invite_attempts (user_id, code, source, created_at)
    select r.id, case when s % 4 = 0 then 'FRIEND_NOT_NEW' else 'OK' end, 'db', now() - (s % 43200) * interval '1 minute'
      from generate_series(1, 50000) s join zzl_ref r on r.g = 1 + (s % n_ref);

    analyze public.referral_invites; analyze public.referral_referrers; analyze public.referral_rewards;
    analyze public.referral_invite_attempts; analyze public.referral_campus_students; analyze public.referral_notifications;
    analyze public.vsat_coupons;

    t_name := t_name || text 'L1 synthetic volume built and statistics refreshed';
    t_det := t_det || format('referrers=%s invites=%s coupons=%s rewards=%s attempts=%s notices=%s campus=%s · build %s s',
               (select count(*) from public.referral_referrers), (select count(*) from public.referral_invites),
               (select count(*) from public.vsat_coupons), (select count(*) from public.referral_rewards),
               (select count(*) from public.referral_invite_attempts), (select count(*) from public.referral_notifications),
               (select count(*) from public.referral_campus_students), round(extract(epoch from clock_timestamp() - t0)::numeric, 1));
    t_pass := t_pass || ((select count(*) from public.referral_invites) >= n_ref * per + n_heavy);

    -- ── L2 · the student's page (the heavy referrer: 500 invites) — budget 150 ms a call ───────────────────────────
    select * into z  from pg_temp.tm('user', u_h, 'select public.referral_my_status()');
    select * into z2 from pg_temp.tm('user', u_h, 'select public.referral_my_invites()');
    select * into z3 from pg_temp.tm('user', u_h, 'select public.referral_my_reward_menu()');
    select * into z4 from pg_temp.tm('user', u_h, 'select public.referral_campus_claim()');
    worst := greatest(z.worst, z2.worst, z3.worst, z4.worst);
    t_name := t_name || text 'L2 the referral page for a referrer with 500 invites: status, my invites, reward menu, claim — each under 150 ms';
    t_det := t_det || format('fastest/slowest ms · status %s/%s · my invites %s/%s (%s rows) · menu %s/%s · claim %s/%s',
               z.best, z.worst, z2.best, z2.worst, jsonb_array_length(coalesce(z2.last->'invites', '[]'::jsonb)), z3.best, z3.worst, z4.best, z4.worst);
    t_pass := t_pass || (worst < 150 and z.st = '00000' and z2.st = '00000' and z3.st = '00000' and z4.st = '00000' and (z.last->>'eligible')::boolean);

    -- ── L3 · making an invite — budget 200 ms ─────────────────────────────────────────────────────────────────────
    select * into z from pg_temp.tm('user', u_l,
      $q$select public.referral_create_invite(jsonb_build_object('friend_name', 'Load New', 'friend_phone', '6005' || lpad(floor(random() * 1000000)::int::text, 6, '0')))$q$);
    t_name := t_name || text 'L3 creating an invite (all checks, coupon, attempt log) with 20,500 invites in the table: under 200 ms';
    t_det := t_det || format('fastest/slowest ms %s/%s · last answer %s', z.best, z.worst, z.last->>'code');
    t_pass := t_pass || (z.worst < 200 and z.last->>'code' = 'OK');

    -- ── L4 · admin lists — budget 800 ms ──────────────────────────────────────────────────────────────────────────
    select * into z  from pg_temp.tm('user', adm, $q$select public.referral_admin_referrers('{}'::jsonb)$q$);
    select * into z2 from pg_temp.tm('user', adm, $q$select public.referral_admin_referrers('{"search":"referrer 77"}'::jsonb)$q$);
    select * into z3 from pg_temp.tm('user', adm, format('select public.referral_admin_invites(%L::jsonb)', jsonb_build_object('referrer_id', u_h)::text));
    select * into z4 from pg_temp.tm('user', adm, $q$select public.referral_admin_rewards('{}'::jsonb)$q$);
    worst := greatest(z.worst, z2.worst, z3.worst, z4.worst);
    d := format('fastest/slowest ms · referrers page %s/%s · referrers search %s/%s · invites of one referrer %s/%s · rewards queue %s/%s',
                z.best, z.worst, z2.best, z2.worst, z3.best, z3.worst, z4.best, z4.worst);
    select * into z  from pg_temp.tm('user', adm, $q$select public.referral_admin_invites('{"search":"6010012345"}'::jsonb)$q$);
    select * into z2 from pg_temp.tm('user', adm, $q$select public.referral_admin_campus_list('{"search":"6002004"}'::jsonb)$q$);
    worst := greatest(worst, z.worst, z2.worst);
    t_name := t_name || text 'L4 admin lists with 1,000 referrers / 20,500 invites / 5,000 students: each under 800 ms';
    t_det := t_det || (d || format(' · all-invites search %s/%s · campus search %s/%s', z.best, z.worst, z2.best, z2.worst));
    t_pass := t_pass || (worst < 800 and z.st = '00000' and z2.st = '00000');

    -- ── L5 · the performance page (all time) — budget 3,000 ms ────────────────────────────────────────────────────
    select * into z from pg_temp.tm('user', adm, $q$select public.referral_admin_performance('{}'::jsonb)$q$, 3);
    t_name := t_name || text 'L5 Referral Performance, all time, at this volume: under 3,000 ms';
    t_det := t_det || format('fastest/slowest ms %s/%s · state %s', z.best, z.worst, z.st);
    t_pass := t_pass || (z.worst < 3000 and z.st = '00000');

    -- ── L6 · importing 1,000 new campus students in one paste — budget 5,000 ms ───────────────────────────────────
    select jsonb_build_object('rows', jsonb_agg(jsonb_build_object('email', 'zzli-' || g || '@example.invalid', 'mobile', '6004' || lpad(g::text, 6, '0'),
                                                                 'full_name', 'Import ' || g, 'campus', 'Pune'))) into imp
      from generate_series(1, 1000) g;
    select * into z from pg_temp.tm('user', adm, format('select public.referral_admin_campus_import(%L::jsonb)', imp::text), 2);
    t_name := t_name || text 'L6 campus import of 1,000 students into a list of 5,000 (first run adds, second run changes nothing): under 5,000 ms';
    t_det := t_det || format('first/second run ms %s (slowest) / %s (fastest) · second answer inserted=%s updated=%s invalid=%s',
               z.worst, z.best, z.last->>'inserted', z.last->>'updated', jsonb_array_length(coalesce(z.last->'invalid', '[]'::jsonb)));
    t_pass := t_pass || (z.worst < 5000 and z.st = '00000' and (z.last->>'inserted')::int = 0
                         and (select count(*) from public.referral_campus_students where email like 'zzli-%') = 1000);

    -- ── L7 · server calls: the friend's link, the code at checkout, the two queues (invite 1226 is live and 'sent') ─
    select * into z  from pg_temp.tm('service', null, format('select public.referral_link_open(%L::jsonb)', jsonb_build_object('token', md5('zzload-token-1226'))::text));
    select * into z2 from pg_temp.tm('service', null, format('select public.referral_coupon_for(%L::jsonb)',
                                      jsonb_build_object('code', 'REFZZ' || pg_temp.codepart(1226, 5), 'user_id', u_l)::text));
    select * into z3 from pg_temp.tm('service', null, $q$select public.referral_send_claim('{"limit":50}'::jsonb)$q$, 3);
    select * into z4 from pg_temp.tm('service', null, $q$select public.referral_notify_claim('{"limit":50}'::jsonb)$q$, 3);
    t_name := t_name || text 'L7 server calls: link open and code check under 50 ms; a send-queue run and a notice-queue run of 50 under 800 ms';
    t_det := t_det || format('fastest/slowest ms · link %s/%s · code %s/%s (%s) · send claim %s/%s (%s jobs last run, queue of 4,000) · notify claim %s/%s',
               z.best, z.worst, z2.best, z2.worst, coalesce(z2.last->>'code', z2.last->>'error', 'ok'), z3.best, z3.worst,
               jsonb_array_length(coalesce(z3.last->'jobs', '[]'::jsonb)), z4.best, z4.worst);
    t_pass := t_pass || (z.worst < 50 and z2.worst < 50 and z3.worst < 800 and z4.worst < 800
                         and z.st = '00000' and z2.st = '00000' and z3.st = '00000' and z4.st = '00000');

    -- ── L8 · the payment step: 5 friends pay (the trigger credits the referrer) — budget 200 ms a payment ─────────
    worst := 0; i := 0;
    for f in select v.id as inv, v.referrer_id from zzl_inv v where v.k = 15 and v.g between 10 and 14 order by v.g loop
      declare fr uuid := gen_random_uuid();
      begin
        insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
        values (fr, 'zzload-fr-' || i || '@example.invalid', 'authenticated', 'authenticated', now(), '{}'::jsonb);
        update public.referral_invites set friend_user_id = fr, expires_at = now() + interval '10 hours' where id = f.inv;
        insert into public.lead_manager (lead_id) values (fr) on conflict (lead_id) do nothing;
        t0 := clock_timestamp();
        insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount) values (fr, now(), 'ZZLOAD-' || fr::text, 'cashfree', 1000);
        ms := extract(epoch from clock_timestamp() - t0) * 1000;
        worst := greatest(worst, ms); i := i + 1;
      end;
    end loop;
    t_name := t_name || text 'L8 a friend pays (payment row + referral credit + reward + notice in one step): under 200 ms; all 5 credited';
    t_det := t_det || format('payments=%s slowest %s ms · invites now paid=%s · rewards for them=%s', i, round(worst, 1),
               (select count(*) from public.referral_invites ri join zzl_inv v on v.id = ri.id where v.k = 15 and v.g between 10 and 14 and ri.status = 'paid'),
               (select count(*) from public.referral_rewards rw join zzl_inv v on v.id = rw.invite_id where v.k = 15 and v.g between 10 and 14));
    t_pass := t_pass || (i = 5 and worst < 200
                         and (select count(*) from public.referral_invites ri join zzl_inv v on v.id = ri.id where v.k = 15 and v.g between 10 and 14 and ri.status = 'paid') = 5);

    -- ── L9 · the hot lookups use an index (no full scan of a big table) ───────────────────────────────────────────
    for f in select * from (values
        ('invites by referrer',   format('select * from public.referral_invites where referrer_id = %L order by created_at desc limit 100', u_h)),
        ('invite by friend phone', $q$select 1 from public.referral_invites where friend_phone = '916010012345'$q$),
        ('invite by friend e-mail', $q$select 1 from public.referral_invites where friend_email = 'zzlf-12345@example.invalid'$q$),
        ('invite by link token',   format('select 1 from public.referral_invites where token = %L', md5('zzload-token-1226'))),
        ('invite by coupon code',  format('select 1 from public.referral_invites where coupon_code = %L', 'REFZZ' || pg_temp.codepart(1226, 5))),
        ('invite by friend account', format('select 1 from public.referral_invites where friend_user_id = %L', adm)),
        ('attempts of one user, last hour', format('select count(*) from public.referral_invite_attempts where user_id = %L and created_at > now() - interval ''1 hour''', u_h)),
        ('rewards of one referrer', format('select * from public.referral_rewards where referrer_id = %L', u_h)),
        ('campus student by mobile', $q$select 1 from public.referral_campus_students where mobile = '6002001234'$q$),
        ('campus student by e-mail', $q$select 1 from public.referral_campus_students where email = 'zzlc-1234@example.invalid'$q$),
        ('campus student by account', format('select 1 from public.referral_campus_students where user_id = %L', u_h))) as qs(label, q)
    loop
      q := pg_temp.plan_of(f.q);
      if q ~* 'Seq Scan' then bad_plans := bad_plans || f.label || '; '; end if;
      plans := plans || f.label || '=' || case when q ~* 'Seq Scan' then 'SEQ SCAN' else 'index' end || ' · ';
    end loop;
    t_name := t_name || text 'L9 the 11 hot lookups (by referrer, friend phone / e-mail, token, code, account, attempts, rewards, campus) all use an index';
    t_det := t_det || plans;
    t_pass := t_pass || (bad_plans = '');

    -- ── L10 · a burst: one referrer fires 30 invite attempts in a row ─────────────────────────────────────────────
    for i in 1 .. 30 loop
      perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
      set local role authenticated;
      r := public.referral_create_invite(jsonb_build_object('friend_name', 'Burst Friend', 'friend_phone', '60039' || lpad(i::text, 5, '0')));
      reset role;
      perform set_config('request.jwt.claims', '', true);
      if r->>'code' = 'OK' then n_ok := n_ok + 1;
      elsif r->>'code' in ('DAILY_LIMIT', 'LIVE_LIMIT') then n_cap := n_cap + 1;
      elsif r->>'code' = 'RATE_LIMITED' then n_rl := n_rl + 1;
      else codes := codes || coalesce(r->>'code', '?') || ' ';
      end if;
    end loop;
    t_name := t_name || text 'L10 burst of 30 invite attempts from one referrer: 10 made (daily cap), 10 refused by the cap, the last 10 stopped by the attempt limit';
    t_det := t_det || format('made=%s cap_refused=%s rate_limited=%s other=%s · invites created for the burst friends=%s', n_ok, n_cap, n_rl, coalesce(nullif(codes, ''), 'none'),
               (select count(*) from public.referral_invites where friend_phone like '9160039%'));
    t_pass := t_pass || (n_ok = 10 and n_cap = 10 and n_rl = 10 and codes = ''
                         and (select count(*) from public.referral_invites where friend_phone like '9160039%') = 10);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_load_tests();
