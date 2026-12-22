-- VSAT Applications → "Paid, no application" · tests for migration 0267 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- Nothing is left behind: all test data lives in a block rolled back with a private error code (ZDONE) at the end.
-- Fake data only (@example.invalid, "ZZTEST PNA" names). Every request searches "zztest pna", so real staging rows
-- never count.

create or replace function pg_temp.mk_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- one lead (lead_manager.lead_id is a profile id, so a test user first); p_email null → <name>@example.invalid
create or replace function pg_temp.mk_lead(p_name text, p_campus text, p_mobile text, p_email text default null, p_school text default null)
returns uuid language plpgsql as $$
declare
  e text := coalesce(p_email, 'zztest-pna-' || lower(replace(p_name, ' ', '')) || '@example.invalid');
  u uuid := pg_temp.mk_user(e);
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, registered_mobile, campus_preference,
                                    lead_source, school_name, user_registration_date)
  values (u, 'ZZTEST PNA ' || p_name, e, p_mobile, p_campus, 'schoolconnect', p_school, now())
  on conflict (lead_id) do update set registered_name = excluded.registered_name, registered_email = excluded.registered_email,
    registered_mobile = excluded.registered_mobile, campus_preference = excluded.campus_preference,
    lead_source = excluded.lead_source, school_name = excluded.school_name;
  return u;
end $$;

create or replace function pg_temp.pay(p_lead uuid, p_provider text, p_at timestamptz)
returns void language sql as $$
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount, currency)
  values (p_lead, p_at, 'ZZTEST-PNA-' || p_lead, p_provider, 0, 'INR');
$$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated;
  end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role; perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

create or replace function pg_temp.q(p jsonb)
returns jsonb language sql as $$ select '{"search":"zztest pna"}'::jsonb || coalesce(p, '{}'::jsonb) $$;

-- the names in a result, sorted, without the "ZZTEST PNA " prefix
create or replace function pg_temp.names(r jsonb)
returns text language sql as $$
  select coalesce(string_agg(replace(x->>'name', 'ZZTEST PNA ', ''), ',' order by x->>'name'), '')
    from jsonb_array_elements(coalesce(r->'rows', '[]'::jsonb)) x
$$;

