-- Growth → School Connect · tests for migration 0222 (Listing: VSAT discount-coupon tracking) — STAGING ONLY
--
-- How to run: apply 0222 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names, ZZCPN* coupons, zzcp* UTMs), dated 2093 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
--
-- Live rows (channel "ZZTEST SC 0221"), oldest first:
--   RA  key A, coupon ZZCPN-A          RB  key B, coupon " zzcpn-a " (same coupon, newer → owns nothing)
--   RC  key C, coupon ZZCPN-C          RN  key N, no coupon (like an auto row)
-- Trashed row: RT key T, coupon ZZCPN-T.
-- Students (first touch = profile UTM; order = vsat_payment_orders; paid = vsat_payments):
--   s1  whatsapp · paid order "zzcpn-a"                                → RA
--   s2  whatsapp · paid order "ZZCPN-A " + approved enrolment          → RA (+ enrolment)
--   s3  first touch key A (live row) · paid order ZZCPN-C              → by UTM only, NOT on RC
--   s4  first touch key T (trashed row only) · paid ZZCPN-C, enrolled  → RC (+ enrolment): T is not a live key
--   s5  @vedam.org email · paid ZZCPN-C                                → nowhere (staff)
--   s6  utm_medium "dummy" · paid ZZCPN-C                              → nowhere (dummy)
--   s7  order ZZCPN-C status "created" (not paid)                      → nowhere
--   s8  order ZZCPN-C kind "enrollment" (not the VSAT fee)             → nowhere
--   s9  application_manager.discount_coupon ZZCPN-C, Elevate-paid, no order → nowhere (display-only field)
--   s10 two paid orders: ZZCPN-C (first) then ZZCPN-A                  → RC only (each student once, first order)
--   s11 whatsapp · paid ZZCPN-C, enrolment_stage "initiated"           → RC, not enrolled
--   s12 whatsapp · paid ZZCPN-T                                        → RT in the Trash view
-- Expected Active view: RA 2/1, RB 0/0, RC 3/1 (s4 s10 s11), RN 0/0.  Trash view: RT 1/0.

create or replace function pg_temp.cp_user(p_tag text, p_email text, p_src text, p_med text, p_camp text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST 0221 ' || p_tag)
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  if p_src is not null then
    update public.profiles set utm_source = p_src, utm_medium = p_med, utm_campaign = p_camp, created_at = '2093-03-05 12:00+05:30'
     where id = v;
  end if;
  insert into public.lead_manager (lead_id, registered_name, registered_email, created_at, user_registration_date)
  values (v, 'ZZTEST 0221 ' || p_tag, p_email, '2093-03-05 12:00+05:30', '2093-03-05 12:00+05:30')
  on conflict (lead_id) do nothing;
  return v;
end $$;

create or replace function pg_temp.cp_order(p_uid uuid, p_tag text, p_coupon text, p_status text default 'paid',
                                            p_kind text default 'vsat_fee', p_at timestamptz default '2093-03-10 12:00+05:30')
returns void language sql as $$
  insert into public.vsat_payment_orders (cf_order_id, lead_id, base_amount, discount, discount_coupon, amount, status, kind, created_at)
  values ('ZZ0221-' || p_tag, p_uid, 1000, 500, p_coupon, 500, p_status, p_kind, p_at);
$$;

create or replace function pg_temp.cp_pay(p_uid uuid, p_tag text, p_provider text default 'simulated')
returns void language sql as $$
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_uid, '2093-03-10 12:00+05:30', 'ZZ0221-' || p_tag, p_provider, 'ZZ0221-' || p_tag, 500, 'INR');
$$;

create or replace function pg_temp.cp_app(p_uid uuid, p_tag text, p_stage text, p_coupon text default null)
returns void language plpgsql as $$
begin
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email)
  values ('ZZ0221-' || p_tag, p_uid, 'ZZ0221-' || p_tag, 'ZZTEST 0221 ' || p_tag, 'zztest-0221-' || p_tag || '@example.invalid');
  update public.application_manager set enrollment_stage = p_stage, discount_coupon = p_coupon,
         enrollment_paid_at = case when p_stage = 'approved' then '2093-03-20 12:00+05:30'::timestamptz end
   where application_id = 'ZZ0221-' || p_tag;
