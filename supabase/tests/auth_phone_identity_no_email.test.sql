-- Auth · tests for migration 0214 (a phone identity never holds an e-mail) — STAGING ONLY
--
-- How to run: paste this whole file into the staging SQL editor or run it through the Supabase MCP. The last statement
-- returns one row per test: test | pass | detail. Before 0214 the T/G/C/B/S/K tests fail (trigger, function and backup
-- table do not exist yet). Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names, phones 99914xxxxxxx). It refuses to run unless
-- app_flags.environment = 'staging'.
--
-- The S tests replay the production case of 9 Dec 2026 with the two questions Supabase Auth asks before it accepts
-- an e-mail on an account ("is it in another user's identity?", then "is it another user's login e-mail?"):
--   A  signs up with a phone and types e-mail OLD, later verifies e-mail NEW (OLD is abandoned)
--   B  signs up with another phone and types OLD
--   B must be able to verify OLD (no other account holds it); NEW must stay taken by A.

create or replace function pg_temp.mk_phone_user(p_phone text, p_typed_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, phone, raw_user_meta_data, aud, role)
  values (v, p_phone, jsonb_build_object('full_name', 'ZZTEST 0214', 'email', p_typed_email, 'consent_given', 'true'),
          'authenticated', 'authenticated');
  return v;
end $$;

-- the identity row Supabase Auth writes for a phone signup: the signup metadata is copied into identity_data
create or replace function pg_temp.mk_phone_identity(p_uid uuid, p_phone text, p_typed_email text)
returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into auth.identities (provider_id, user_id, provider, identity_data, last_sign_in_at, created_at, updated_at)
  values (p_uid::text, p_uid, 'phone',
          jsonb_build_object('sub', p_uid::text, 'phone', p_phone, 'email', p_typed_email, 'email_verified', false,
                             'phone_verified', true, 'full_name', 'ZZTEST 0214', 'consent_given', 'true'),
          now(), now(), now())
  returning id into v;
  return v;
end $$;

-- Supabase Auth's duplicate check for "user p_me wants e-mail p_email": other users that hold it in an identity,
-- plus other users that have it as login e-mail. 0 = the e-mail is accepted.
create or replace function pg_temp.auth_email_holders(p_me uuid, p_email text)
returns int language sql as $$
  select (select count(distinct i.user_id) from auth.identities i where i.email = lower(p_email) and i.user_id <> p_me)::int
       + (select count(*) from auth.users u where lower(u.email) = lower(p_email) and u.id <> p_me)::int
$$;

