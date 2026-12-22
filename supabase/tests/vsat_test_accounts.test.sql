-- Tests for migration 0276 (STAGING ONLY): leads in public.vsat_test_accounts are not shown or counted by vsat__grid
-- (VSAT panel lists, counts, facets, explicit selection, Export CSV), and browsers cannot read or write the table.
--
-- How to run: paste into the staging SQL editor (or the Supabase MCP) AFTER 0276 is applied. Returns test | pass | detail.
-- Everything is rolled back at the end. Fake data only (@example.invalid, ZZTEST TAC names).
--
-- Fixtures:  ZZTAC1  normal applicant                         → shown
--            ZZTAC2  applicant whose lead is a test account   → hidden everywhere
--            ZZTAC3  normal applicant, Fee paid stage         → shown

create or replace function pg_temp.mk_user(p_email text) returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data) values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.mk_app(p_id text, p_stage text) returns uuid language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '-' || left(md5(random()::text), 6) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
  values (u, 'ZZTEST TAC ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid') on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied)
  values (p_id, u, p_id, 'ZZTEST TAC ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune');
  insert into public.vsat_pipeline (application_id, attempt_no, stage, status) values (p_id, 1, p_stage, 'active')
  on conflict (application_id) do update set stage = excluded.stage;
  return u;
end $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  set local role authenticated; execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role; perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.rpc(p_fn text, p jsonb) returns text language sql as $$ select format('select to_jsonb(public.%I(%L::jsonb))', p_fn, p::text) $$;
create or replace function pg_temp.q(p jsonb) returns jsonb language sql as $$
  select jsonb_build_object('search', jsonb_build_object('column', '_any', 'values', '["zztest tac"]'::jsonb)) || coalesce(p, '{}'::jsonb) $$;
create or replace function pg_temp.ids(r jsonb) returns text language sql as $$
  select coalesce(string_agg(x->>'application_id', ',' order by x->>'application_id'), '') from jsonb_array_elements(coalesce(r->'rows', '[]'::jsonb)) x $$;

create or replace function pg_temp.run_vsat_0276_tests() returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; u2 uuid; r jsonb; s text; n int;
begin
  begin
    s := pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure);
    t_name := t_name || text '0 0276 is applied (one 0276 line in vsat__grid)'; t_det := t_det || md5(s);
    t_pass := t_pass || ((length(s) - length(replace(s, '/* 0276', ''))) / length('/* 0276') = 1);

    -- A. the table is closed to browsers
    select relrowsecurity into strict r from (select to_jsonb(c.relrowsecurity) relrowsecurity from pg_class c where c.oid = 'public.vsat_test_accounts'::regclass) x;
    t_name := t_name || text 'A1 RLS on, no policies'; select count(*) into n from pg_policies where schemaname = 'public' and tablename = 'vsat_test_accounts';
    t_det := t_det || format('rls=%s policies=%s', r, n); t_pass := t_pass || (r = 'true'::jsonb and n = 0);
    t_name := t_name || text 'A2 anon / authenticated have no table rights';
    t_det := t_det || format('anon=%s auth=%s', has_table_privilege('anon', 'public.vsat_test_accounts', 'select,insert,update,delete'),
                             has_table_privilege('authenticated', 'public.vsat_test_accounts', 'select,insert,update,delete'));
    t_pass := t_pass || (not has_table_privilege('anon', 'public.vsat_test_accounts', 'select,insert,update,delete')
                         and not has_table_privilege('authenticated', 'public.vsat_test_accounts', 'select,insert,update,delete'));
    t_name := t_name || text 'A3 every seeded row is a @vedam.org lead (a real student is never seeded)';
    select count(*) into n from public.vsat_test_accounts t join public.lead_manager lm on lm.lead_id = t.lead_id
     where t.added_by = 'migration:0276' and coalesce(lm.registered_email, '') not ilike '%@vedam.org';
    t_det := t_det || (n || ' non-staff seed rows'); t_pass := t_pass || (n = 0);

    -- fixtures
    adm := pg_temp.mk_user('zz-tac-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    perform pg_temp.mk_app('ZZTAC1', 'applied');
    u2 := pg_temp.mk_app('ZZTAC2', 'application_fee_paid');
    perform pg_temp.mk_app('ZZTAC3', 'application_fee_paid');

    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{}')));
    t_name := t_name || text 'B0 before marking: all three shown'; t_det := t_det || left(pg_temp.ids(r), 120);
    t_pass := t_pass || ((r->>'total')::int = 3);

    insert into public.vsat_test_accounts (lead_id, note, added_by) values (u2, 'zz test', 'zz test');

    -- B. hidden everywhere
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{}')));
    t_name := t_name || text 'B1 list hides the test account'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 160);
    t_pass := t_pass || ((r->>'total')::int = 2 and pg_temp.ids(r) = 'ZZTAC1,ZZTAC3');
    t_name := t_name || text 'B2 stage counts follow (Fee paid 1, not 2)'; t_det := t_det || left((r->'facets'->'stage')::text, 160);
    t_pass := t_pass || ((r->'facets'->'stage'->>'application_fee_paid')::int = 1);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"stages":["application_fee_paid"]}')));
    t_name := t_name || text 'B3 Stage filter Fee paid → only ZZTAC3'; t_det := t_det || left(pg_temp.ids(r), 120);
    t_pass := t_pass || ((r->>'total')::int = 1 and pg_temp.ids(r) = 'ZZTAC3');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', '{"application_ids":["ZZTAC2"]}'));
    t_name := t_name || text 'B4 picking it by id does not bring it back'; t_det := t_det || left(r::text, 120);
    t_pass := t_pass || ((r->>'total')::int = 0);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_export', pg_temp.q('{"purpose":"csv","columns":["registered_name"]}')));
    t_name := t_name || text 'B5 Export CSV leaves it out'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 160);
    t_pass := t_pass || ((r->>'total')::int = 2 and pg_temp.ids(r) = 'ZZTAC1,ZZTAC3');

    -- C. browsers cannot see or change the list
    r := pg_temp.call_as(adm, 'select to_jsonb(count(*)) from public.vsat_test_accounts');
    t_name := t_name || text 'C1 an admin browser session cannot read the table'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(adm, format('with x as (delete from public.vsat_test_accounts where lead_id = %L returning 1) select to_jsonb(count(*)) from x', u2));
    t_name := t_name || text 'C2 …nor delete from it'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');

    -- D. unmarking brings it back
    delete from public.vsat_test_accounts where lead_id = u2;
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{}')));
    t_name := t_name || text 'D1 removed from the list → shown again'; t_det := t_det || left(pg_temp.ids(r), 120);
    t_pass := t_pass || ((r->>'total')::int = 3);

    -- E. bad rows refused
    begin
      insert into public.vsat_test_accounts (lead_id, note, added_by) values (u2, '   ', 'zz');
      t_name := t_name || text 'E1 a blank note is refused'; t_det := t_det || 'inserted'; t_pass := t_pass || false;
    exception when check_violation then
      t_name := t_name || text 'E1 a blank note is refused'; t_det := t_det || sqlerrm; t_pass := t_pass || true;
    end;
    begin
      insert into public.vsat_test_accounts (lead_id, note, added_by) values (gen_random_uuid(), 'zz', 'zz');
      t_name := t_name || text 'E2 an unknown lead is refused'; t_det := t_det || 'inserted'; t_pass := t_pass || false;
    exception when foreign_key_violation then
      t_name := t_name || text 'E2 an unknown lead is refused'; t_det := t_det || sqlerrm; t_pass := t_pass || true;
    end;

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 220) as detail from pg_temp.run_vsat_0276_tests();
