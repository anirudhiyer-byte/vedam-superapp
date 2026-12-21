-- Referral Program · "celebrate a new reward once per account" · database tests for migration 0253 — STAGING ONLY
--
-- How to run: apply 0231 … 0252 and 0253 on staging, then paste this whole file into the staging SQL editor or run it
-- through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only: @example.invalid e-mails, phones 60000009xx. Refuses to run unless app_flags.environment = 'staging'.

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
  values (p_uid, now(), 'ZZSEEN-' || p_uid::text, 'cashfree', 1000);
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

create or replace function pg_temp.menu(p_uid uuid) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, 'select public.referral_my_reward_menu()');
$$;

create or replace function pg_temp.mark(p_uid uuid, p_body jsonb) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.referral_mark_rewards_seen(%L::jsonb)', p_body::text));
$$;

create or replace function pg_temp.slab(p jsonb, p_label text) returns jsonb language sql as $$
  select x from jsonb_array_elements(coalesce(p->'slabs', '[]'::jsonb)) x where x->>'label' = p_label limit 1;
$$;

create or replace function pg_temp.keys(p jsonb) returns text language sql as $$
  select string_agg(k, ',' order by k) from jsonb_object_keys(p) k;
$$;

create or replace function pg_temp.inv(p_uid uuid, p_body jsonb)
returns uuid language plpgsql as $$
declare r jsonb;
begin
  r := pg_temp.call_as(p_uid, format('select public.referral_create_invite(%L::jsonb)', p_body::text));
  if r->>'code' is distinct from 'OK' then raise exception 'invite setup failed: %', r; end if;
  return (r->>'invite_id')::uuid;
end $$;

