-- Referral Program · campus students by verified mobile + account link · database tests for migration 0250 — STAGING ONLY
--
-- How to run: apply 0231 … 0249 and 0250 on staging, then paste this whole file into the staging SQL editor or run it
-- through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only: @example.invalid e-mails, phones 600000091x. Refuses to run unless app_flags.environment = 'staging'.

create or replace function pg_temp.mk_acct(p_email text, p_phone text, p_email_ok boolean, p_phone_ok boolean, p_name text default null)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, phone, aud, role, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
  values (v, p_email, p_phone, 'authenticated', 'authenticated',
          case when p_email_ok then now() end, case when p_phone_ok then now() end, '{}'::jsonb);
  insert into public.profiles (id, email, phone, full_name) values (v, p_email, p_phone, p_name)
  on conflict (id) do update set email = excluded.email, phone = excluded.phone, full_name = excluded.full_name;
  return v;
end $$;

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

create or replace function pg_temp.kind(p_uid uuid) returns text language sql as $$
  select pg_temp.call_as(p_uid, 'select public.referral_my_status()')->>'kind';
$$;

create or replace function pg_temp.import_as(p_uid uuid, p_rows jsonb) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.referral_admin_campus_import(%L::jsonb)', jsonb_build_object('rows', p_rows)::text));
$$;