end $$;

create or replace function pg_temp.cp_row(p_med text, p_coupon text, p_at timestamptz)
returns uuid language sql as $$
  insert into public.growth_sc_rows (channel, utm_link, live_date, notes, coupon_code, created_at)
  values ('ZZTEST SC 0221', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=' || p_med || '&utm_campaign=zzcpbdm',
          '2093-03-10', 'ZZTEST', p_coupon, p_at)
  returning id;
$$;

create or replace function pg_temp.cp_call(p_uid uuid, p_sql text, p_anon boolean default false)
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
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.cp_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- one value of one Listing row in a growth_sc_list result
create or replace function pg_temp.cp_cell(r jsonb, p_id uuid, p_col text)
returns text language sql immutable as $$
  select e->>p_col from jsonb_array_elements(r->'rows') e where e->>'id' = p_id::text
$$;

create or replace function pg_temp.run_sc_coupon_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; stu uuid; s uuid[] := '{}'; ra uuid; rb uuid; rc uuid; rn uuid; rt uuid; rx uuid;
  r jsonb; q jsonb; ok boolean; n bigint; txt text;
  ka text := 'school connect/zzcp-a/zzcpbdm'; kt text := 'school connect/zzcp-t/zzcpbdm';
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.cp_user('admin', 'zztest-0221-admin@example.invalid', null, null, null);
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    stu := pg_temp.cp_user('student', 'zztest-0221-student@example.invalid', null, null, null);
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZTEST VSAT 0221', '2093-03-01', '2093-03-31');

    ra := pg_temp.cp_row('zzcp-a', 'ZZCPN-A',   '2093-01-01 10:00+00');
    rb := pg_temp.cp_row('zzcp-b', ' zzcpn-a ', '2093-01-02 10:00+00');
    rc := pg_temp.cp_row('zzcp-c', 'ZZCPN-C',   '2093-01-03 10:00+00');
    rn := pg_temp.cp_row('zzcp-n', null,        '2093-01-04 10:00+00');
    rt := pg_temp.cp_row('zzcp-t', 'ZZCPN-T',   '2093-01-05 10:00+00');
    update public.growth_sc_rows set deleted_at = now() where id = rt;

    s := s || pg_temp.cp_user('1',  'zztest-0221-1@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.cp_user('2',  'zztest-0221-2@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.cp_user('3',  'zztest-0221-3@example.invalid',  'school connect', 'zzcp-a', 'zzcpbdm');
    s := s || pg_temp.cp_user('4',  'zztest-0221-4@example.invalid',  'school connect', 'zzcp-t', 'zzcpbdm');
    s := s || pg_temp.cp_user('5',  'zztest-0221-5@vedam.org',        'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.cp_user('6',  'zztest-0221-6@example.invalid',  'whatsapp', 'dummy', 'zzwa');
    s := s || pg_temp.cp_user('7',  'zztest-0221-7@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.cp_user('8',  'zztest-0221-8@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.cp_user('9',  'zztest-0221-9@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.cp_user('10', 'zztest-0221-10@example.invalid', 'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.cp_user('11', 'zztest-0221-11@example.invalid', 'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.cp_user('12', 'zztest-0221-12@example.invalid', 'whatsapp', 'zzgrp', 'zzwa');

    perform pg_temp.cp_order(s[1], '1', 'zzcpn-a');                  perform pg_temp.cp_pay(s[1], '1');
    perform pg_temp.cp_order(s[2], '2', 'ZZCPN-A ');                 perform pg_temp.cp_pay(s[2], '2');
    perform pg_temp.cp_app(s[2], '2', 'approved');
    perform pg_temp.cp_order(s[3], '3', 'ZZCPN-C');                  perform pg_temp.cp_pay(s[3], '3');
    perform pg_temp.cp_order(s[4], '4', 'ZZCPN-C');                  perform pg_temp.cp_pay(s[4], '4');
    perform pg_temp.cp_app(s[4], '4', 'approved');
    perform pg_temp.cp_order(s[5], '5', 'ZZCPN-C');                  perform pg_temp.cp_pay(s[5], '5');
    perform pg_temp.cp_order(s[6], '6', 'ZZCPN-C');                  perform pg_temp.cp_pay(s[6], '6');
    perform pg_temp.cp_order(s[7], '7', 'ZZCPN-C', 'created');
    perform pg_temp.cp_order(s[8], '8', 'ZZCPN-C', 'paid', 'enrollment');
    perform pg_temp.cp_pay(s[9], '9', 'partner');
    perform pg_temp.cp_app(s[9], '9', 'not_initiated', 'ZZCPN-C');
    perform pg_temp.cp_order(s[10], '10a', 'ZZCPN-C', 'paid', 'vsat_fee', '2093-03-08 12:00+05:30');
    perform pg_temp.cp_order(s[10], '10b', 'ZZCPN-A', 'paid', 'vsat_fee', '2093-03-09 12:00+05:30');
    perform pg_temp.cp_pay(s[10], '10');
    perform pg_temp.cp_order(s[11], '11', 'ZZCPN-C');                perform pg_temp.cp_pay(s[11], '11');
    perform pg_temp.cp_app(s[11], '11', 'initiated');
    perform pg_temp.cp_order(s[12], '12', 'ZZCPN-T');                perform pg_temp.cp_pay(s[12], '12');

    -- ════ S. the setup itself is right ════
    ok := (select utm_key from public.growth_sc_rows where id = ra) = ka
      and (select utm_key from public.growth_sc_rows where id = rt) = kt
      and exists (select 1 from public.growth__sc_signups(array[ka]) g where g.user_id = s[3])
      and exists (select 1 from public.growth__sc_signups(array[kt]) g where g.user_id = s[4]);
    t_name := t_name || text 'S row keys and first touches are as planned'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ A. access and function settings ════
    ok := not has_function_privilege('anon', 'public.growth__coupon_sc_counts(boolean)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__coupon_sc_counts(boolean)', 'execute')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name = 'growth__coupon_sc_counts' and grantee = 'PUBLIC');
    t_name := t_name || text 'A growth__coupon_sc_counts: no browser role can call it'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    select count(*) into n from pg_proc p
     where p.oid in ('public.growth__coupon_sc_counts(boolean)'::regprocedure, 'public.growth__sc_save(jsonb)'::regprocedure,
                     'public.growth__sc_obj(uuid)'::regprocedure, 'public.growth_sc_list(jsonb)'::regprocedure,
                     'public.growth_sc_bulk_update(jsonb)'::regprocedure)
       and p.prosecdef and p.proconfig = array['search_path=""'];
    t_name := t_name || text 'A new + changed functions: SECURITY DEFINER, search_path empty'; t_det := t_det || n::text; t_pass := t_pass || (n = 5);
    ok := has_function_privilege('authenticated', 'public.growth_sc_list(jsonb)', 'execute')
      and has_function_privilege('authenticated', 'public.growth_sc_bulk_update(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_sc_list(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_sc_bulk_update(jsonb)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__sc_save(jsonb)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__sc_obj(uuid)', 'execute');
    t_name := t_name || text 'A RPCs authenticated only; private helpers stay private'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    r := pg_temp.cp_call(adm, 'select to_jsonb(count(*)) from public.growth__coupon_sc_counts(false)');
    t_name := t_name || text 'A even an admin cannot call the helper directly (42501)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.cp_call(null, pg_temp.cp_rpc('growth_sc_list', '{}'::jsonb), true);
    q := pg_temp.cp_call(stu, pg_temp.cp_rpc('growth_sc_list', '{}'::jsonb));
    t_name := t_name || text 'A anon gets 42501, a signed-in non-admin gets FORBIDDEN'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and q->>'message' = 'FORBIDDEN');
    ok := exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'growth_sc_rows_coupon'
                   and indexdef ilike '%lower(btrim(coupon_code))%' and indexdef ilike '%where (coupon_code is not null)%');
    t_name := t_name || text 'A case-insensitive coupon index exists'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ B. columns ════
    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_list', '{}'::jsonb));
    txt := (select string_agg(v->>'key' || ':' || (v->>'type') || ':' || (v->>'label'), ',' order by o)
              from jsonb_array_elements(r->'columns') with ordinality x(v, o)
             where v->>'key' in ('coupon_code', 'apps_coupon', 'enr_coupon'));
    t_name := t_name || text 'B the 3 new standard columns, in order, with their labels'; t_det := t_det || coalesce(txt, r::text);
    t_pass := t_pass || (txt = 'coupon_code:text:Coupon Code,apps_coupon:computed:Applications (Coupon),enr_coupon:computed:Enrollments (Coupon)');
    ok := (select bool_and((v->>'standard')::boolean and not (v->>'required')::boolean and not (v->>'hidden')::boolean)
             from jsonb_array_elements(r->'columns') v where v->>'key' in ('coupon_code', 'apps_coupon', 'enr_coupon'));
    t_name := t_name || text 'B they are system columns, not required, shown'; t_det := t_det || coalesce(ok::text, 'missing'); t_pass := t_pass || coalesce(ok, false);

    -- ════ C. counts (Active view) ════
    t_name := t_name || text 'C RA: 2 applications (s1 s2, coupon case/space-insensitive), 1 enrolment (s2)';
    t_det := t_det || (pg_temp.cp_cell(r, ra, 'apps_coupon') || '/' || pg_temp.cp_cell(r, ra, 'enr_coupon'));
    t_pass := t_pass || (pg_temp.cp_cell(r, ra, 'apps_coupon') = '2' and pg_temp.cp_cell(r, ra, 'enr_coupon') = '1');
    t_name := t_name || text 'C RB (same coupon, newer row) owns nothing: 0/0';
    t_det := t_det || (pg_temp.cp_cell(r, rb, 'apps_coupon') || '/' || pg_temp.cp_cell(r, rb, 'enr_coupon'));
    t_pass := t_pass || (pg_temp.cp_cell(r, rb, 'apps_coupon') = '0' and pg_temp.cp_cell(r, rb, 'enr_coupon') = '0');
    t_name := t_name || text 'C RC: 3 applications (s4 s10 s11), 1 enrolment (s4)';
    t_det := t_det || (pg_temp.cp_cell(r, rc, 'apps_coupon') || '/' || pg_temp.cp_cell(r, rc, 'enr_coupon'));
    t_pass := t_pass || (pg_temp.cp_cell(r, rc, 'apps_coupon') = '3' and pg_temp.cp_cell(r, rc, 'enr_coupon') = '1');
    t_name := t_name || text 'C RN (no coupon, like an auto row): coupon empty, 0/0';
    t_det := t_det || (coalesce(pg_temp.cp_cell(r, rn, 'coupon_code'), 'null') || ' ' || pg_temp.cp_cell(r, rn, 'apps_coupon') || '/' || pg_temp.cp_cell(r, rn, 'enr_coupon'));
    t_pass := t_pass || (pg_temp.cp_cell(r, rn, 'coupon_code') is null and pg_temp.cp_cell(r, rn, 'apps_coupon') = '0' and pg_temp.cp_cell(r, rn, 'enr_coupon') = '0');
    t_name := t_name || text 'C the coupon is returned as typed';
    t_det := t_det || (pg_temp.cp_cell(r, ra, 'coupon_code') || ' / ' || pg_temp.cp_cell(r, rb, 'coupon_code'));
    t_pass := t_pass || (pg_temp.cp_cell(r, ra, 'coupon_code') = 'ZZCPN-A' and pg_temp.cp_cell(r, rb, 'coupon_code') = ' zzcpn-a ');
    t_name := t_name || text 'C UTM counts are untouched: s3 still on RA by UTM (payments_all 1)';
    t_det := t_det || pg_temp.cp_cell(r, ra, 'payments_all'); t_pass := t_pass || (pg_temp.cp_cell(r, ra, 'payments_all') = '1');

    -- ════ D. Trash view ════
    q := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_list', '{"view":"trash"}'::jsonb));
    t_name := t_name || text 'D Trash view: RT 1 application (s12), 0 enrolments';
    t_det := t_det || (coalesce(pg_temp.cp_cell(q, rt, 'apps_coupon'), 'missing') || '/' || coalesce(pg_temp.cp_cell(q, rt, 'enr_coupon'), 'missing'));
    t_pass := t_pass || (pg_temp.cp_cell(q, rt, 'apps_coupon') = '1' and pg_temp.cp_cell(q, rt, 'enr_coupon') = '0');

    -- ════ E. ownership and the live-key rule move with the rows ════
    update public.growth_sc_rows set deleted_at = now() where id = ra;
    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_list', '{}'::jsonb));
    t_name := t_name || text 'E RA trashed: RB now owns ZZCPN-A (2/1); s3 key A is no longer live, so RC 4 (s3 by coupon)';
    t_det := t_det || (pg_temp.cp_cell(r, rb, 'apps_coupon') || '/' || pg_temp.cp_cell(r, rb, 'enr_coupon') || ' · RC ' || pg_temp.cp_cell(r, rc, 'apps_coupon'));
    t_pass := t_pass || (pg_temp.cp_cell(r, rb, 'apps_coupon') = '2' and pg_temp.cp_cell(r, rb, 'enr_coupon') = '1' and pg_temp.cp_cell(r, rc, 'apps_coupon') = '4');
    update public.growth_sc_rows set deleted_at = null where id = ra;

    -- ════ F. save, bulk update, import ════
    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object(
           'channel', 'ZZTEST SC 0221', 'utm_link', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzcp-x&utm_campaign=zzcpbdm',
           'live_date', '2093-03-10', 'coupon_code', '  ZZCPN-X  '))));
    rx := (r->>'id')::uuid;
    t_name := t_name || text 'F save: coupon is trimmed and stored'; t_det := t_det || r::text;
    t_pass := t_pass || (rx is not null and (select coupon_code from public.growth_sc_rows where id = rx) = 'ZZCPN-X');
    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object(
           'id', rx, 'channel', 'ZZTEST SC 0221', 'utm_link', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzcp-x&utm_campaign=zzcpbdm',
           'live_date', '2093-03-10', 'coupon_code', '   '))));
    t_name := t_name || text 'F save: a blank coupon clears it (null)'; t_det := t_det || r::text;
    t_pass := t_pass || ((select coupon_code from public.growth_sc_rows where id = rx) is null);
    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object(
           'channel', 'ZZTEST SC 0221', 'utm_link', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzcp-y&utm_campaign=zzcpbdm',
           'live_date', '2093-03-10', 'coupon_code', repeat('Z', 121)))));
    q := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object(
           'channel', 'ZZTEST SC 0221', 'utm_link', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzcp-y&utm_campaign=zzcpbdm',
           'live_date', '2093-03-10', 'coupon_code', jsonb_build_object('x', 1)))));
    t_name := t_name || text 'F save: 121 characters or a non-text coupon is BAD_VALUE (checked in the database)'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'message' = 'BAD_VALUE: coupon_code' and q->>'message' = 'BAD_VALUE: coupon_code');
    ok := (select count(*) from public.growth_sc_rows where utm_link like '%zzcp-y%') = 0;
    t_name := t_name || text 'F a refused save writes nothing'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object(
           'channel', 'ZZTEST SC 0221', 'utm_link', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzcp-z&utm_campaign=zzcpbdm',
           'live_date', '2093-03-10', 'coupon_code', 'X''); drop table public.growth_sc_rows; --'))));
    t_name := t_name || text 'F SQL in a coupon is just text'; t_det := t_det || r::text;
    t_pass := t_pass || ((select coupon_code from public.growth_sc_rows where id = (r->>'id')::uuid) = 'X''); drop table public.growth_sc_rows; --');

    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_bulk_update', jsonb_build_object('ids', jsonb_build_array(rx, rn), 'key', 'coupon_code', 'value', 'ZZCPN-BULK')));
    t_name := t_name || text 'F bulk update can set the coupon'; t_det := t_det || r::text;
    t_pass := t_pass || ((r->>'changed')::int = 2 and (select count(*) from public.growth_sc_rows where id in (rx, rn) and coupon_code = 'ZZCPN-BULK') = 2);
    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_bulk_update', jsonb_build_object('ids', jsonb_build_array(ra), 'key', 'notes', 'value', 'ZZTEST notes')));
    t_name := t_name || text 'F bulk update of another column keeps the coupon'; t_det := t_det || r::text;
    t_pass := t_pass || ((select coupon_code from public.growth_sc_rows where id = ra) = 'ZZCPN-A');
    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_bulk_update', jsonb_build_object('ids', jsonb_build_array(rn), 'key', 'apps_coupon', 'value', '9')));
    t_name := t_name || text 'F bulk update cannot set a worked-out count'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'BAD_VALUE: key');

    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_import', jsonb_build_object('mode', 'upsert', 'rows', jsonb_build_array(
           jsonb_build_object('utm_link', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzcp-c&utm_campaign=zzcpbdm',
                              'live_date', '2093-03-10', 'coupon_code', 'ZZCPN-C2'),
           jsonb_build_object('channel', 'ZZTEST SC 0221', 'utm_link', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzcp-new&utm_campaign=zzcpbdm',
                              'live_date', '2093-03-10', 'coupon_code', 'ZZCPN-NEW')))));
    t_name := t_name || text 'F CSV upsert updates RC coupon and adds a row with its coupon'; t_det := t_det || r::text;
    t_pass := t_pass || ((r->>'updated')::int = 1 and (r->>'added')::int = 1
                         and (select coupon_code from public.growth_sc_rows where id = rc) = 'ZZCPN-C2'
                         and (select channel from public.growth_sc_rows where id = rc) = 'ZZTEST SC 0221'
                         and exists (select 1 from public.growth_sc_rows where utm_link like '%zzcp-new%' and coupon_code = 'ZZCPN-NEW'));
    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_import', jsonb_build_object('mode', 'add', 'rows', jsonb_build_array(
           jsonb_build_object('channel', 'ZZTEST SC 0221', 'utm_link', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzcp-bad&utm_campaign=zzcpbdm',
                              'live_date', '2093-03-10', 'coupon_code', repeat('Z', 121))))));
    t_name := t_name || text 'F CSV with a too-long coupon: IMPORT_FAILED, nothing added'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'IMPORT_FAILED' and not exists (select 1 from public.growth_sc_rows where utm_link like '%zzcp-bad%'));

    -- ════ I. input checks still in force ════
    r := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object(
           'channel', 'ZZTEST SC 0221', 'utm_link', 'https://x.invalid/?utm_source=a', 'live_date', '2093-03-10', 'hack', 1))));
    q := pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_list', '{"view":"active","hack":1}'::jsonb));
    t_name := t_name || text 'I unknown keys are refused (save and list)'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: hack' and q->>'message' = 'UNKNOWN_KEY: hack');

    -- ════ R. reading writes nothing ════
    select count(*) into n from public.vsat_payment_orders where cf_order_id like 'ZZ0221-%';
    perform pg_temp.cp_call(adm, pg_temp.cp_rpc('growth_sc_list', '{}'::jsonb));
    t_name := t_name || text 'R the Listing changes no order data'; t_det := t_det || n::text;
    t_pass := t_pass || (n = 12 and n = (select count(*) from public.vsat_payment_orders where cf_order_id like 'ZZ0221-%'));

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(t_name, t_pass, t_det);
end $$;

select * from pg_temp.run_sc_coupon_tests();
