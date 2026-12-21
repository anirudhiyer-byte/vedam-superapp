-- Referral Program · review flag for a second-number self-referral · database tests for migration 0251 — STAGING ONLY
--
-- How to run: apply 0231 … 0250 and 0251 on staging, then paste this whole file into the staging SQL editor or run it
-- through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only: @example.invalid e-mails, phones 60000008xx, documentation IP ranges (203.0.113.x, 198.51.100.x,
-- 2001:db8::). Refuses to run unless app_flags.environment = 'staging'.

create or replace function pg_temp.mk_acct(p_email text, p_phone text, p_name text default null)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, phone, aud, role, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
  values (v, p_email, p_phone, 'authenticated', 'authenticated', now(), case when p_phone is not null then now() end, '{}'::jsonb);
  insert into public.profiles (id, email, phone, full_name) values (v, p_email, p_phone, p_name)
  on conflict (id) do update set email = excluded.email, phone = excluded.phone, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.flag(p_key text, p_val text)
returns void language sql as $$
  insert into public.app_flags (key, value, updated_by) values (p_key, p_val, 'db-test')
  on conflict (key) do update set value = excluded.value, updated_at = now(), updated_by = 'db-test';
$$;

-- A call as a logged-in user / anon; a raised error comes back as {"sqlstate": …}.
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

-- The signal writer as the server calls it (service role).
create or replace function pg_temp.note(p jsonb)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  set local role service_role;
  r := public.referral_note_signal(p);
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate);
end $$;

create or replace function pg_temp.inv(p_uid uuid, p_phone text)
returns uuid language plpgsql as $$
declare r jsonb;
begin
  r := pg_temp.call_as(p_uid, format('select public.referral_create_invite(%L::jsonb)',
         jsonb_build_object('friend_name', 'Flag Friend', 'friend_phone', p_phone)::text));
  if r->>'code' is distinct from 'OK' then raise exception 'invite setup failed: %', r; end if;
  return (r->>'invite_id')::uuid;
end $$;

create or replace function pg_temp.sig(p_id uuid) returns public.referral_invite_signals language sql as $$
  select * from public.referral_invite_signals where invite_id = p_id;
$$;