create or replace function pg_temp.run_auth_phone_identity_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  e_old constant text := 'ZZTest-Old-0214@example.invalid';
  e_new constant text := 'zztest-new-0214@example.invalid';
  ph_a  constant text := '99914' || lpad((floor(random() * 1000000))::int::text, 6, '0') || '1';
  ph_b  constant text := '99914' || lpad((floor(random() * 1000000))::int::text, 6, '0') || '2';
  a uuid; b uuid; ida uuid; idb uuid; ide uuid; idg uuid;
  n int; s text; j jsonb; ok boolean; fn oid;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'auth_phone_identity_no_email.test.sql runs on staging only';
  end if;

  begin
    -- ════ T. the trigger ════
    t_name := t_name || text 'T trigger exists on auth.identities: before insert or update, row level, enabled, with a WHEN clause';
    select count(*) into n from pg_trigger t
     where t.tgrelid = 'auth.identities'::regclass and t.tgname = 'trg_phone_identity_no_email'
       and t.tgtype = 23 and t.tgenabled = 'O' and t.tgqual is not null and not t.tgisinternal;
    t_det := t_det || n::text; t_pass := t_pass || (n = 1);

    -- ════ G. grants ════
    select p.oid into fn from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname = 'auth__phone_identity_no_email';
    t_name := t_name || text 'G function: empty search_path, not security definer, no execute for public / anon / authenticated, execute for supabase_auth_admin';
    select format('cfg=%s secdef=%s anon=%s auth=%s authadmin=%s', p.proconfig, p.prosecdef,
                  has_function_privilege('anon', p.oid, 'execute'), has_function_privilege('authenticated', p.oid, 'execute'),
                  has_function_privilege('supabase_auth_admin', p.oid, 'execute')),
           (p.proconfig = array['search_path=""'] and not p.prosecdef
            and not has_function_privilege('anon', p.oid, 'execute') and not has_function_privilege('authenticated', p.oid, 'execute')
            and has_function_privilege('supabase_auth_admin', p.oid, 'execute'))
      into s, ok from pg_proc p where p.oid = fn;
    t_det := t_det || coalesce(s, 'function missing'); t_pass := t_pass || coalesce(ok, false);

    t_name := t_name || text 'G backup table: RLS on, no policies, nothing for anon / authenticated';
    select format('rls=%s policies=%s anon=%s auth=%s', c.relrowsecurity,
                  (select count(*) from pg_policies where schemaname = 'public' and tablename = 'auth_identity_email_removed'),
                  has_table_privilege('anon', c.oid, 'select,insert,update,delete'),
                  has_table_privilege('authenticated', c.oid, 'select,insert,update,delete')),
           (c.relrowsecurity
            and not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'auth_identity_email_removed')
            and not has_table_privilege('anon', c.oid, 'select,insert,update,delete')
            and not has_table_privilege('authenticated', c.oid, 'select,insert,update,delete'))
      into s, ok from pg_class c where c.oid = to_regclass('public.auth_identity_email_removed');
    t_det := t_det || coalesce(s, 'table missing'); t_pass := t_pass || coalesce(ok, false);

    -- ════ C. the clean-up ════
    t_name := t_name || text 'C no phone identity in the database holds an e-mail';
    select count(*) into n from auth.identities where provider = 'phone' and (email is not null or identity_data ? 'email');
    t_det := t_det || n::text; t_pass := t_pass || (n = 0);

    t_name := t_name || text 'C every backup row points at a phone identity that no longer has an e-mail';
    if to_regclass('public.auth_identity_email_removed') is null then
      t_det := t_det || text 'table missing'; t_pass := t_pass || false;
    else
      execute $q$ select count(*) filter (where not exists (select 1 from auth.identities i
                                           where i.id = r.identity_id and i.provider = 'phone' and i.email is null)),
                         count(*) from public.auth_identity_email_removed r $q$ into n, s;
      t_det := t_det || (n::text || ' bad of ' || s); t_pass := t_pass || (n = 0);
    end if;

    -- ════ B. behaviour of the trigger ════
    a := pg_temp.mk_phone_user(ph_a, e_old);
    ida := pg_temp.mk_phone_identity(a, ph_a, e_old);
    select identity_data into j from auth.identities where id = ida;
    t_name := t_name || text 'B insert: a phone identity that arrives with an e-mail is stored without it';
    t_det := t_det || j::text;
    t_pass := t_pass || (not (j ? 'email') and (select email is null from auth.identities where id = ida));

    t_name := t_name || text 'B insert: every other key of the phone identity is kept';
    t_det := t_det || (select string_agg(k, ',' order by k) from jsonb_object_keys(j) k);
    t_pass := t_pass || (j ->> 'sub' = a::text and j ->> 'phone' = ph_a and j ->> 'full_name' = 'ZZTEST 0214'
                         and j ->> 'consent_given' = 'true' and j ->> 'phone_verified' = 'true' and j ? 'email_verified');

    update auth.identities set identity_data = identity_data || jsonb_build_object('email', e_old) where id = ida;
    t_name := t_name || text 'B update: an e-mail written into a phone identity later is removed again';
    select identity_data into j from auth.identities where id = ida;
    t_det := t_det || (j ? 'email')::text; t_pass := t_pass || (not (j ? 'email'));

    update auth.identities set last_sign_in_at = now() + interval '1 minute' where id = ida;
    t_name := t_name || text 'B update: a login (last_sign_in_at) changes nothing in identity_data';
    t_det := t_det || (select identity_data::text from auth.identities where id = ida);
    t_pass := t_pass || ((select identity_data from auth.identities where id = ida) = j);

    -- A verifies a different e-mail: login e-mail + an e-mail identity, as Supabase Auth writes them
    update auth.users set email = e_new, email_confirmed_at = now() where id = a;
    insert into auth.identities (provider_id, user_id, provider, identity_data, last_sign_in_at, created_at, updated_at)
    values (a::text, a, 'email', jsonb_build_object('sub', a::text, 'email', e_new, 'email_verified', true), now(), now(), now())
    returning id into ide;
    t_name := t_name || text 'B an e-mail identity keeps its e-mail (insert and update)';
    update auth.identities set last_sign_in_at = now() where id = ide;
    select email into s from auth.identities where id = ide;
    t_det := t_det || coalesce(s, 'null'); t_pass := t_pass || (s = e_new);

    insert into auth.identities (provider_id, user_id, provider, identity_data, last_sign_in_at, created_at, updated_at)
    values ('zztest-0214-' || a::text, a, 'google', jsonb_build_object('sub', 'zztest-0214', 'email', 'zztest-g-0214@example.invalid'), now(), now(), now())
    returning id into idg;
    t_name := t_name || text 'B an OAuth identity keeps its e-mail';
    select email into s from auth.identities where id = idg;
    t_det := t_det || coalesce(s, 'null'); t_pass := t_pass || (s = 'zztest-g-0214@example.invalid');
    delete from auth.identities where id = idg;

    -- ════ S. the production case ════
    b := pg_temp.mk_phone_user(ph_b, e_old);
    idb := pg_temp.mk_phone_identity(b, ph_b, e_old);

    t_name := t_name || text 'S the typed e-mail still reaches the profile (handle_new_user is untouched)';
    select email into s from public.profiles where id = b;
    t_det := t_det || coalesce(s, 'null'); t_pass := t_pass || (lower(s) = lower(e_old));

    t_name := t_name || text 'S B can verify the e-mail A typed and abandoned: no other account holds it for Supabase Auth';
    n := pg_temp.auth_email_holders(b, e_old);
    t_det := t_det || n::text; t_pass := t_pass || (n = 0);

    t_name := t_name || text 'S A''s verified e-mail stays taken: B cannot take it';
    n := pg_temp.auth_email_holders(b, e_new);
    t_det := t_det || n::text; t_pass := t_pass || (n >= 1);

    t_name := t_name || text 'S our own check agrees with Supabase Auth for the verified e-mail (signup_conflict = email)';
    s := public.signup_conflict(null, e_new);
    t_det := t_det || coalesce(s, 'null'); t_pass := t_pass || (s = 'email');

    t_name := t_name || text 'S A can still keep its own e-mail (the check ignores the asking account)';
    n := pg_temp.auth_email_holders(a, e_new);
    t_det := t_det || n::text; t_pass := t_pass || (n = 0);

    -- ════ K. break it (checklist 1.4) ════
    update auth.identities set identity_data = identity_data || '{"email": null}'::jsonb where id = idb;
    t_name := t_name || text 'K an e-mail key with a JSON null is removed too';
    t_det := t_det || (select identity_data ? 'email' from auth.identities where id = idb)::text;
    t_pass := t_pass || (select not (identity_data ? 'email') from auth.identities where id = idb);

    update auth.identities set identity_data = identity_data || '{"email": {"x": [1, 2]}}'::jsonb where id = idb;
    t_name := t_name || text 'K an e-mail key of the wrong type (object) is removed too';
    t_det := t_det || (select identity_data ? 'email' from auth.identities where id = idb)::text;
    t_pass := t_pass || (select not (identity_data ? 'email') from auth.identities where id = idb);

    update auth.identities
       set identity_data = identity_data || jsonb_build_object('email', repeat('x', 100000) || '@example.invalid')
                           || (select jsonb_object_agg('zzk' || g, g) from generate_series(1, 300) g)
     where id = idb;
    t_name := t_name || text 'K oversized input: a 100 kB e-mail is removed, the 300 other keys are kept';
    select count(*) into n from auth.identities i, jsonb_object_keys(i.identity_data) k where i.id = idb and k like 'zzk%';
    t_det := t_det || n::text;
    t_pass := t_pass || (n = 300 and (select not (identity_data ? 'email') from auth.identities where id = idb));

    t_name := t_name || text 'K a logged-in user cannot call the trigger function or read the backup table';
    s := '';
    begin
      perform set_config('request.jwt.claims', json_build_object('sub', b, 'role', 'authenticated')::text, true);
      set local role authenticated;
      execute 'select public.auth__phone_identity_no_email()';
      reset role; s := s || 'fn callable;';
    exception when others then reset role; s := s || 'fn ' || sqlstate || ';';
    end;
    begin
      set local role authenticated;
      execute 'select count(*) from public.auth_identity_email_removed' into n;
      reset role; s := s || ' table readable';
    exception when others then reset role; s := s || ' table ' || sqlstate;
    end;
    begin
      set local role anon;
      execute 'select count(*) from public.auth_identity_email_removed' into n;
      reset role; s := s || ' anon readable';
    exception when others then reset role; s := s || ' anon ' || sqlstate;
    end;
    perform set_config('request.jwt.claims', '', true);
    t_det := t_det || s; t_pass := t_pass || (s = 'fn 42501; table 42501 anon 42501');

    t_name := t_name || text 'K running the clean-up again changes nothing (idempotent)';
    update auth.identities set identity_data = identity_data - 'email' where provider = 'phone' and identity_data ? 'email';
    get diagnostics n = row_count;
    t_det := t_det || n::text; t_pass := t_pass || (n = 0);

    -- ════ P. signup still works ════
    t_name := t_name || text 'P preflight_signup_test() is ok';
    select p.ok, p.detail into ok, s from public.preflight_signup_test() p;
    t_det := t_det || coalesce(s, 'null'); t_pass := t_pass || coalesce(ok, false);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_auth_phone_identity_tests();