create or replace function pg_temp.run_vsat_paid_no_app_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; adm_pune uuid; adm_all uuid; ivw uuid; usr uuid;
  pune text := 'Ajeenkya DY Patil University — Pune'; ggn text := 'Sushant University — Gurugram';
  l_a uuid; l_b uuid; l_c uuid; l_d uuid; l_e uuid; l_f uuid; l_g uuid; r jsonb; n0 int; n1 int;
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zztest-pna-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    adm_pune := pg_temp.mk_user('zztest-pna-adm-pune@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (adm_pune, 'admissions', 'pune');
    adm_all := pg_temp.mk_user('zztest-pna-adm-all@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (adm_all, 'admissions', null);
    ivw := pg_temp.mk_user('zztest-pna-ivw@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (ivw, 'interviewer', null);
    usr := pg_temp.mk_user('zztest-pna-user@example.invalid');

    -- IN the list:      A Pune / Elevate / 3 days ago      B Gurugram / Cashfree / 1 day ago     C no campus / backfill / now 
    -- NOT in the list:  D paid + has an application        E not paid                            F paid but internal email
    -- G Pune / Elevate, lead_manager has no school: school / BDM / city come from the Elevate prepaid push (not the later one)
    l_a := pg_temp.mk_lead('Alpha', pune, '+91 98765 22201', null, 'Lead School A');
    l_b := pg_temp.mk_lead('Bravo', ggn,  '9876522202');
    l_c := pg_temp.mk_lead('Charlie', null, '9876522203');
    l_d := pg_temp.mk_lead('Delta', pune, '9876522204');
    l_e := pg_temp.mk_lead('Echo',  pune, '9876522205');
    l_f := pg_temp.mk_lead('Foxtrot', pune, '9876522206', 'zztest-pna-fox@vedam.org');
    l_g := pg_temp.mk_lead('Golf', pune, '9876522207');
    perform pg_temp.pay(l_a, 'partner',  now() - interval '3 day');
    perform pg_temp.pay(l_b, 'cashfree', now() - interval '1 day');
    perform pg_temp.pay(l_c, 'backfill', now());
    perform pg_temp.pay(l_d, 'cashfree', now() - interval '2 day');
    perform pg_temp.pay(l_f, 'partner',  now() - interval '2 day');
    perform pg_temp.pay(l_g, 'partner',  now() - interval '5 day');
    insert into public.application_manager (application_id, lead_id, created_at) values ('ZZTEST-PNA-APP-D', l_d, now());
    insert into public.partner_leads (partner, name, phone, status, claimed_by, prepaid, created_at, extra) values
      ('elevate', 'ZZTEST PNA Golf', '9876522207', 'claimed', l_g, true,  now() - interval '9 day',
       '{"school_name":"Prepaid School","bdm":"Bdm One","city":"Indore"}'::jsonb),
      ('elevate', 'ZZTEST PNA Golf', '9876522207', 'superseded', l_g, false, now() - interval '1 day',
       '{"school_name":"Later School","bdm":"Bdm Two","city":"Bhopal"}'::jsonb);

    -- ════ A. access ════
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q(null)), true);
    t_name := t_name || text 'A anon cannot call the list'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(usr, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q(null)));
    t_name := t_name || text 'A a signed-in user with no VSAT role is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(ivw, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q(null)));
    t_name := t_name || text 'A an interviewer is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(adm, 'select to_jsonb(has_function_privilege(''authenticated'', ''public.vsat__paid_no_app(jsonb, integer)'', ''execute''))');
    t_name := t_name || text 'A the private engine is not callable by signed-in users'; t_det := t_det || r::text; t_pass := t_pass || (r = 'false'::jsonb);

    -- ════ B. who is in it ════
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q(null)));
    t_name := t_name || text 'B admin: paid + no application, not internal (A, B, C, G); not D (application), E (unpaid), F (internal)';
    t_det := t_det || (pg_temp.names(r) || ' total ' || coalesce(r->>'total', r::text));
    t_pass := t_pass || (pg_temp.names(r) = 'Alpha,Bravo,Charlie,Golf' and (r->>'total')::int = 4);
    t_name := t_name || text 'B rows are newest payment first (C, B, A, G)';
    t_det := t_det || (select string_agg(replace(x->>'name', 'ZZTEST PNA ', ''), ',') from jsonb_array_elements(r->'rows') x);
    t_pass := t_pass || ((select string_agg(replace(x->>'name', 'ZZTEST PNA ', ''), ',') from jsonb_array_elements(r->'rows') x) = 'Charlie,Bravo,Alpha,Golf');
    t_name := t_name || text 'B campus / via / days are worked out (A: pune, partner, 3 days; C: none, other)';
    t_det := t_det || left((r->'rows')::text, 400);
    t_pass := t_pass || (exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'name' = 'ZZTEST PNA Alpha'
                                  and x->>'campus' = 'pune' and x->>'via' = 'partner' and (x->>'days')::int = 3 and x->>'school' = 'Lead School A')
                     and exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'name' = 'ZZTEST PNA Charlie'
                                  and x->>'campus' = 'none' and x->>'via' = 'other'));
    t_name := t_name || text 'B Elevate details come from the prepaid push, not the later one';
    t_det := t_det || coalesce((select x::text from jsonb_array_elements(r->'rows') x where x->>'name' = 'ZZTEST PNA Golf'), 'no Golf row');
    t_pass := t_pass || exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'name' = 'ZZTEST PNA Golf'
                                  and x->>'school' = 'Prepaid School' and x->>'bdm' = 'Bdm One' and x->>'city' = 'Indore');
    t_name := t_name || text 'B facets: campus and via counts';
    t_det := t_det || (r->'facets')::text;
    t_pass := t_pass || (r->'facets'->'campus' = '{"pune":2,"gurugram":1,"none":1}'::jsonb and r->'facets'->'via' = '{"partner":2,"cashfree":1,"other":1}'::jsonb);
    insert into public.application_manager (application_id, lead_id, created_at) values ('ZZTEST-PNA-APP-B', l_b, now());
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q(null)));
    t_name := t_name || text 'B a student leaves the list as soon as an application exists';
    t_det := t_det || pg_temp.names(r); t_pass := t_pass || (pg_temp.names(r) = 'Alpha,Charlie,Golf');
    delete from public.application_manager where application_id = 'ZZTEST-PNA-APP-B';

    -- ════ C. campus scope ════
    r := pg_temp.call_as(adm_pune, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q(null)));
    t_name := t_name || text 'C Pune admissions: Pune + no campus only (A, C, G), never Gurugram';
    t_det := t_det || pg_temp.names(r); t_pass := t_pass || (pg_temp.names(r) = 'Alpha,Charlie,Golf');
    r := pg_temp.call_as(adm_pune, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q('{"campuses":["gurugram"]}')));
    t_name := t_name || text 'C Pune admissions asking for Gurugram get nothing';
    t_det := t_det || r::text; t_pass := t_pass || ((r->>'total')::int = 0);
    r := pg_temp.call_as(adm_all, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q(null)));
    t_name := t_name || text 'C all-campus admissions see all four';
    t_det := t_det || pg_temp.names(r); t_pass := t_pass || ((r->>'total')::int = 4);

    -- ════ D. filters and search ════
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q('{"campuses":["pune"],"via":["partner"]}')));
    t_name := t_name || text 'D campus pune + via partner = A, G; each dropdown counts without its own filter';
    t_det := t_det || (pg_temp.names(r) || ' ' || (r->'facets')::text);
    t_pass := t_pass || (pg_temp.names(r) = 'Alpha,Golf' and r->'facets'->'campus' = '{"pune":2}'::jsonb
                         and r->'facets'->'via' = '{"partner":2}'::jsonb);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"search":"zztest pna bravo"}'));
    t_name := t_name || text 'D search by name'; t_det := t_det || pg_temp.names(r); t_pass := t_pass || (pg_temp.names(r) = 'Bravo');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"search":"+91 98765-22201"}'));
    t_name := t_name || text 'D search by mobile (+91 and spaces ignored)'; t_det := t_det || pg_temp.names(r); t_pass := t_pass || (pg_temp.names(r) = 'Alpha');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"search":"charlie@example"}'));
    t_name := t_name || text 'D search by email'; t_det := t_det || pg_temp.names(r); t_pass := t_pass || (pg_temp.names(r) = 'Charlie');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"search":"zz%test"}'));
    t_name := t_name || text 'D % in the search is a plain character, not a wildcard'; t_det := t_det || r::text; t_pass := t_pass || ((r->>'total')::int = 0);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q('{"limit":1,"offset":1}')));
    t_name := t_name || text 'D paging: limit 1 offset 1 = the second newest (B), total still 4';
    t_det := t_det || (pg_temp.names(r) || ' ' || coalesce(r->>'total', '')); t_pass := t_pass || (pg_temp.names(r) = 'Bravo' and (r->>'total')::int = 4);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', pg_temp.q('{"limit":100000}')));
    t_name := t_name || text 'D limit is capped at 200'; t_det := t_det || coalesce(r->>'limit', r::text); t_pass := t_pass || ((r->>'limit')::int = 200);

    -- ════ E. bad input is refused ════
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"stage":"x"}'));
    t_name := t_name || text 'E an unknown key is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' like 'UNKNOWN_KEY%');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"campuses":["delhi"]}'));
    t_name := t_name || text 'E an unknown campus is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: campuses');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"via":["bank"]}'));
    t_name := t_name || text 'E an unknown "paid via" is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: via');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"campuses":"pune"}'));
    t_name := t_name || text 'E campuses must be a list'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: campuses');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"search":"a"}'));
    t_name := t_name || text 'E a 1-character search is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: search');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', jsonb_build_object('search', repeat('x', 101))));
    t_name := t_name || text 'E a 101-character search is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: search');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"search":12345}'));
    t_name := t_name || text 'E search must be text'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: search');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_list', '{"limit":"all"}'));
    t_name := t_name || text 'E limit must be a number'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: limit');

    -- ════ F. export ════
    select count(*) into n0 from public.vsat_grid_audit where user_id = adm;
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_paid_no_app_export', pg_temp.q('{"limit":1}')));
    select count(*) into n1 from public.vsat_grid_audit where user_id = adm and filters->>'view' = 'paid_no_application' and row_count = 4;
    t_name := t_name || text 'F export: the whole filtered set (limit ignored) and one audit row';
    t_det := t_det || ('total ' || coalesce(r->>'total', r::text) || ', audit +' || (n1 - n0));
    t_pass := t_pass || ((r->>'total')::int = 4 and jsonb_array_length(r->'rows') = 4 and n1 - n0 = 1);
    r := pg_temp.call_as(ivw, pg_temp.rpc('vsat_paid_no_app_export', pg_temp.q(null)));
    t_name := t_name || text 'F export is refused for an interviewer'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_paid_no_app_export', pg_temp.q(null)), true);
    t_name := t_name || text 'F export is refused for anon'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(adm, 'select public.vsat_paid_no_app_export(''[]''::jsonb)');
    t_name := t_name || text 'F export refuses a request that is not an object'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_REQUEST');

    raise exception 'ZDONE';
  exception when others then
    if sqlerrm <> 'ZDONE' then
      return query select 'FIXTURE/RUN ERROR'::text, false, sqlerrm; return;
    end if;
  end;

  for i in 1 .. array_length(t_name, 1) loop
    test := t_name[i]; pass := t_pass[i]; detail := t_det[i]; return next;
  end loop;
end $$;

select * from pg_temp.run_vsat_paid_no_app_tests();
