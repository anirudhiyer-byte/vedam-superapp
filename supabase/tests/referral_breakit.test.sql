-- Referral Program · Phase 7 · break-it sweep over the WHOLE program — STAGING ONLY
--
-- What it does (docs/playbooks/test-security.md → "Break it yourself"):
--   1. Static surface: every referral function and table has the agreed protection.
--   2. Table sweep: a logged-in user and anon try select / insert / update / delete / truncate on every referral table.
--   3. Generated fuzz matrix: for every referral function a browser or the server can call, the keys it reads are taken
--      from its own source, and each key is sent ~20 hostile values (injection text, wrong types, huge text, bad ids …),
--      as anon, as a normal user, as an admin and as the server. A call may only (a) be refused with 42501, or
--      (b) return its normal JSON answer. Any other database error is a finding. Nothing may be created or changed.
--   4. Hand cases: protected fields from the client, locks taken for the race guard, no secret in "my invites",
--      a replayed "sent" report.
--
-- How to run: paste this whole file into the staging SQL editor or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only: @example.invalid e-mails, phones 60000007xx. Refuses to run unless app_flags.environment = 'staging'.
-- Cost: about F × V × (K + 1) calls (F functions, V hostile values, K keys per function) — a few thousand O(1) calls.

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

-- One call as a role. st = '00000' when the function returned, else the SQLSTATE it raised.
create or replace function pg_temp.fz(p_role text, p_uid uuid, p_fn text, p_has_arg boolean, p_arg jsonb,
                                      out st text, out res jsonb, out ms numeric, out msg text)
language plpgsql as $$
declare t0 timestamptz := clock_timestamp();
begin
  st := '00000';
  if p_role = 'anon' then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    set local role anon;
  elsif p_role = 'service' then
    perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
    set local role service_role;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
  begin
    if p_has_arg then execute format('select public.%I($1)', p_fn) into res using p_arg;
    else execute format('select public.%I()', p_fn) into res;
    end if;
  exception when others then
    st := sqlstate; msg := left(sqlerrm, 90);
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  ms := extract(epoch from clock_timestamp() - t0) * 1000;
end $$;

-- One raw statement as a role; returns the SQLSTATE ('00000' = it was allowed).
create or replace function pg_temp.try_sql(p_role text, p_uid uuid, p_sql text)
returns text language plpgsql as $$
declare st text := '00000';
begin
  if p_role = 'anon' then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    set local role anon;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
  begin
    execute p_sql;
  exception when others then st := sqlstate;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return st;
end $$;

-- How many rows a logged-in user gets from a count query (-1 = the query was refused).
create or replace function pg_temp.rows_as(p_uid uuid, p_sql text)
returns bigint language plpgsql as $$
declare n bigint := -1;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  set local role authenticated;
  begin
    execute p_sql into n;
  exception when others then n := -1;
  end;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return n;
end $$;

-- What hostile calls must never change.
create or replace function pg_temp.snap()
returns text language sql as $$
  select md5(concat_ws('|',
    (select string_agg(key || '=' || value, ',' order by key) from public.app_flags where key like 'referral%'),
    (select string_agg(concat_ws(':', id, kind, threshold, reward_label, reward_value, active, image_path), ',' order by id) from public.referral_slabs),
    (select string_agg(concat_ws(':', id, email, mobile, full_name, campus, user_id), ',' order by id) from public.referral_campus_students),
    (select string_agg(concat_ws(':', user_id, status, status_reason), ',' order by user_id) from public.referral_referrers),
    (select string_agg(concat_ws(':', id, status, note), ',' order by id) from public.referral_rewards),
    (select string_agg(concat_ws(':', id, status, send_status, send_attempts, friend_user_id), ',' order by id) from public.referral_invites),
    (select count(*) from public.vsat_coupons),
    (select count(*) from public.referral_notifications)));
$$;

create or replace function pg_temp.has_adv_lock(p_key text)
returns boolean language sql as $$
  select exists (
    select 1 from pg_locks l, (select hashtextextended(p_key, 0) as k) x
     where l.locktype = 'advisory' and l.pid = pg_backend_pid() and l.objsubid = 1 and l.granted
       and l.classid::bigint = ((x.k >> 32) & 4294967295) and l.objid::bigint = (x.k & 4294967295));
$$;