create or replace function pg_temp.run_referral_review_flag_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; u_r uuid; u_x uuid; a uuid; b uuid; c uuid; d4 uuid; e uuid;
  ia public.referral_invites%rowtype; ib public.referral_invites%rowtype; id_ public.referral_invites%rowtype;
  s public.referral_invite_signals%rowtype; s2 public.referral_invite_signals%rowtype;
  r jsonb; r2 jsonb; byl jsonb; d text; bad text := ''; hv record;
  ip1 constant text := '203.0.113.10'; ip2 constant text := '198.51.100.7'; ip3 constant text := '203.0.113.99';
  dev1 constant text := 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1'; dev2 constant text := 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb2';
  dev3 constant text := 'ccccccccccccccccccccccccccccccc3'; dev4 constant text := 'ddddddddddddddddddddddddddddddd4';
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    adm := pg_temp.mk_acct('zzrf-adm@example.invalid', '+916000000800');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    u_r := pg_temp.mk_acct('zzrf-ref@example.invalid', '+916000000801', 'Flag Referrer');
    u_x := pg_temp.mk_acct('zzrf-other@example.invalid', '+916000000802', 'Flag Other');
    perform pg_temp.flag('referral_live', 'campus');
    perform pg_temp.flag('referral_new_lead_only', 'off');
    insert into public.referral_campus_students (email, full_name, campus, user_id, linked_at)
    values ('zzrf-ref@example.invalid', 'Flag Referrer', 'ZZ', u_r, now());
    a := pg_temp.inv(u_r, '6000000811'); b := pg_temp.inv(u_r, '6000000812'); c := pg_temp.inv(u_r, '6000000813');
    d4 := pg_temp.inv(u_r, '6000000814'); e := pg_temp.inv(u_r, '6000000815');
    select * into ia from public.referral_invites where id = a;
    select * into ib from public.referral_invites where id = b;
    select * into id_ from public.referral_invites where id = d4;

    -- R1 · only the server may write or read signals
    r  := pg_temp.call_as(u_r, format('select public.referral_note_signal(%L::jsonb)', jsonb_build_object('side', 'referrer', 'invite_id', a, 'ip', ip1)::text));
    r2 := pg_temp.call_as(null, format('select public.referral_note_signal(%L::jsonb)', jsonb_build_object('side', 'referrer', 'invite_id', a, 'ip', ip1)::text), true);
    byl := pg_temp.call_as(u_r, 'select to_jsonb(count(*)) from public.referral_invite_signals');
    t_name := t_name || text 'R1 a logged-in user and anon cannot write a signal (42501); a user cannot read the signal table (42501)';
    t_det := t_det || (r::text || ' ' || r2::text || ' ' || byl::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501' and byl->>'sqlstate' = '42501'
                         and (select count(*) from public.referral_invite_signals where invite_id = a) = 0);

    -- R2 · bad requests are refused, hostile values never raise, nothing is stored
    for hv in select * from (values
        ('sql null', null::jsonb), ('json null', 'null'::jsonb), ('array', '[]'::jsonb), ('text', '"x"'::jsonb),
        ('no side', jsonb_build_object('invite_id', a, 'ip', ip1)),
        ('bad side', jsonb_build_object('side', 'admin', 'invite_id', a, 'ip', ip1)),
        ('no locator', jsonb_build_object('side', 'friend', 'ip', ip1)),
        ('two locators', jsonb_build_object('side', 'friend', 'invite_id', a, 'token', ia.token, 'ip', ip1)),
        ('unknown key', jsonb_build_object('side', 'friend', 'invite_id', a, 'ip', ip1, 'same_device', 'true')),
        ('ip is a number', jsonb_build_object('side', 'friend', 'invite_id', a, 'ip', 12345)),
        ('device is an object', jsonb_build_object('side', 'friend', 'invite_id', a, 'device', '{"a":1}'::jsonb)),
        ('invite id not a uuid', jsonb_build_object('side', 'friend', 'invite_id', ''' OR 1=1 --', 'ip', ip1)),
        ('token wrong shape', jsonb_build_object('side', 'friend', 'token', 'zz' || ia.token, 'ip', ip1)),
        ('code wrong shape', jsonb_build_object('side', 'friend', 'code', 'REF''; drop table x; --', 'ip', ip1)),
        ('huge side', jsonb_build_object('side', repeat('A', 100000), 'invite_id', a, 'ip', ip1))) as v(label, p)
    loop
      r := pg_temp.note(hv.p);
      if r->>'error' is distinct from 'bad_request' then bad := bad || hv.label || '→' || left(r::text, 60) || '; '; end if;
    end loop;
    t_name := t_name || text 'R2 fifteen bad or hostile requests are all answered bad_request, none raises, nothing is stored';
    t_det := t_det || format('not_refused=%s rows=%s', coalesce(nullif(bad, ''), 'none'), (select count(*) from public.referral_invite_signals));
    t_pass := t_pass || (bad = '' and (select count(*) from public.referral_invite_signals) = 0);

    -- R3 · a well-formed id / token / code that matches no invite: ok, nothing noted (no difference a caller could use)
    r  := pg_temp.note(jsonb_build_object('side', 'friend', 'invite_id', gen_random_uuid(), 'ip', ip1, 'device', dev1));
    r2 := pg_temp.note(jsonb_build_object('side', 'friend', 'token', md5('zzrf-nope'), 'ip', ip1));
    byl := pg_temp.note(jsonb_build_object('side', 'friend', 'code', 'REFZZZZZZZ', 'ip', ip1));
    t_name := t_name || text 'R3 an unknown invite id, link token or code: ok with noted = false, nothing stored';
    t_det := t_det || (r::text || ' ' || r2::text || ' ' || byl::text);
    t_pass := t_pass || (r = '{"ok": true, "noted": false}'::jsonb and r2 = r and byl = r and (select count(*) from public.referral_invite_signals) = 0);

    -- R4 · the referrer's side is stored as hashes, never as typed
    r := pg_temp.note(jsonb_build_object('side', 'referrer', 'invite_id', a, 'ip', ip1, 'device', dev1));
    s := pg_temp.sig(a);
    t_name := t_name || text 'R4 referrer signal: stored as two 64-character hashes; the IP and the device id themselves are nowhere in the row; no flag yet';
    t_det := t_det || format('%s ip_hash_ok=%s device_hash_ok=%s raw_in_row=%s flags=%s/%s', r::text, s.ref_ip ~ '^[0-9a-f]{64}$', s.ref_device ~ '^[0-9a-f]{64}$',
               position(ip1 in s::text) > 0 or position(dev1 in s::text) > 0, s.same_device, s.same_network);
    t_pass := t_pass || ((r->>'noted')::boolean and s.ref_ip ~ '^[0-9a-f]{64}$' and s.ref_device ~ '^[0-9a-f]{64}$' and s.ref_at is not null
                         and position(ip1 in s::text) = 0 and position(dev1 in s::text) = 0 and not s.same_device and not s.same_network
                         and s.friend_at is null);

    -- R5 · the referrer's side is written once
    r := pg_temp.note(jsonb_build_object('side', 'referrer', 'invite_id', a, 'ip', ip2, 'device', dev2));
    s2 := pg_temp.sig(a);
    t_name := t_name || text 'R5 a second referrer signal for the same invite is ignored (first write wins)';
    t_det := t_det || format('%s unchanged=%s', r::text, s2 = s);
    t_pass := t_pass || (not (r->>'noted')::boolean and s2 = s);

    -- R6 · the friend opens the link on the referrer's device, from another network
    r := pg_temp.note(jsonb_build_object('side', 'friend', 'token', upper(ia.token), 'ip', ip2, 'device', dev1));
    s := pg_temp.sig(a);
    t_name := t_name || text 'R6 friend by link token (any letter case), same device, other network: same_device only';
    t_det := t_det || format('%s same_device=%s same_network=%s', r::text, s.same_device, s.same_network);
    t_pass := t_pass || ((r->>'noted')::boolean and s.same_device and not s.same_network and s.friend_at is not null);

    -- R7 · the friend uses the code at checkout on another device, from the referrer's network
    perform pg_temp.note(jsonb_build_object('side', 'referrer', 'invite_id', b, 'ip', ip1, 'device', dev1));
    r := pg_temp.note(jsonb_build_object('side', 'friend', 'code', lower(ib.coupon_code), 'ip', ip1, 'device', dev2));
    s := pg_temp.sig(b);
    t_name := t_name || text 'R7 friend by coupon code (any letter case), other device, same network: same_network only';
    t_det := t_det || format('%s same_device=%s same_network=%s', r::text, s.same_device, s.same_network);
    t_pass := t_pass || ((r->>'noted')::boolean and not s.same_device and s.same_network);

    -- R8 · a flag stays once it is set, even when the friend comes back from somewhere else
    s := pg_temp.sig(a);
    r := pg_temp.note(jsonb_build_object('side', 'friend', 'token', ia.token, 'ip', ip3, 'device', dev3));
    s2 := pg_temp.sig(a);
    t_name := t_name || text 'R8 the flag is sticky: a later friend signal from another device and network keeps same_device = true';
    t_det := t_det || format('same_device=%s same_network=%s friend_device_changed=%s', s2.same_device, s2.same_network, s2.friend_device <> s.friend_device);
    t_pass := t_pass || (s2.same_device and not s2.same_network and s2.friend_device <> s.friend_device);

    -- R9 · nothing in common: checked, no flag
    perform pg_temp.note(jsonb_build_object('side', 'referrer', 'invite_id', c, 'ip', ip1, 'device', dev1));
    perform pg_temp.note(jsonb_build_object('side', 'friend', 'invite_id', c, 'ip', ip2, 'device', dev2));
    s := pg_temp.sig(c);
    t_name := t_name || text 'R9 different device and different network: both sides stored, no flag';
    t_det := t_det || format('ref_at=%s friend_at=%s flags=%s/%s', s.ref_at is not null, s.friend_at is not null, s.same_device, s.same_network);
    t_pass := t_pass || (s.ref_at is not null and s.friend_at is not null and not s.same_device and not s.same_network);

    -- R10 · the order does not matter: friend first, referrer second
    perform pg_temp.note(jsonb_build_object('side', 'friend', 'token', id_.token, 'ip', ip3, 'device', dev4));
    s := pg_temp.sig(d4);
    r := pg_temp.note(jsonb_build_object('side', 'referrer', 'invite_id', d4, 'ip', ip3, 'device', dev4));
    s2 := pg_temp.sig(d4);
    t_name := t_name || text 'R10 friend signal first, referrer signal second, same device and network: both flags set when the second arrives';
    t_det := t_det || format('before=%s/%s after=%s/%s', s.same_device, s.same_network, s2.same_device, s2.same_network);
    t_pass := t_pass || (not s.same_device and not s.same_network and s2.same_device and s2.same_network);

    -- R11 · values that are not an IP or a device id are not used; IPv6 is accepted; an IP alone is enough
    s := pg_temp.sig(c);
    r := pg_temp.note(jsonb_build_object('side', 'friend', 'invite_id', c, 'ip', 'unknown', 'device', 'not-a-device-id'));
    s2 := pg_temp.sig(c);
    r2 := pg_temp.note(jsonb_build_object('side', 'friend', 'invite_id', c, 'ip', '2001:DB8::1'));
    t_name := t_name || text 'R11 "unknown" and a malformed device id are not stored (noted = false, row unchanged); an IPv6 address alone is stored';
    t_det := t_det || format('%s unchanged=%s · ipv6 %s device_kept=%s', r::text, s2 = s, r2::text, (pg_temp.sig(c)).friend_device = s.friend_device);
    t_pass := t_pass || (not (r->>'noted')::boolean and s2 = s and (r2->>'noted')::boolean
                         and (pg_temp.sig(c)).friend_ip <> s.friend_ip and (pg_temp.sig(c)).friend_device = s.friend_device);

    -- R12 · the rewards queue carries the review values
    insert into public.referral_rewards (referrer_id, invite_id, reward_label, reward_value, status) values
      (u_r, a, 'zzrf A', 500, 'earned'), (u_r, c, 'zzrf C', 500, 'earned'), (u_r, e, 'zzrf E', 500, 'earned'), (u_r, null, 'zzrf milestone', 2000, 'earned');
    r := pg_temp.call_as(adm, format('select public.referral_admin_rewards(%L::jsonb)', jsonb_build_object('referrer_id', u_r)::text));
    select jsonb_object_agg(q->>'reward_label', q) into byl from jsonb_array_elements(r->'rows') q;
    t_name := t_name || text 'R12 rewards queue: review per reward (flagged / clean / not checked / none for a milestone) and how many of the referrer''s invites are flagged';
    t_det := t_det || format('A=%s C=%s E=%s milestone=%s referrer_flagged=%s', byl->'zzrf A'->'review', byl->'zzrf C'->'review', byl->'zzrf E'->'review',
               byl->'zzrf milestone'->'review', byl->'zzrf milestone'->'referrer_flagged');
    t_pass := t_pass || (byl->'zzrf A'->'review' = '{"checked": true, "same_device": true, "same_network": false}'::jsonb
                         and byl->'zzrf C'->'review' = '{"checked": true, "same_device": false, "same_network": false}'::jsonb
                         and byl->'zzrf E'->'review' = '{"checked": false, "same_device": false, "same_network": false}'::jsonb
                         and byl->'zzrf milestone'->'review' = 'null'::jsonb
                         and byl->'zzrf milestone'->'referrer_flagged' = '{"same_device": 2, "same_network": 2}'::jsonb
                         and byl->'zzrf A'->'referrer_flagged' = byl->'zzrf milestone'->'referrer_flagged');

    -- R13 · the queue keeps every 0240 field, shows no hash, and stays admin only
    r2 := pg_temp.call_as(u_x, 'select public.referral_admin_rewards(''{}''::jsonb)');
    s := pg_temp.sig(a);
    t_name := t_name || text 'R13 rewards queue: all 16 fields of 0240 are still there, no hash is in the answer, a non-admin is refused (42501)';
    t_det := t_det || format('fields=%s hash_in_answer=%s non_admin=%s', (select count(*) from jsonb_object_keys(byl->'zzrf A')),
               position(s.ref_ip in r::text) > 0 or position(s.ref_device in r::text) > 0, r2->>'sqlstate');
    t_pass := t_pass || ((byl->'zzrf A') ?& array['id', 'referrer_id', 'referrer_name', 'referrer_code', 'referrer_kind', 'referrer_email', 'referrer_phone',
                                                   'friend_name', 'reward_label', 'reward_value', 'status', 'note', 'earned_at', 'approved_at', 'sent_at',
                                                   'cancelled_at', 'review', 'referrer_flagged']
                         and (select count(*) from jsonb_object_keys(byl->'zzrf A')) = 18
                         and position(s.ref_ip in r::text) = 0 and position(s.ref_device in r::text) = 0 and r2->>'sqlstate' = '42501');

    -- R14 · after 90 days the hashes go, the flags and the "checked" time stay; younger rows are untouched
    update public.referral_invite_signals set ref_at = now() - interval '120 days', friend_at = now() - interval '100 days' where invite_id = a;
    s := pg_temp.sig(c);
    perform public.referral__cleanup_logs();
    s2 := pg_temp.sig(a);
    t_name := t_name || text 'R14 cleanup after 90 days: the four hashes are removed, same_device and the checked time stay; a recent row is unchanged';
    t_det := t_det || format('old_row hashes_left=%s same_device=%s ref_at=%s · recent_unchanged=%s',
               num_nonnulls(s2.ref_ip, s2.ref_device, s2.friend_ip, s2.friend_device), s2.same_device, s2.ref_at is not null, pg_temp.sig(c) = s);
    t_pass := t_pass || (num_nonnulls(s2.ref_ip, s2.ref_device, s2.friend_ip, s2.friend_device) = 0 and s2.same_device and s2.ref_at is not null
                         and pg_temp.sig(c) = s);

    -- R15 · the signal goes with its invite
    delete from public.referral_invites where id = d4;
    t_name := t_name || text 'R15 deleting an invite removes its signal row (cascade)';
    t_det := t_det || format('rows_for_deleted_invite=%s', (select count(*) from public.referral_invite_signals where invite_id = d4));
    t_pass := t_pass || ((select count(*) from public.referral_invite_signals where invite_id = d4) = 0);

    -- R16 · protection of the new objects
    select format('rls=%s policies=%s user_priv=%s anon_priv=%s fn_secdef=%s fn_path=%s fn_anon=%s fn_user=%s fn_server=%s cleanup_user=%s',
                  c2.relrowsecurity, (select count(*) from pg_policy pol where pol.polrelid = c2.oid),
                  has_table_privilege('authenticated', c2.oid, 'select, insert, update, delete, truncate, references, trigger'),
                  has_table_privilege('anon', c2.oid, 'select, insert, update, delete, truncate, references, trigger'),
                  p.prosecdef, p.proconfig = array['search_path=""'], has_function_privilege('anon', p.oid, 'execute'),
                  has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('service_role', p.oid, 'execute'),
                  has_function_privilege('authenticated', 'public.referral__cleanup_logs()', 'execute'))
      into d
      from pg_class c2, pg_proc p
     where c2.oid = 'public.referral_invite_signals'::regclass and p.oid = 'public.referral_note_signal(jsonb)'::regprocedure;
    t_name := t_name || text 'R16 signal table: RLS on, no policy, no privilege for users or anon; writer: security definer, empty search_path, server only';
    t_det := t_det || d;
    t_pass := t_pass || (d = 'rls=t policies=0 user_priv=f anon_priv=f fn_secdef=t fn_path=t fn_anon=f fn_user=f fn_server=t cleanup_user=f');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_review_flag_tests();