create or replace function pg_temp.run_referral_campus_mobile_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; u_e uuid; u_m uuid; u_mun uuid; u_eun uuid; u_y uuid; u_two uuid;
  row_e uuid; row_m uuid; r jsonb; m jsonb; d text;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    adm   := pg_temp.mk_acct('zzcm-adm@example.invalid', '+916000000910', true, true);
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    u_e   := pg_temp.mk_acct('zzcm-e@example.invalid', '+916000000911', true, false, 'Email Student');  -- verified e-mail only
    u_m   := pg_temp.mk_acct(null, '+916000000912', false, true, null);                                -- verified mobile, no e-mail
    u_mun := pg_temp.mk_acct(null, '+916000000913', false, false, null);                               -- mobile NOT verified
    u_eun := pg_temp.mk_acct('zzcm-eun@example.invalid', null, false, false, null);                    -- e-mail NOT verified
    perform pg_temp.flag('referral_live', 'campus');
    delete from public.referral_campus_students;   -- start from an empty list (rolled back)

    -- C1 · import: e-mail row, mobile-only row (typed with +91 and spaces), and four bad rows
    r := pg_temp.import_as(adm, jsonb_build_array(
      jsonb_build_object('email', 'ZZCM-E@example.invalid', 'full_name', 'ZZ Email', 'campus', 'Pune'),
      jsonb_build_object('mobile', '+91 60000 00912', 'full_name', 'ZZ Mobile', 'campus', 'Gurugram'),
      jsonb_build_object('mobile', '6000000913'),
      jsonb_build_object('email', 'zzcm-eun@example.invalid'),
      jsonb_build_object('email', 'bad@', 'full_name', 'Bad'),
      jsonb_build_object('mobile', '12345'),
      jsonb_build_object('full_name', 'Nobody'),
      to_jsonb('not an object'::text)));
    d := (select string_agg((x->>'row') || ':' || (x->>'reason'), ',' order by (x->>'row')::int) from jsonb_array_elements(r->'invalid') x);
    t_name := t_name || text 'C1 import adds e-mail and mobile-only rows; refuses bad e-mail, bad mobile, no contact, non-object';
    t_det := t_det || format('inserted %s updated %s invalid %s', r->>'inserted', r->>'updated', d);
    t_pass := t_pass || (r->>'inserted' = '4' and r->>'updated' = '0' and d = '5:bad_email,6:bad_mobile,7:contact_required,8:not_an_object');

    -- C2 · stored values are normalised
    select id into row_e from public.referral_campus_students where email = 'zzcm-e@example.invalid';
    select id into row_m from public.referral_campus_students where mobile = '6000000912';
    t_name := t_name || text 'C2 e-mail stored lower-case; mobile stored as 10 digits; no row is linked yet';
    t_det := t_det || format('row_e %s row_m %s linked %s', row_e is not null, row_m is not null,
                             (select count(*) from public.referral_campus_students where user_id is not null));
    t_pass := t_pass || (row_e is not null and row_m is not null
                         and not exists (select 1 from public.referral_campus_students where user_id is not null));

    -- C3 · the table itself refuses a row with no contact, and a mobile that is not a 10-digit Indian number
    begin
      insert into public.referral_campus_students (full_name) values ('ZZ none'); d := 'accepted';
    exception when check_violation then d := 'refused';
    end;
    begin
      insert into public.referral_campus_students (mobile) values ('5123456789'); d := d || ' / accepted';
    exception when check_violation then d := d || ' / refused';
    end;
    t_name := t_name || text 'C3 table checks: e-mail or mobile required; mobile must be [6-9] + 9 digits'; t_det := t_det || d;
    t_pass := t_pass || (d = 'refused / refused');

    -- C4 · who is a campus referrer: verified e-mail yes, verified mobile yes, unverified e-mail / mobile no
    t_name := t_name || text 'C4 eligible by VERIFIED e-mail or VERIFIED mobile only';
    t_det := t_det || format('email %s mobile %s mobile_unverified %s email_unverified %s', pg_temp.kind(u_e), pg_temp.kind(u_m), pg_temp.kind(u_mun), pg_temp.kind(u_eun));
    t_pass := t_pass || (pg_temp.kind(u_e) = 'campus' and pg_temp.kind(u_m) = 'campus' and pg_temp.kind(u_mun) is null and pg_temp.kind(u_eun) is null);

    -- C5 · claim links the account once; a repeat is harmless; an unverified account links nothing
    r := pg_temp.call_as(u_m, 'select public.referral_campus_claim()');
    m := pg_temp.call_as(u_m, 'select public.referral_campus_claim()');
    d := pg_temp.call_as(u_mun, 'select public.referral_campus_claim()')::text;
    t_name := t_name || text 'C5 claim links the mobile row to the account; repeat = same; unverified account links nothing';
    t_det := t_det || format('first %s again %s unverified %s row_m.user=%s', r, m, d,
                             (select user_id = u_m from public.referral_campus_students where id = row_m));
    t_pass := t_pass || (r->>'linked' = 'true' and m->>'linked' = 'true' and (d::jsonb)->>'linked' = 'false'
                         and (select user_id = u_m and linked_at is not null from public.referral_campus_students where id = row_m)
                         and (select user_id is null from public.referral_campus_students where mobile = '6000000913'));

    -- C6 · a linked row stays with its account: the student changes number and keeps access; a new account that now
    --      has the old number (verified) does NOT get the row
    update auth.users set phone = '+916000000915' where id = u_m;
    u_y := pg_temp.mk_acct(null, '+916000000912', false, true, null);
    t_name := t_name || text 'C6 linked row: owner keeps access after changing number; a new account with the old number gets nothing';
    t_det := t_det || format('owner %s newcomer %s', pg_temp.kind(u_m), pg_temp.kind(u_y));
    t_pass := t_pass || (pg_temp.kind(u_m) = 'campus' and pg_temp.kind(u_y) is null);

    -- C7 · re-import the same student with a new mobile: updated in place, name kept, link untouched
    r := pg_temp.import_as(adm, jsonb_build_array(jsonb_build_object('email', 'zzcm-e@example.invalid', 'mobile', '6000000916')));
    t_name := t_name || text 'C7 re-import updates the same row (mobile added), keeps the name, inserts nothing';
    t_det := t_det || format('%s | row %s', r, (select format('%s %s %s', mobile, full_name, user_id) from public.referral_campus_students where id = row_e));
    t_pass := t_pass || (r->>'inserted' = '0' and r->>'updated' = '1'
                         and (select mobile = '6000000916' and full_name = 'ZZ Email' and user_id is null from public.referral_campus_students where id = row_e));

    -- C8 · e-mail of one student + mobile of another in one row → refused, nothing changes
    r := pg_temp.import_as(adm, jsonb_build_array(jsonb_build_object('email', 'zzcm-e@example.invalid', 'mobile', '6000000912')));
    t_name := t_name || text 'C8 a row whose e-mail and mobile belong to two different students is refused (conflict)';
    t_det := t_det || r::text;
    t_pass := t_pass || (r->'invalid'->0->>'reason' = 'conflict' and r->>'updated' = '0' and r->>'inserted' = '0'
                         and (select mobile = '6000000916' from public.referral_campus_students where id = row_e));

    -- C9 · one account that matches two rows (e-mail → one, mobile → another) links to ONE row only (e-mail first)
    u_two := pg_temp.mk_acct('zzcm-two@example.invalid', '+916000000917', true, true, null);
    perform pg_temp.import_as(adm, jsonb_build_array(jsonb_build_object('email', 'zzcm-two@example.invalid'), jsonb_build_object('mobile', '6000000917')));
    r := pg_temp.call_as(u_two, 'select public.referral_campus_claim()');
    t_name := t_name || text 'C9 an account matching two rows links to exactly one (the e-mail row)';
    t_det := t_det || format('%s linked_rows %s email_row %s', r, (select count(*) from public.referral_campus_students where user_id = u_two),
                             (select user_id = u_two from public.referral_campus_students where email = 'zzcm-two@example.invalid'));
    t_pass := t_pass || ((select count(*) from public.referral_campus_students where user_id = u_two) = 1
                         and (select user_id = u_two from public.referral_campus_students where email = 'zzcm-two@example.invalid'));

    -- C10 · the referrer name falls back to the campus list for a mobile-only student (no profile name)
    d := public.referral__display_name(u_m);
    t_name := t_name || text 'C10 display name for a linked mobile-only student comes from the campus list';
    t_det := t_det || coalesce(d, 'null');
    t_pass := t_pass || (d = 'ZZ Mobile');

    -- C11 · admin list: mobile and linked are shown; search finds a mobile
    m := pg_temp.call_as(adm, 'select public.referral_admin_campus_list(''{"search":"6000000912"}''::jsonb)');
    t_name := t_name || text 'C11 admin list returns mobile + linked, and search matches the mobile';
    t_det := t_det || m::text;
    t_pass := t_pass || (m->>'total' = '1' and m->'rows'->0->>'mobile' = '6000000912' and m->'rows'->0->>'linked' = 'true');

    -- C12 · removing the student ends access (the link goes with the row)
    m := pg_temp.call_as(adm, format('select public.referral_admin_campus_remove(%L::jsonb)', jsonb_build_object('ids', jsonb_build_array(row_m))::text));
    t_name := t_name || text 'C12 removing a linked student from the list ends their campus access';
    t_det := t_det || format('%s kind_after %s', m, pg_temp.kind(u_m));
    t_pass := t_pass || (m->>'removed' = '1' and pg_temp.kind(u_m) is null);

    -- C13 · deleting an account only clears the link (ON DELETE SET NULL); the student row stays
    perform pg_temp.call_as(u_e, 'select public.referral_campus_claim()');
    d := format('linked_before=%s', coalesce((select user_id = u_e from public.referral_campus_students where id = row_e), false));
    begin
      delete from auth.users where id = u_e;
      d := d || format(' row_kept=%s user_id_null=%s',
                       exists (select 1 from public.referral_campus_students where id = row_e),
                       coalesce((select user_id is null from public.referral_campus_students where id = row_e), false));
    exception when others then d := d || ' delete failed: ' || sqlstate;
    end;
    t_name := t_name || text 'C13 deleting the linked account keeps the student row and clears user_id';
    t_det := t_det || d;
    t_pass := t_pass || (d = 'linked_before=t row_kept=t user_id_null=t');

    -- C14 · access: a non-admin cannot import or list; anon cannot claim
    r := pg_temp.import_as(u_y, jsonb_build_array(jsonb_build_object('email', 'zzcm-hack@example.invalid')));
    m := pg_temp.call_as(u_y, 'select public.referral_admin_campus_list()');
    d := pg_temp.call_as(null, 'select public.referral_campus_claim()', true)::text;
    t_name := t_name || text 'C14 non-admin import/list refused (42501); anon claim refused (42501)';
    t_det := t_det || format('import %s list %s anon_claim %s', r, m, d);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and m->>'sqlstate' = '42501' and (d::jsonb)->>'sqlstate' = '42501'
                         and not exists (select 1 from public.referral_campus_students where email = 'zzcm-hack@example.invalid'));

    -- C15 · a browser cannot read or write the table directly (RLS on, no grants)
    r := pg_temp.call_as(u_y, 'select to_jsonb(count(*)) from public.referral_campus_students');
    m := pg_temp.call_as(u_y, 'with i as (update public.referral_campus_students set user_id = auth.uid() returning 1) select to_jsonb(count(*)) from i');
    t_name := t_name || text 'C15 direct table read / update by a logged-in user is refused (42501)';
    t_det := t_det || format('read %s update %s', r, m);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and m->>'sqlstate' = '42501');

    -- C16 · how the functions are built and granted
    select string_agg(format('%s secdef=%s path=%s anon=%s auth=%s', p.proname, p.prosecdef, p.proconfig,
                             has_function_privilege('anon', p.oid, 'execute'), has_function_privilege('authenticated', p.oid, 'execute')), ' | ' order by p.proname)
      into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('referral__campus_row', 'referral_campus_claim', 'referral__eligibility',
                                                  'referral_admin_campus_import', 'referral_admin_campus_list', 'referral__display_name');
    t_name := t_name || text 'C16 all security definer + empty search_path; private helpers closed; claim/admin for authenticated only';
    t_det := t_det || d;
    t_pass := t_pass || (
      (select bool_and(p.prosecdef and p.proconfig = array['search_path=""'] and not has_function_privilege('anon', p.oid, 'execute'))
         from pg_proc p join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public' and p.proname in ('referral__campus_row', 'referral_campus_claim', 'referral__eligibility',
                                                     'referral_admin_campus_import', 'referral_admin_campus_list', 'referral__display_name'))
      and not has_function_privilege('authenticated', 'public.referral__campus_row(uuid)', 'execute')
      and not has_function_privilege('authenticated', 'public.referral__eligibility(uuid)', 'execute')
      and has_function_privilege('authenticated', 'public.referral_campus_claim()', 'execute')
      and has_function_privilege('authenticated', 'public.referral_admin_campus_import(jsonb)', 'execute'));

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_campus_mobile_tests();