create or replace function pg_temp.run_referral_reward_seen_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  r1 uuid; r2 uuid; i1 uuid; i2 uuid; i3 uuid; j1 uuid;
  s_each uuid; s_one uuid; s_three uuid; s_one_new uuid;
  w_each1 uuid; w_each2 uuid; w_one uuid; w_cancel uuid; w_r2 uuid; w_old uuid;
  m jsonb; r jsonb; d text; t0 timestamptz; ok boolean; bodies jsonb; b jsonb; n_before int;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    r1 := pg_temp.mk_user('zzseen-r1@example.invalid', '+916000000901', 'Seen One');  perform pg_temp.mk_paid(r1);
    r2 := pg_temp.mk_user('zzseen-r2@example.invalid', '+916000000902', 'Seen Two');  perform pg_temp.mk_paid(r2);
    perform pg_temp.flag('referral_live', 'on');
    perform pg_temp.flag('referral_applicant_rule', 'paid');
    perform pg_temp.flag('referral_new_lead_only', 'off');
    perform pg_temp.flag('referral_daily_invite_cap', '20');
    perform pg_temp.flag('referral_live_invite_cap', '20');
    perform pg_temp.flag('referral_friend_discount', '800');
    perform pg_temp.flag('referral_valid_hours', '48');
    perform pg_temp.flag('referral_send', 'off');
    update public.referral_slabs set active = false where active;
    insert into public.referral_slabs (kind, threshold, reward_label, reward_value, active) values ('each_paid', null, 'S each', 500, true) returning id into s_each;
    insert into public.referral_slabs (kind, threshold, reward_label, reward_value, active) values ('paid_milestone', 1, 'S one', 1000, true) returning id into s_one;
    insert into public.referral_slabs (kind, threshold, reward_label, reward_value, active) values ('paid_milestone', 3, 'S three', 3000, true) returning id into s_three;
    insert into public.referral_slabs (kind, threshold, reward_label, reward_value, active) values ('each_enrolled', null, 'S enrolled', 9000, true);

    -- invites make the referrer rows (referral_create_invite); rewards are written directly, as the payment hook would
    i1 := pg_temp.inv(r1, jsonb_build_object('friend_name', 'Friend One',   'friend_phone', '+916000000911'));
    i2 := pg_temp.inv(r1, jsonb_build_object('friend_name', 'Friend Two',   'friend_phone', '+916000000912'));
    i3 := pg_temp.inv(r1, jsonb_build_object('friend_name', 'Friend Three', 'friend_phone', '+916000000913'));
    j1 := pg_temp.inv(r2, jsonb_build_object('friend_name', 'Friend Four',  'friend_phone', '+916000000914'));
    insert into public.referral_rewards (referrer_id, slab_id, invite_id, reward_label, reward_value) values (r1, s_each, i1, 'S each', 500) returning id into w_each1;
    insert into public.referral_rewards (referrer_id, slab_id, invite_id, reward_label, reward_value) values (r1, s_one, null, 'S one', 1000) returning id into w_one;
    insert into public.referral_rewards (referrer_id, slab_id, invite_id, reward_label, reward_value, status, cancelled_at)
      values (r1, s_three, null, 'S three', 3000, 'cancelled', now()) returning id into w_cancel;
    insert into public.referral_rewards (referrer_id, slab_id, invite_id, reward_label, reward_value) values (r2, s_each, j1, 'S each', 500) returning id into w_r2;

    -- S1 / S2 · who may call
    r := pg_temp.call_as(null, 'select public.referral_mark_rewards_seen(''{"kind":"each_paid"}''::jsonb)', true);
    t_name := t_name || text 'S1 anon cannot call referral_mark_rewards_seen (42501)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.mark(null, '{"kind":"each_paid"}');
    t_name := t_name || text 'S2 a token without a user id gets NOT_LOGGED_IN'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'code' = 'NOT_LOGGED_IN' and r->>'ok' = 'false');

    -- S3 · the menu shows `unseen` only where it is above 0
    m := pg_temp.menu(r1);
    d := format('each %s | one %s | three %s | enrolled %s', pg_temp.slab(m, 'S each'), pg_temp.slab(m, 'S one'), pg_temp.slab(m, 'S three'), pg_temp.slab(m, 'S enrolled'));
    t_name := t_name || text 'S3 new rewards read unseen 1; a cancelled reward and an empty slab carry no unseen key (0248 keys)'; t_det := t_det || d;
    t_pass := t_pass || ((pg_temp.slab(m, 'S each')->>'unseen')::int = 1 and (pg_temp.slab(m, 'S one')->>'unseen')::int = 1
                     and pg_temp.keys(pg_temp.slab(m, 'S three')) = 'earned,kind,label,threshold,value'
                     and (pg_temp.slab(m, 'S three')->>'earned')::int = 0
                     and pg_temp.keys(pg_temp.slab(m, 'S enrolled')) = 'earned,kind,label,threshold,value'
                     and pg_temp.keys(m) = 'counted_paid,ok,slabs');

    -- S4 · marking one slab
    t0 := now();
    r := pg_temp.mark(r1, '{"kind":"each_paid"}');
    m := pg_temp.menu(r1);
    t_name := t_name || text 'S4 marking each_paid marks 1; that slab drops unseen, the milestone keeps unseen 1';
    t_det := t_det || format('%s | each %s | one %s', r, pg_temp.slab(m, 'S each'), pg_temp.slab(m, 'S one'));
    t_pass := t_pass || (r->>'ok' = 'true' and r->>'code' = 'OK' and (r->>'marked')::int = 1
                     and pg_temp.keys(pg_temp.slab(m, 'S each')) = 'earned,kind,label,threshold,value'
                     and (pg_temp.slab(m, 'S one')->>'unseen')::int = 1);
    t_name := t_name || text 'S5 seen_at is the server time of the call';
    select format('seen_at %s t0 %s', seen_at, t0) into d from public.referral_rewards where id = w_each1;
    t_det := t_det || d;
    t_pass := t_pass || ((select seen_at = now() from public.referral_rewards where id = w_each1));

    -- S6 · idempotent
    r := pg_temp.mark(r1, '{"kind":"each_paid"}');
    t_name := t_name || text 'S6 a second call marks 0 rows'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'code' = 'OK' and (r->>'marked')::int = 0);

    -- S7 · the bug this fixes: a second reward on the same "each paid friend" slab is new again
    insert into public.referral_rewards (referrer_id, slab_id, invite_id, reward_label, reward_value) values (r1, s_each, i2, 'S each', 500) returning id into w_each2;
    m := pg_temp.menu(r1);
    t_name := t_name || text 'S7 a second reward on the same each_paid slab reads earned 2, unseen 1'; t_det := t_det || coalesce(pg_temp.slab(m, 'S each')::text, m::text);
    t_pass := t_pass || ((pg_temp.slab(m, 'S each')->>'earned')::int = 2 and (pg_temp.slab(m, 'S each')->>'unseen')::int = 1);

    -- S8 · another user's rows are never touched
    r := pg_temp.mark(r2, '{"kind":"each_paid"}');
    t_name := t_name || text 'S8 r2 marking each_paid marks only r2''s reward; r1''s new reward stays unseen';
    t_det := t_det || format('%s | r1 each2 seen_at %s | r2 seen_at %s', r,
                             (select seen_at from public.referral_rewards where id = w_each2), (select seen_at from public.referral_rewards where id = w_r2));
    t_pass := t_pass || ((r->>'marked')::int = 1 and (select seen_at is null from public.referral_rewards where id = w_each2)
                     and (select seen_at is not null from public.referral_rewards where id = w_r2));

    -- S9 · cancelled rewards are never marked
    r := pg_temp.mark(r1, '{"kind":"paid_milestone","threshold":3}');
    t_name := t_name || text 'S9 marking the slab of a cancelled reward marks 0; its seen_at stays null'; t_det := t_det || r::text;
    t_pass := t_pass || ((r->>'marked')::int = 0 and (select seen_at is null from public.referral_rewards where id = w_cancel));

    -- S10 · malformed and hostile bodies
    select count(*) into n_before from public.referral_rewards where seen_at is not null and referrer_id in (r1, r2);
    bodies := jsonb_build_array(
      'null'::jsonb, '[]'::jsonb, '"each_paid"'::jsonb, '{}'::jsonb,
      '{"kind":"each_paid","extra":1}'::jsonb, '{"kind":"each_paid","referrer_id":"00000000-0000-0000-0000-000000000000"}'::jsonb,
      '{"kind":"each_paid","seen_at":"2020-01-01"}'::jsonb, '{"kind":"each_paid","status":"sent"}'::jsonb,
      '{"kind":5}'::jsonb, '{"kind":"EACH_PAID"}'::jsonb, '{"kind":"each_paid "}'::jsonb, '{"kind":"other"}'::jsonb,
      '{"kind":"paid_milestone"}'::jsonb, '{"kind":"paid_milestone","threshold":null}'::jsonb,
      '{"kind":"paid_milestone","threshold":"1"}'::jsonb, '{"kind":"paid_milestone","threshold":0}'::jsonb,
      '{"kind":"paid_milestone","threshold":1001}'::jsonb, '{"kind":"paid_milestone","threshold":1.5}'::jsonb,
      '{"kind":"paid_milestone","threshold":-1}'::jsonb, '{"kind":"paid_milestone","threshold":99999}'::jsonb,
      '{"kind":"each_paid","threshold":3}'::jsonb, '{"kind":"each_paid","threshold":"x"}'::jsonb,
      jsonb_build_object('kind', repeat('a', 100000)));
    ok := true; d := '';
    for b in select x from jsonb_array_elements(bodies) x loop
      r := pg_temp.mark(r1, b);
      if r->>'code' is distinct from 'BAD_REQUEST' then ok := false; d := d || format('[%s → %s] ', left(b::text, 60), r); end if;
    end loop;
    r := pg_temp.call_as(r1, 'select public.referral_mark_rewards_seen(null)');
    if r->>'code' is distinct from 'BAD_REQUEST' then ok := false; d := d || format('[sql null → %s] ', r); end if;
    t_name := t_name || text 'S10 24 malformed / protected-field bodies all get BAD_REQUEST and change nothing';
    t_det := t_det || coalesce(nullif(d, ''), format('all %s refused', jsonb_array_length(bodies) + 1));
    t_pass := t_pass || (ok and (select count(*) from public.referral_rewards where seen_at is not null and referrer_id in (r1, r2)) = n_before);

    -- S11 · an "each" slab with explicit null threshold is fine
    r := pg_temp.mark(r1, '{"kind":"each_paid","threshold":null}');
    t_name := t_name || text 'S11 {kind each_paid, threshold null} is accepted and marks the new reward'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'code' = 'OK' and (r->>'marked')::int = 1);

    -- S12 · only ACTIVE slabs: a reward on a switched-off slab is not marked by the new slab with the same count
    update public.referral_slabs set active = false where id = s_one;
    insert into public.referral_slabs (kind, threshold, reward_label, reward_value, active) values ('paid_milestone', 1, 'S one new', 1500, true) returning id into s_one_new;
    r := pg_temp.mark(r1, '{"kind":"paid_milestone","threshold":1}');
    t_name := t_name || text 'S12 a reward on a switched-off slab is not marked through the new active slab with the same count';
    t_det := t_det || format('%s | old reward seen_at %s', r, (select seen_at from public.referral_rewards where id = w_one));
    t_pass := t_pass || ((r->>'marked')::int = 0 and (select seen_at is null from public.referral_rewards where id = w_one));
    update public.referral_slabs set active = false where id = s_one_new;
    update public.referral_slabs set active = true where id = s_one;
    r := pg_temp.mark(r1, '{"kind":"paid_milestone","threshold":1}');
    t_name := t_name || text 'S13 with the original milestone active again, marking it marks its 1 reward'; t_det := t_det || r::text;
    t_pass := t_pass || ((r->>'marked')::int = 1 and (select seen_at is not null from public.referral_rewards where id = w_one));

    -- S14 · browsers still have no table access
    r := pg_temp.call_as(r1, 'select to_jsonb(count(*)) from public.referral_rewards');
    t_name := t_name || text 'S14 a logged-in user cannot read referral_rewards directly (42501)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(r1, format('with u as (update public.referral_rewards set seen_at = null where id = %L returning 1) select to_jsonb(count(*)) from u', w_each1));
    t_name := t_name || text 'S15 a logged-in user cannot update seen_at directly (42501)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');

    -- S16 · how the functions are built and who may run them
    select string_agg(format('%s secdef=%s vol=%s path=%s anon=%s auth=%s public=%s', p.proname, p.prosecdef, p.provolatile, p.proconfig,
                             has_function_privilege('anon', p.oid, 'execute'), has_function_privilege('authenticated', p.oid, 'execute'),
                             exists (select 1 from aclexplode(p.proacl) x where x.grantee = 0 and x.privilege_type = 'EXECUTE')), ' | ' order by p.proname)
      into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('referral_mark_rewards_seen', 'referral_my_reward_menu');
    t_name := t_name || text 'S16 both functions: security definer, empty search_path, mark volatile / menu stable; anon and public cannot run them, authenticated can';
    t_det := t_det || coalesce(d, 'functions missing');
    t_pass := t_pass || coalesce((select count(*) = 2 and bool_and(p.prosecdef and p.proconfig = array['search_path=""']
                                    and p.provolatile = case p.proname when 'referral_mark_rewards_seen' then 'v' else 's' end
                                    and not has_function_privilege('anon', p.oid, 'execute') and has_function_privilege('authenticated', p.oid, 'execute')
                                    and not exists (select 1 from aclexplode(p.proacl) x where x.grantee = 0 and x.privilege_type = 'EXECUTE'))
                                  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                                 where n.nspname = 'public' and p.proname in ('referral_mark_rewards_seen', 'referral_my_reward_menu')), false);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select u.t, u.p, u.d from unnest(t_name, t_pass, t_det) as u(t, p, d);
end $$;

select * from pg_temp.run_referral_reward_seen_tests();