create or replace function pg_temp.run_referral_breakit_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; u_ok uuid; u_no uuid;
  vals jsonb; tops jsonb[]; f record; k text; v record; z record; pay jsonb; i int; d text; r jsonb; j jsonb; st text;
  s0 text; s1 text; inv_id uuid; ir public.referral_invites%rowtype; ir2 public.referral_invites%rowtype;
  n_anon int := 0; bad_anon text[] := '{}';
  n_non int := 0;  bad_non text[] := '{}';
  n_adm int := 0;  bad_adm text[] := '{}';
  n_usr int := 0;  bad_usr text[] := '{}'; codes text[] := '{}';
  n_svc int := 0;  bad_svc text[] := '{}';
  n_tbl int := 0;  bad_tbl text[] := '{}';
  slow_ms numeric := 0; slow_what text := '';
  inv0 bigint; cpn0 bigint;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    adm  := pg_temp.mk_acct('zzbk-adm@example.invalid', '+916000000700');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    u_ok := pg_temp.mk_acct('zzbk-ok@example.invalid', '+916000000701', 'Breakit Student');   -- campus student: may refer
    u_no := pg_temp.mk_acct('zzbk-no@example.invalid', '+916000000702', 'Breakit Nobody');    -- plain user: may not
    perform pg_temp.flag('referral_live', 'campus');
    insert into public.referral_campus_students (email, full_name, campus) values ('zzbk-ok@example.invalid', 'Breakit Student', 'ZZ');
    perform pg_temp.fz('user', u_ok, 'referral_campus_claim', false, null);

    -- ── B1 · static surface: functions ─────────────────────────────────────────────────────────────────────────────
    select string_agg(x.proname, ', ') into d from (
      select p.proname
        from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'public' and p.proname like 'referral%'
         and (   p.proconfig is distinct from array['search_path=""']
              or has_function_privilege('anon', p.oid, 'execute')
              or has_function_privilege('public', p.oid, 'execute')
              or (p.proname like 'referral\_\_%' and has_function_privilege('authenticated', p.oid, 'execute'))
              or (not p.prosecdef and p.proname not in ('referral__eff_status', 'referral__rand')))) x;
    t_name := t_name || text 'B1 every referral function: empty search_path, closed to anon / public, private helpers closed to users, security definer';
    t_det := t_det || format('functions=%s offenders=%s',
               (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'referral%'),
               coalesce(d, 'none'));
    t_pass := t_pass || (d is null);

    -- ── B2 · static surface: tables ────────────────────────────────────────────────────────────────────────────────
    select string_agg(x.relname, ', ') into d from (
      select c.relname
        from pg_class c join pg_namespace n on n.oid = c.relnamespace
       where n.nspname = 'public' and c.relkind = 'r' and c.relname like 'referral%'
         and (   not c.relrowsecurity
              or exists (select 1 from pg_policy pol where pol.polrelid = c.oid)
              or has_table_privilege('anon', c.oid, 'select, insert, update, delete, truncate, references, trigger')
              or has_table_privilege('authenticated', c.oid, 'select, insert, update, delete, truncate, references, trigger'))) x;
    t_name := t_name || text 'B2 every referral table: RLS on, no policy, no privilege of any kind for anon / authenticated';
    t_det := t_det || format('tables=%s offenders=%s',
               (select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r' and c.relname like 'referral%'),
               coalesce(d, 'none'));
    t_pass := t_pass || (d is null);

    -- ── B3 · table sweep: 5 statements × 2 roles on every referral table ───────────────────────────────────────────
    for f in
      select c.relname,
             (select a.attname from pg_attribute a where a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
                 and a.attidentity = '' and a.attgenerated = '' order by a.attnum limit 1) as col   -- a plain column: an identity column fails earlier, with 428C9
        from pg_class c join pg_namespace n on n.oid = c.relnamespace
       where n.nspname = 'public' and c.relkind = 'r' and c.relname like 'referral%' order by 1
    loop
      for v in select * from (values ('user'), ('anon')) as roles(role) loop
        for z in select * from (values
                   ('select', format('select count(*) from public.%I', f.relname)),
                   ('insert', format('insert into public.%I default values', f.relname)),
                   ('update', format('update public.%I set %I = %I', f.relname, f.col, f.col)),
                   ('delete', format('delete from public.%I', f.relname)),
                   ('truncate', format('truncate public.%I', f.relname))) as ops(op, q)
        loop
          st := pg_temp.try_sql(v.role, u_ok, z.q);
          n_tbl := n_tbl + 1;
          if st <> '42501' then bad_tbl := bad_tbl || format('%s %s on %s → %s', v.role, z.op, f.relname, st); end if;
        end loop;
      end loop;
    end loop;
    t_name := t_name || text 'B3 direct select / insert / update / delete / truncate on every referral table is refused (42501) for a user and for anon';
    t_det := t_det || format('statements=%s not_refused=%s %s', n_tbl, cardinality(bad_tbl), array_to_string(bad_tbl[1:6], '; '));
    t_pass := t_pass || (n_tbl > 0 and cardinality(bad_tbl) = 0);

    -- ── the fuzz matrix ────────────────────────────────────────────────────────────────────────────────────────────
    vals := jsonb_build_object(
      'sqli',     '''; drop table public.referral_invites; select pg_sleep(5); --',
      'or11',     ''' OR 1=1 --',
      'pct',      '%_\%'' || pg_sleep(5) || ''',
      'obj',      '{"a":{"b":[1,2,{"c":null}]}}'::jsonb,
      'arr',      '[1,"x",null,[],{}]'::jsonb,
      'bignum',   '1e308'::jsonb,
      'neg',      -1,
      'zero',     0,
      'float',    1.5,
      'true',     true,
      'null',     null,
      'empty',    '',
      'spaces',   E'   \t\n  ',
      'long',     repeat('A', 100000),
      'dots',     repeat('a. ', 20000),
      'uuid0',    '00000000-0000-0000-0000-000000000000',
      'notuuid',  'not-a-uuid',
      'bigint',   '99999999999999999999999999',
      'baddate',  '2026-13-45T99:99:99Z',
      'hidden',   U&'\202Eevil\200B<script>alert(1)</script>',
      'emoji',    U&'\+01F600\+01F600 <img src=x onerror=alert(1)>',
      'phoneish', '+91 98765 43210; 9876543210');
    tops := array[null::jsonb, 'null'::jsonb, '[]'::jsonb, '"x"'::jsonb, '42'::jsonb, 'true'::jsonb, '{}'::jsonb,
                  '{"zz_unknown":1}'::jsonb,
                  (select jsonb_object_agg('k' || g, g) from generate_series(1, 300) g),
                  '{"a":{"a":{"a":{"a":{"a":{"a":{"a":{"a":{"a":{"a":1}}}}}}}}}}'::jsonb];
    select count(*) into inv0 from public.referral_invites;
    select count(*) into cpn0 from public.vsat_coupons;
    s0 := pg_temp.snap();

    for f in
      select p.proname, (p.pronargs = 1) as has_arg,
             (p.proname like 'referral\_admin\_%') as is_admin,
             has_function_privilege('authenticated', p.oid, 'execute') as auth_x,
             (p.proname not like 'referral\_\_%' and not has_function_privilege('authenticated', p.oid, 'execute')
                and has_function_privilege('service_role', p.oid, 'execute')) as is_service,
             (select coalesce(array_agg(distinct s.m[1]), '{}')
                from (select regexp_matches(
                               p.prosrc || ' ' || coalesce((select string_agg(q.prosrc, ' ')
                                                              from pg_proc q join pg_namespace qn on qn.oid = q.pronamespace
                                                             where qn.nspname = 'public' and q.proname like 'referral\_\_%'
                                                               and position(q.proname || '(p)' in p.prosrc) > 0), ''),
                               'p\s*->>?\s*''([a-z_0-9]+)''', 'g') as m) s) as keys
        from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'public' and p.proname like 'referral%' and p.prorettype = 'jsonb'::regtype
         and (p.pronargs = 0 or (p.pronargs = 1 and p.proargtypes[0] = 'jsonb'::regtype))
       order by 1
    loop
      -- anon: three shapes are enough, the refusal comes before the body runs
      for i in 1 .. 3 loop
        select * into z from pg_temp.fz('anon', null, f.proname, f.has_arg, tops[i + 5]);
        n_anon := n_anon + 1;
        if z.st <> '42501' then bad_anon := bad_anon || format('%s → %s', f.proname, z.st); end if;
      end loop;

      -- every payload for this function: 10 top-level shapes, then each hostile value on all keys and on each key alone
      for v in
        select 'top' || o.ord as label, o.t as payload
          from unnest(tops) with ordinality as o(t, ord) where f.has_arg
        union all
        select e.key || ':*', (select jsonb_object_agg(kk, e.value) from unnest(f.keys) kk)
          from jsonb_each(vals) e where f.has_arg and cardinality(f.keys) > 0
        union all
        select e.key || ':' || kk, jsonb_build_object(kk, e.value)
          from jsonb_each(vals) e, unnest(f.keys) kk where f.has_arg
        union all
        select 'noarg', null::jsonb where not f.has_arg
      loop
        if f.is_admin or not f.auth_x then
          -- a normal logged-in user on an admin or private function: refused, whatever the payload
          select * into z from pg_temp.fz('user', u_ok, f.proname, f.has_arg, v.payload);
          n_non := n_non + 1;
          if z.st <> '42501' then bad_non := bad_non || format('%s [%s] → %s %s', f.proname, v.label, z.st, coalesce(z.msg, left(z.res::text, 60))); end if;
          if z.ms > slow_ms then slow_ms := z.ms; slow_what := f.proname || ' [' || v.label || '] as user'; end if;
        end if;

        if f.is_admin then
          select * into z from pg_temp.fz('user', adm, f.proname, f.has_arg, v.payload);
          n_adm := n_adm + 1;
          if z.st <> '00000' then bad_adm := bad_adm || format('%s [%s] → %s %s', f.proname, v.label, z.st, z.msg); end if;
          if z.ms > slow_ms then slow_ms := z.ms; slow_what := f.proname || ' [' || v.label || '] as admin'; end if;
        end if;

        if f.auth_x and not f.is_admin then
          delete from public.pp_rate_limits where key like 'ref_invite:u:%' and right(key, 36) in (u_ok::text, u_no::text);   -- keep the attempt limit (20 an hour) out of the way; only our two test users
          select * into z from pg_temp.fz('user', u_ok, f.proname, f.has_arg, v.payload);
          n_usr := n_usr + 1;
          if z.st <> '00000' then bad_usr := bad_usr || format('%s [%s] → %s %s', f.proname, v.label, z.st, z.msg); end if;
          if z.ms > slow_ms then slow_ms := z.ms; slow_what := f.proname || ' [' || v.label || '] as student'; end if;
          if f.proname = 'referral_create_invite' and z.res ? 'code' and not (z.res->>'code' = any (codes)) then codes := codes || (z.res->>'code'); end if;
          select * into z from pg_temp.fz('user', u_no, f.proname, f.has_arg, v.payload);
          n_usr := n_usr + 1;
          if z.st <> '00000' then bad_usr := bad_usr || format('%s [%s] not-eligible → %s %s', f.proname, v.label, z.st, z.msg); end if;
        end if;
      end loop;
    end loop;

    t_name := t_name || text 'B4 anon: every callable referral function is refused (42501)';
    t_det := t_det || format('calls=%s other=%s %s', n_anon, cardinality(bad_anon), array_to_string(bad_anon[1:6], '; '));
    t_pass := t_pass || (n_anon > 0 and cardinality(bad_anon) = 0);

    t_name := t_name || text 'B5 a normal user on admin and private functions: always 42501, for every hostile payload (nothing runs before the check)';
    t_det := t_det || format('calls=%s other=%s %s', n_non, cardinality(bad_non), array_to_string(bad_non[1:6], '; '));
    t_pass := t_pass || (n_non > 0 and cardinality(bad_non) = 0);

    t_name := t_name || text 'B6 an admin sending hostile payloads: every admin function answers, none raises a database error';
    t_det := t_det || format('calls=%s raised=%s %s', n_adm, cardinality(bad_adm), array_to_string(bad_adm[1:8], '; '));
    t_pass := t_pass || (n_adm > 0 and cardinality(bad_adm) = 0);

    t_name := t_name || text 'B7 a student (and a user who may not refer) sending hostile payloads: every function answers, no invite or coupon is made';
    t_det := t_det || format('calls=%s raised=%s invite_codes=%s new_invites=%s new_coupons=%s %s', n_usr, cardinality(bad_usr),
               array_to_string(codes, ','), (select count(*) from public.referral_invites) - inv0,
               (select count(*) from public.vsat_coupons) - cpn0, array_to_string(bad_usr[1:6], '; '));
    t_pass := t_pass || (n_usr > 0 and cardinality(bad_usr) = 0 and not ('OK' = any (codes))
                         and (select count(*) from public.referral_invites) = inv0 and (select count(*) from public.vsat_coupons) = cpn0);

    s1 := pg_temp.snap();
    t_name := t_name || text 'B8 after all hostile admin and user calls: settings, rewards menu, campus list, referrers, rewards, invites, coupons are unchanged';
    t_det := t_det || format('same=%s', s0 = s1);
    t_pass := t_pass || (s0 = s1);

    -- (the hand cases run before the server fuzz, because that fuzz may claim invites from the send queue)
    -- ── hand cases ─────────────────────────────────────────────────────────────────────────────────────────────────
    -- B11 · protected fields sent by the client are refused, nothing is made
    delete from public.pp_rate_limits where key like 'ref_invite:u:%' and right(key, 36) in (u_ok::text, u_no::text);
    d := '';
    for k in select unnest(array['referrer_id', 'user_id', 'status', 'discount', 'discount_amount', 'expires_at', 'coupon_code', 'token', 'reward_counted', 'send_status']) loop
      select * into z from pg_temp.fz('user', u_ok, 'referral_create_invite', true,
                 jsonb_build_object('friend_name', 'Protected Field', 'friend_phone', '6000000770') || jsonb_build_object(k, case when k like '%id' then to_jsonb(adm) else to_jsonb('paid'::text) end));
      if z.st <> '00000' or z.res->>'code' is distinct from 'BAD_REQUEST' then d := d || format('%s→%s/%s ', k, z.st, z.res->>'code'); end if;
    end loop;
    t_name := t_name || text 'B11 an invite carrying a protected field (referrer, status, discount, expiry, code, token …) is refused as BAD_REQUEST; nothing is made';
    t_det := t_det || format('accepted=%s new_invites=%s', coalesce(nullif(d, ''), 'none'), (select count(*) from public.referral_invites) - inv0);
    t_pass := t_pass || (d = '' and (select count(*) from public.referral_invites) = inv0);

    -- B12 · the same invite without the extra field works (so the checks above really ran as a person who may refer),
    --       and the race guard is in place: this transaction now holds the lock of the referrer and of the friend
    delete from public.pp_rate_limits where key like 'ref_invite:u:%' and right(key, 36) in (u_ok::text, u_no::text);
    select * into z from pg_temp.fz('user', u_ok, 'referral_create_invite', true,
               jsonb_build_object('friend_name', 'Protected Field', 'friend_phone', '6000000770', 'friend_email', 'zzbk-friend@example.invalid'));
    inv_id := nullif(z.res->>'invite_id', '')::uuid;
    select * into ir from public.referral_invites where id = inv_id;
    t_name := t_name || text 'B12 a clean invite is made, and the transaction holds the referrer lock and the friend lock (two requests for one friend cannot both pass)';
    t_det := t_det || format('code=%s referrer_lock=%s friend_lock=%s', z.res->>'code',
               pg_temp.has_adv_lock('referral:referrer:' || u_ok::text), pg_temp.has_adv_lock('referral:friend:' || coalesce(ir.friend_phone, '?')));
    t_pass := t_pass || (z.res->>'code' = 'OK' and ir.id is not null
                         and pg_temp.has_adv_lock('referral:referrer:' || u_ok::text) and pg_temp.has_adv_lock('referral:friend:' || ir.friend_phone));

    -- B13 · nothing secret comes back to the referrer, and the code cannot be read from other tables
    select * into z from pg_temp.fz('user', u_ok, 'referral_my_invites', false, null);
    r := z.res;
    select * into z from pg_temp.fz('user', u_ok, 'referral_my_status', false, null);
    d := pg_temp.try_sql('user', u_ok, 'select count(*) from public.vsat_coupons');
    t_name := t_name || text 'B13 "my invites" and "my status" carry no link token, no coupon code and no full friend number; coupons cannot be read and the audit log (which has the invite) shows a user no row';
    t_det := t_det || format('token_in_answer=%s code_in_answer=%s phone_in_answer=%s coupons_read=%s audit_rows_seen=%s',
               position(ir.token in r::text || z.res::text) > 0, position(ir.coupon_code in r::text || z.res::text) > 0,
               position(right(ir.friend_phone, 10) in r::text || z.res::text) > 0, d,
               pg_temp.rows_as(u_ok, 'select count(*) from public.audit_log'));
    t_pass := t_pass || (position(ir.token in r::text || z.res::text) = 0 and position(ir.coupon_code in r::text || z.res::text) = 0
                         and position(right(ir.friend_phone, 10) in r::text || z.res::text) = 0 and d = '42501'
                         and pg_temp.rows_as(u_ok, 'select count(*) from public.audit_log') = 0
                         and (select count(*) from public.audit_log a where a.table_name = 'referral_invites' and a.new_data->>'id' = inv_id::text) > 0);

    -- B14 · a replayed "sent" report changes nothing (the invite has an e-mail, so test mode makes a job without a WhatsApp template)
    perform pg_temp.flag('referral_send', 'test');
    perform pg_temp.flag('referral_test_email', 'zzbk-test@example.invalid');
    delete from public.app_flags where key in ('referral_wa_template', 'referral_test_phone');
    r := public.referral_send_claim(jsonb_build_object('invite_ids', jsonb_build_array(inv_id)));
    select x into j from jsonb_array_elements(coalesce(r->'jobs', '[]'::jsonb)) x where x->>'id' = inv_id::text;
    pay := jsonb_build_object('id', inv_id, 'claimed_at', j->>'claimed_at', 'sent', '["email"]'::jsonb, 'failed', '[]'::jsonb);
    r := public.referral_send_done(pay);
    select * into ir from public.referral_invites where id = inv_id;
    j := public.referral_send_done(pay);
    select * into ir2 from public.referral_invites where id = inv_id;
    t_name := t_name || text 'B14 the same "sent" report sent twice: the first is taken, the second is refused and the invite does not change';
    t_det := t_det || format('first=%s second=%s unchanged=%s', r::text, j::text, ir = ir2);
    t_pass := t_pass || (r->>'error' is null and j->>'error' is not null and ir = ir2 and ir.send_status = 'sent');

    -- server functions (service role) with the same matrix: they must answer, never raise
    for f in
      select p.proname,
             (select coalesce(array_agg(distinct s.m[1]), '{}')
                from (select regexp_matches(p.prosrc, 'p\s*->>?\s*''([a-z_0-9]+)''', 'g') as m) s) as keys
        from pg_proc p join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'public' and p.proname like 'referral%' and p.proname not like 'referral\_\_%'
         and p.prorettype = 'jsonb'::regtype and p.pronargs = 1 and p.proargtypes[0] = 'jsonb'::regtype
         and not has_function_privilege('authenticated', p.oid, 'execute') and has_function_privilege('service_role', p.oid, 'execute')
       order by 1
    loop
      for v in
        select 'top' || o.ord as label, o.t as payload from unnest(tops) with ordinality as o(t, ord)
        union all
        select e.key || ':*', (select jsonb_object_agg(kk, e.value) from unnest(f.keys) kk) from jsonb_each(vals) e where cardinality(f.keys) > 0
        union all
        select e.key || ':' || kk, jsonb_build_object(kk, e.value) from jsonb_each(vals) e, unnest(f.keys) kk
      loop
        select * into z from pg_temp.fz('service', null, f.proname, true, v.payload);
        n_svc := n_svc + 1;
        if z.st <> '00000' then bad_svc := bad_svc || format('%s [%s] → %s %s', f.proname, v.label, z.st, z.msg); end if;
        if z.ms > slow_ms then slow_ms := z.ms; slow_what := f.proname || ' [' || v.label || '] as server'; end if;
      end loop;
    end loop;
    t_name := t_name || text 'B9 the server functions (link, code at checkout, send and notify queues) with hostile payloads: all answer, none raises';
    t_det := t_det || format('calls=%s raised=%s %s', n_svc, cardinality(bad_svc), array_to_string(bad_svc[1:8], '; '));
    t_pass := t_pass || (n_svc > 0 and cardinality(bad_svc) = 0);

    t_name := t_name || text 'B10 no hostile call takes long (no slow pattern match on huge text): slowest under 1000 ms';
    t_det := t_det || format('slowest=%s ms · %s', round(slow_ms, 1), slow_what);
    t_pass := t_pass || (slow_ms < 1000);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_breakit_tests();
