-- Referral Program · hardening · database tests for migration 0232 — STAGING ONLY
--
-- How to run: apply 0231 + 0232 on staging, then paste this whole file into the staging SQL editor or run it through
-- the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays (limiter rows included).
-- Fake data only: @example.invalid e-mails, phones 60000002xx. Refuses to run unless app_flags.environment = 'staging'.
-- Also run supabase/tests/referral_phase1.test.sql again after 0232: all of it must still pass.

create or replace function pg_temp.mk_user(p_email text, p_phone text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, phone, aud, role, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
  values (v, p_email, p_phone, 'authenticated', 'authenticated', now(), now(), '{}'::jsonb);
  insert into public.profiles (id, email, phone) values (v, p_email, p_phone)
  on conflict (id) do update set email = excluded.email, phone = excluded.phone;
  return v;
end $$;

create or replace function pg_temp.mk_paid(p_uid uuid)
returns void language sql as $$
  insert into public.lead_manager (lead_id) values (p_uid) on conflict (lead_id) do nothing;
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount)
  values (p_uid, now(), 'ZZREFH-' || p_uid::text, 'cashfree', 1000);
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

create or replace function pg_temp.inv(p_uid uuid, p_name text, p_phone text)
returns text language sql as $$
  select coalesce(r->>'code', r->>'sqlstate')
    from pg_temp.call_as(p_uid, format('select public.referral_create_invite(%L::jsonb)',
                                       jsonb_build_object('friend_name', p_name, 'friend_phone', p_phone)::text)) r;
$$;

create or replace function pg_temp.run_referral_hardening_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; u1 uuid; u2 uuid; u3 uuid; r jsonb; s text; s2 text; n int; n2 int; i int; ok boolean;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zzrefh-adm@example.invalid', '+916000000201');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    u1 := pg_temp.mk_user('zzrefh-u1@example.invalid', '+916000000202'); perform pg_temp.mk_paid(u1);
    u2 := pg_temp.mk_user('zzrefh-u2@example.invalid', '+916000000203'); perform pg_temp.mk_paid(u2);
    u3 := pg_temp.mk_user('zzrefh-u3@example.invalid', '+916000000204'); perform pg_temp.mk_paid(u3);
    perform pg_temp.flag('referral_live', 'on');
    perform pg_temp.flag('referral_new_lead_only', 'on');
    perform pg_temp.flag('referral_applicant_rule', 'paid');
    perform pg_temp.flag('referral_daily_invite_cap', '10');
    perform pg_temp.flag('referral_live_invite_cap', '20');
    perform pg_temp.flag('referral_resend_limit', '1');

    -- H1 · access
    r := pg_temp.call_as(u1, 'select public.referral__invite_core(''{}''::jsonb)');
    t_name := t_name || text 'H1a a logged-in user cannot call the invite core directly'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(null, 'select public.referral__invite_core(''{}''::jsonb)', true);
    t_name := t_name || text 'H1b anon cannot call the invite core'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(u1, 'select public.referral__set_referrer_core(''{}''::jsonb)');
    t_name := t_name || text 'H1c a logged-in user cannot call the block core'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(u1, 'select to_jsonb(public.referral__cleanup_logs())');
    t_name := t_name || text 'H1d a logged-in user cannot run the cleanup'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(u1, 'select to_jsonb(count(*)) from public.referral_invite_attempts');
    t_name := t_name || text 'H1e a logged-in user cannot read the attempt log'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');

    -- H2 · friend name (G3)
    s := pg_temp.inv(u1, 'Claim prize at evil.com', '6000000210');
    s2 := pg_temp.inv(u1, 'Dr.Rahul', '6000000210');
    t_name := t_name || text 'H2a a dot glued to the next word (a link) is refused'; t_det := t_det || (s || ' ' || s2); t_pass := t_pass || (s = 'BAD_NAME' and s2 = 'BAD_NAME');
    s := pg_temp.inv(u1, 'Ra' || chr(8203) || 'hul', '6000000210');
    s2 := pg_temp.inv(u1, 'Ra' || chr(8238) || 'hul', '6000000210');
    t_name := t_name || text 'H2b hidden / direction-changing characters are refused'; t_det := t_det || (s || ' ' || s2); t_pass := t_pass || (s = 'BAD_NAME' and s2 = 'BAD_NAME');
    s := pg_temp.inv(u1, 'Rahul_S', '6000000210');
    s2 := pg_temp.inv(u1, repeat('a', 61), '6000000210');
    t_name := t_name || text 'H2c underscore and 61 characters are refused'; t_det := t_det || (s || ' ' || s2); t_pass := t_pass || (s = 'BAD_NAME' and s2 = 'BAD_NAME');
    s := pg_temp.inv(u1, 'A. Kumar', '6000000210');
    s2 := pg_temp.inv(u1, repeat('a', 60), '6000000211');
    t_name := t_name || text 'H2d "A. Kumar" and a 60-character name are accepted'; t_det := t_det || (s || ' ' || s2); t_pass := t_pass || (s = 'OK' and s2 = 'OK');
    s := pg_temp.inv(u1, 'राहुल शर्मा', '6000000212');
    s2 := pg_temp.inv(u1, 'Mary-Ann O''Brien', '6000000213');
    t_name := t_name || text 'H2e Hindi names, hyphen and apostrophe are accepted'; t_det := t_det || (s || ' ' || s2); t_pass := t_pass || (s = 'OK' and s2 = 'OK');

    -- H3 · every attempt is logged (G2): u1 made 10 calls above (6 refused, 4 OK)
    select count(*), count(*) filter (where code = 'OK' and invite_id is not null), count(*) filter (where code = 'BAD_NAME' and invite_id is null)
      into n, n2, i from public.referral_invite_attempts where user_id = u1;
    t_name := t_name || text 'H3a one log row per attempt, with the answer code'; t_det := t_det || ('rows=' || n || ' ok=' || n2 || ' bad_name=' || i);
    t_pass := t_pass || (n = 10 and n2 = 4 and i = 6);
    select count(*) into n from public.referral_invite_attempts a join public.referral_invites ri on ri.id = a.invite_id
     where a.user_id = u1 and ri.referrer_id = u1;
    t_name := t_name || text 'H3b OK rows point at the invite that was made'; t_det := t_det || ('linked=' || n); t_pass := t_pass || (n = 4);

    -- H4 · hourly limit (G1): 20 attempts, the 21st is refused before any check runs
    for i in 1 .. 20 loop s := pg_temp.inv(u2, '<x>', '6000000220'); end loop;
    s2 := pg_temp.inv(u2, 'Good Friend', '6000000220');
    select count(*) into n from public.referral_invites where referrer_id = u2;
    select count(*) into n2 from public.referral_invite_attempts where user_id = u2 and code = 'RATE_LIMITED';
    t_name := t_name || text 'H4a 21st attempt in an hour: RATE_LIMITED, nothing created, logged'; t_det := t_det || (s || ' then ' || s2 || ' invites=' || n || ' logged=' || n2);
    t_pass := t_pass || (s = 'BAD_NAME' and s2 = 'RATE_LIMITED' and n = 0 and n2 = 1);
    s := pg_temp.inv(u3, 'Good Friend', '6000000220');
    t_name := t_name || text 'H4b the limit is per user: another referrer is not affected'; t_det := t_det || s; t_pass := t_pass || (s = 'OK');

    -- H5 · daily limit (G1): a new hour (hourly bucket cleared) allows 20 more; the 41st of the day is refused
    delete from public.pp_rate_limits where key = 'ref_invite:u:h:' || u2::text;
    for i in 1 .. 20 loop s := pg_temp.inv(u2, '<x>', '6000000221'); end loop;
    delete from public.pp_rate_limits where key = 'ref_invite:u:h:' || u2::text;
    s2 := pg_temp.inv(u2, 'Good Friend', '6000000221');
    select count into n from public.pp_rate_limits where key = 'ref_invite:u:d:' || u2::text;
    t_name := t_name || text 'H5 41st attempt in a day: RATE_LIMITED (the refused 21st did not use up the day)'; t_det := t_det || (s || ' then ' || s2 || ' day_count=' || n);
    t_pass := t_pass || (s = 'BAD_NAME' and s2 = 'RATE_LIMITED' and n = 41);

    -- H6 · feature off is still answered (and logged)
    perform pg_temp.flag('referral_live', 'off');
    s := pg_temp.inv(u3, 'Good Friend', '6000000222');
    perform pg_temp.flag('referral_live', 'on');
    select count(*) into n from public.referral_invite_attempts where user_id = u3 and code = 'REFERRAL_OFF';
    t_name := t_name || text 'H6 feature off: REFERRAL_OFF, logged'; t_det := t_det || (s || ' logged=' || n); t_pass := t_pass || (s = 'REFERRAL_OFF' and n = 1);

    -- H7 · block through the new wrapper (G4)
    r := pg_temp.call_as(u1, format('select public.referral_admin_set_referrer(%L::jsonb)', jsonb_build_object('user_id', u1, 'status', 'active')::text));
    t_name := t_name || text 'H7a a non-admin cannot block or unblock'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(adm, 'select public.referral_admin_set_referrer(''{"user_id":"nope","status":"blocked"}''::jsonb)');
    t_name := t_name || text 'H7b bad user id: bad_user_id'; t_det := t_det || r::text; t_pass := t_pass || (r->>'error' = 'bad_user_id');
    r := pg_temp.call_as(adm, format('select public.referral_admin_set_referrer(%L::jsonb)', jsonb_build_object('user_id', u1, 'status', 'blocked', 'reason', 'test')::text));
    s := pg_temp.inv(u1, 'Late Friend', '6000000214');
    select count(*) into n from public.referral_invites where referrer_id = u1 and status = 'cancelled';
    t_name := t_name || text 'H7c admin block: 4 open invites cancelled, next attempt BLOCKED'; t_det := t_det || (r::text || ' ' || s || ' cancelled=' || n);
    t_pass := t_pass || ((r->>'cancelled_invites')::int = 4 and s = 'BLOCKED' and n = 4);

    -- H8 · cleanup keeps 90 days
    insert into public.referral_invite_attempts (user_id, code, created_at) values (u3, 'ZZOLD', now() - interval '91 days'), (u3, 'ZZNEW', now() - interval '89 days');
    n := public.referral__cleanup_logs();
    select count(*) filter (where code = 'ZZOLD'), count(*) filter (where code = 'ZZNEW') into n, n2 from public.referral_invite_attempts where user_id = u3;
    t_name := t_name || text 'H8 cleanup removes rows older than 90 days only'; t_det := t_det || ('old=' || n || ' new=' || n2); t_pass := t_pass || (n = 0 and n2 = 1);

    -- H9 · the daily cleanup job is scheduled
    select count(*) into n from cron.job where jobname = 'referral-log-cleanup' and schedule = '29 3 * * *' and command = 'select public.referral__cleanup_logs()' and active;
    t_name := t_name || text 'H9 pg_cron job referral-log-cleanup is scheduled'; t_det := t_det || ('jobs=' || n); t_pass := t_pass || (n = 1);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_hardening_tests();
