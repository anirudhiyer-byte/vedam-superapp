-- Growth → School Connect → BDM Coupons · tests for migration 0223 — STAGING ONLY
--
-- How to run: apply 0223 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names, ZZBDM* coupons, "ZZ … BDM" names), dated 2093.
-- It refuses to run unless app_flags.environment = 'staging'.
--
-- Coupons (vsat_coupons), oldest first:
--   ZZBDMA500  "Offline Connect - ZZ Alpha BDM"            ₹500  → BDM "ZZ Alpha BDM"
--   ZZBDMA750  "  offline connect – zz alpha   bdm "        ₹750  → same BDM (case, dash and spaces ignored)
--   ZZBDMB750  "Offline Connect: ZZ Beta BDM"               ₹750  → BDM "ZZ Beta BDM"
--   ZZBDMC750  "Offline Connect"                            ₹750  → BDM "(No name)"
--   ZZBDMG750  "Offline Connect | ZZ Gamma BDM"             ₹750  → BDM "ZZ Gamma BDM", nobody used it
--   ZZNOTBDM   "ZZ influencer"                              ₹500  → not a BDM coupon
--   ZZBDMX750  "Offline Connect - ZZ Other Type BDM", coupon_type 'zzother' → not a VSAT coupon, left out
-- Students (order = vsat_payment_orders; paid = vsat_payments):
--   s1  whatsapp · paid "zzbdma500"                                  → Alpha
--   s2  whatsapp · paid " ZZBDMA750 " at 20:00 UTC + approved         → Alpha, enrolled, paid_on = next day (IST)
--   s3  first touch School Connect UTM · paid ZZBDMB750               → Beta (no "UTM first" rule here)
--   s4  @vedam.org email · paid ZZBDMB750                             → nowhere (staff)
--   s5  utm_medium "dummy" · paid ZZBDMB750                           → nowhere (dummy)
--   s6  order ZZBDMB750 status "created"                              → nowhere (not paid)
--   s7  order ZZBDMB750 kind "enrollment"                             → nowhere (not the VSAT fee)
--   s8  paid order ZZBDMB750 but no vsat_payments row                 → nowhere
--   s9  two paid orders: ZZBDMB750 (first) then ZZBDMA500             → Beta only (each student once)
--   s10 paid ZZNOTBDM                                                 → nowhere
--   s11 paid ZZBDMC750, enrolment_stage "initiated"                   → (No name), not enrolled
--   s12 paid ZZBDMX750 (coupon_type 'zzother')                        → nowhere
-- Expected: Alpha 2 paid / 1 enrolled (A500 1/0, A750 1/1) · Beta 2/0 · (No name) 1/0 · Gamma 0/0.

create or replace function pg_temp.bd_user(p_tag text, p_email text, p_src text, p_med text, p_camp text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST 0223 ' || p_tag)
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  if p_src is not null then
    update public.profiles set utm_source = p_src, utm_medium = p_med, utm_campaign = p_camp, created_at = '2093-03-05 12:00+05:30'
     where id = v;
  end if;
  insert into public.lead_manager (lead_id, registered_name, registered_email, created_at, user_registration_date)
  values (v, 'ZZTEST 0223 ' || p_tag, p_email, '2093-03-05 12:00+05:30', '2093-03-05 12:00+05:30')
  on conflict (lead_id) do nothing;
  return v;
end $$;

create or replace function pg_temp.bd_coupon(p_code text, p_note text, p_amount numeric, p_at timestamptz, p_type text default 'vsat')
returns void language sql as $$
  insert into public.vsat_coupons (code, coupon_type, discount_type, amount, active, note, created_at)
  values (p_code, p_type, 'flat', p_amount, true, p_note, p_at);
$$;

create or replace function pg_temp.bd_order(p_uid uuid, p_tag text, p_coupon text, p_status text default 'paid',
                                            p_kind text default 'vsat_fee', p_at timestamptz default '2093-03-10 12:00+05:30')
returns void language sql as $$
  insert into public.vsat_payment_orders (cf_order_id, lead_id, base_amount, discount, discount_coupon, amount, status, kind, created_at)
  values ('ZZ0223-' || p_tag, p_uid, 1000, 750, p_coupon, 250, p_status, p_kind, p_at);
$$;

create or replace function pg_temp.bd_pay(p_uid uuid, p_tag text)
returns void language sql as $$
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_uid, '2093-03-10 12:00+05:30', 'ZZ0223-' || p_tag, 'simulated', 'ZZ0223-' || p_tag, 250, 'INR');
$$;

create or replace function pg_temp.bd_app(p_uid uuid, p_tag text, p_stage text)
returns void language plpgsql as $$
begin
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email)
  values ('ZZ0223-' || p_tag, p_uid, 'ZZ0223-' || p_tag, 'ZZTEST 0223 ' || p_tag, 'zztest-0223-' || p_tag || '@example.invalid');
  update public.application_manager set enrollment_stage = p_stage,
         enrollment_paid_at = case when p_stage = 'approved' then '2093-03-20 12:00+05:30'::timestamptz end
   where application_id = 'ZZ0223-' || p_tag;
end $$;

create or replace function pg_temp.bd_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.bd_rpc(p jsonb)
returns text language sql as $$ select format('select public.growth_sc_bdm_coupons(%L::jsonb)', p::text) $$;

-- one BDM of a result, by its key
create or replace function pg_temp.bd_bdm(r jsonb, p_key text)
returns jsonb language sql immutable as $$
  select e from jsonb_array_elements(r->'bdms') e where e->>'key' = p_key
$$;

-- one code of a result
create or replace function pg_temp.bd_code(r jsonb, p_code text)
returns jsonb language sql immutable as $$
  select c from jsonb_array_elements(r->'bdms') e, jsonb_array_elements(e->'codes') c where c->>'code' = p_code
$$;

-- the fake students of a result, by the tag in their name
create or replace function pg_temp.bd_stu(r jsonb, p_tag text)
returns jsonb language sql immutable as $$
  select e from jsonb_array_elements(r->'students') e where e->>'full_name' = 'ZZTEST 0223 ' || p_tag
$$;

create or replace function pg_temp.run_sc_bdm_coupon_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; stu uuid; s uuid[] := '{}';
  r jsonb; q jsonb; ok boolean; n bigint; txt text;
  ka text := 'zz alpha bdm'; kb text := 'zz beta bdm'; kn text := '(no name)'; kg text := 'zz gamma bdm';
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    if exists (select 1 from public.vsat_coupons where note ~* '^\s*offline\s*connect\s*$') then
      raise exception 'Refusing to run: staging already has an "Offline Connect" coupon with no name; the (No name) tests would mix with it.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.bd_user('admin', 'zztest-0223-admin@example.invalid', null, null, null);
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    stu := pg_temp.bd_user('student', 'zztest-0223-student@example.invalid', null, null, null);

    perform pg_temp.bd_coupon('ZZBDMA500', 'Offline Connect - ZZ Alpha BDM',       500, '2093-01-01 10:00+00');
    perform pg_temp.bd_coupon('ZZBDMA750', '  offline connect – zz alpha   bdm ',  750, '2093-01-02 10:00+00');
    perform pg_temp.bd_coupon('ZZBDMB750', 'Offline Connect: ZZ Beta BDM',         750, '2093-01-03 10:00+00');
    perform pg_temp.bd_coupon('ZZBDMC750', 'Offline Connect',                      750, '2093-01-04 10:00+00');
    perform pg_temp.bd_coupon('ZZBDMG750', 'Offline Connect | ZZ Gamma BDM',       750, '2093-01-05 10:00+00');
    perform pg_temp.bd_coupon('ZZNOTBDM',  'ZZ influencer',                        500, '2093-01-06 10:00+00');
    perform pg_temp.bd_coupon('ZZBDMX750', 'Offline Connect - ZZ Other Type BDM',  750, '2093-01-07 10:00+00', 'zzother');
    update public.vsat_coupons set used_count = 7 where code = 'ZZBDMA500';

    s := s || pg_temp.bd_user('1',  'zztest-0223-1@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.bd_user('2',  'zztest-0223-2@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.bd_user('3',  'zztest-0223-3@example.invalid',  'school connect', 'zzbd-school', 'zzbd-bdm');
    s := s || pg_temp.bd_user('4',  'zztest-0223-4@vedam.org',        'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.bd_user('5',  'zztest-0223-5@example.invalid',  'whatsapp', 'dummy', 'zzwa');
    s := s || pg_temp.bd_user('6',  'zztest-0223-6@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.bd_user('7',  'zztest-0223-7@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.bd_user('8',  'zztest-0223-8@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.bd_user('9',  'zztest-0223-9@example.invalid',  'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.bd_user('10', 'zztest-0223-10@example.invalid', 'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.bd_user('11', 'zztest-0223-11@example.invalid', 'whatsapp', 'zzgrp', 'zzwa');
    s := s || pg_temp.bd_user('12', 'zztest-0223-12@example.invalid', 'whatsapp', 'zzgrp', 'zzwa');

    perform pg_temp.bd_order(s[1], '1', 'zzbdma500', 'paid', 'vsat_fee', '2093-03-10 13:00+05:30');                 perform pg_temp.bd_pay(s[1], '1');
    perform pg_temp.bd_order(s[2], '2', ' ZZBDMA750 ', 'paid', 'vsat_fee', '2093-03-10 20:00+00');
    perform pg_temp.bd_pay(s[2], '2');                                perform pg_temp.bd_app(s[2], '2', 'approved');
    perform pg_temp.bd_order(s[3], '3', 'ZZBDMB750', 'paid', 'vsat_fee', '2093-03-10 12:00+05:30');                 perform pg_temp.bd_pay(s[3], '3');
    perform pg_temp.bd_order(s[4], '4', 'ZZBDMB750');                 perform pg_temp.bd_pay(s[4], '4');
    perform pg_temp.bd_order(s[5], '5', 'ZZBDMB750');                 perform pg_temp.bd_pay(s[5], '5');
    perform pg_temp.bd_order(s[6], '6', 'ZZBDMB750', 'created');
    perform pg_temp.bd_order(s[7], '7', 'ZZBDMB750', 'paid', 'enrollment');
    perform pg_temp.bd_order(s[8], '8', 'ZZBDMB750');
    perform pg_temp.bd_order(s[9], '9a', 'ZZBDMB750', 'paid', 'vsat_fee', '2093-03-08 12:00+05:30');
    perform pg_temp.bd_order(s[9], '9b', 'ZZBDMA500', 'paid', 'vsat_fee', '2093-03-09 12:00+05:30');
    perform pg_temp.bd_pay(s[9], '9');
    perform pg_temp.bd_order(s[10], '10', 'ZZNOTBDM');                perform pg_temp.bd_pay(s[10], '10');
    perform pg_temp.bd_order(s[11], '11', 'ZZBDMC750', 'paid', 'vsat_fee', '2093-03-10 11:00+05:30');               perform pg_temp.bd_pay(s[11], '11');
    perform pg_temp.bd_app(s[11], '11', 'initiated');
    perform pg_temp.bd_order(s[12], '12', 'ZZBDMX750');               perform pg_temp.bd_pay(s[12], '12');

    -- ════ A. access and function settings ════
    ok := exists (select 1 from pg_proc p where p.oid = 'public.growth_sc_bdm_coupons(jsonb)'::regprocedure
                   and p.prosecdef and p.proconfig = array['search_path=""']);
    t_name := t_name || text 'A SECURITY DEFINER, search_path empty'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    ok := has_function_privilege('authenticated', 'public.growth_sc_bdm_coupons(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_sc_bdm_coupons(jsonb)', 'execute')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name = 'growth_sc_bdm_coupons' and grantee = 'PUBLIC');
    t_name := t_name || text 'A only signed-in users may call it (not anon, not PUBLIC)'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    r := pg_temp.bd_call(null, pg_temp.bd_rpc('{}'::jsonb), true);
    q := pg_temp.bd_call(stu, pg_temp.bd_rpc('{}'::jsonb));
    t_name := t_name || text 'A anon gets 42501, a signed-in non-admin gets FORBIDDEN'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and q->>'message' = 'FORBIDDEN');
    r := pg_temp.bd_call(adm, pg_temp.bd_rpc('{"bdm":"x"}'::jsonb));
    q := pg_temp.bd_call(adm, pg_temp.bd_rpc('[]'::jsonb));
    t_name := t_name || text 'A unknown keys and a non-object request are refused'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: bdm' and q->>'message' = 'BAD_REQUEST');

    r := pg_temp.bd_call(adm, pg_temp.bd_rpc('{}'::jsonb));
    t_name := t_name || text 'A an admin gets bdms[] and students[]'; t_det := t_det || left(r::text, 300);
    t_pass := t_pass || (jsonb_typeof(r->'bdms') = 'array' and jsonb_typeof(r->'students') = 'array');

    -- ════ B. which coupons are BDM coupons, and how they group ════
    txt := (select string_agg(c->>'code', ',' order by c->>'code') from jsonb_array_elements(pg_temp.bd_bdm(r, ka)->'codes') c);
    t_name := t_name || text 'B Alpha: both codes in one BDM (case, dash, spaces ignored)'; t_det := t_det || coalesce(txt, 'missing');
    t_pass := t_pass || (txt = 'ZZBDMA500,ZZBDMA750');
    t_name := t_name || text 'B the BDM name is written as on its oldest code'; t_det := t_det || coalesce(pg_temp.bd_bdm(r, ka)->>'bdm', 'missing');
    t_pass := t_pass || (pg_temp.bd_bdm(r, ka)->>'bdm' = 'ZZ Alpha BDM');
    ok := pg_temp.bd_bdm(r, kb)->>'bdm' = 'ZZ Beta BDM' and pg_temp.bd_bdm(r, kg)->>'bdm' = 'ZZ Gamma BDM';
    t_name := t_name || text 'B ":" and "|" after Offline Connect work too'; t_det := t_det || ok::text; t_pass := t_pass || coalesce(ok, false);
    t_name := t_name || text 'B "Offline Connect" with no name → (No name)';
    t_det := t_det || coalesce(pg_temp.bd_code(r, 'ZZBDMC750')::text, 'missing');
    t_pass := t_pass || (pg_temp.bd_bdm(r, kn)->>'bdm' = '(No name)' and pg_temp.bd_code(r, 'ZZBDMC750') is not null);
    ok := pg_temp.bd_code(r, 'ZZNOTBDM') is null and pg_temp.bd_code(r, 'ZZBDMX750') is null;
    t_name := t_name || text 'B other notes and other coupon types are not BDM coupons'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    q := pg_temp.bd_code(r, 'ZZBDMA750');
    t_name := t_name || text 'B a code carries amount, type, active, used_count'; t_det := t_det || coalesce(q::text, 'missing');
    t_pass := t_pass || ((q->>'amount')::numeric = 750 and q->>'discount_type' = 'flat' and (q->>'active')::boolean and (q->>'used_count')::int = 0);

    -- ════ C. counts ════
    q := pg_temp.bd_bdm(r, ka);
    t_name := t_name || text 'C Alpha: 2 paid (s1 s2), 1 enrolled (s2)'; t_det := t_det || coalesce((q->>'paid') || '/' || (q->>'enrolled'), 'missing');
    t_pass := t_pass || (q->>'paid' = '2' and q->>'enrolled' = '1');
    t_name := t_name || text 'C per code: A500 1/0, A750 1/1';
    t_det := t_det || coalesce((pg_temp.bd_code(r, 'ZZBDMA500')->>'paid') || '/' || (pg_temp.bd_code(r, 'ZZBDMA500')->>'enrolled') || ' ' ||
                               (pg_temp.bd_code(r, 'ZZBDMA750')->>'paid') || '/' || (pg_temp.bd_code(r, 'ZZBDMA750')->>'enrolled'), 'missing');
    t_pass := t_pass || (pg_temp.bd_code(r, 'ZZBDMA500')->>'paid' = '1' and pg_temp.bd_code(r, 'ZZBDMA500')->>'enrolled' = '0'
                         and pg_temp.bd_code(r, 'ZZBDMA750')->>'paid' = '1' and pg_temp.bd_code(r, 'ZZBDMA750')->>'enrolled' = '1');
    q := pg_temp.bd_bdm(r, kb);
    t_name := t_name || text 'C Beta: 2 paid (s3 by School Connect UTM, s9 first order), 0 enrolled — staff, dummy, unpaid, other kind, no vsat_payments left out';
    t_det := t_det || coalesce((q->>'paid') || '/' || (q->>'enrolled'), 'missing');
    t_pass := t_pass || (q->>'paid' = '2' and q->>'enrolled' = '0');
    q := pg_temp.bd_bdm(r, kn);
    t_name := t_name || text 'C (No name): 1 paid (s11), enrolment "initiated" is not enrolled'; t_det := t_det || coalesce((q->>'paid') || '/' || (q->>'enrolled'), 'missing');
    t_pass := t_pass || (q->>'paid' = '1' and q->>'enrolled' = '0');
    q := pg_temp.bd_bdm(r, kg);
    t_name := t_name || text 'C Gamma (nobody used it) is listed with 0/0'; t_det := t_det || coalesce((q->>'paid') || '/' || (q->>'enrolled'), 'missing');
    t_pass := t_pass || (q->>'paid' = '0' and q->>'enrolled' = '0');
    t_name := t_name || text 'C used_count is shown as stored (7), paid is worked out (1)';
    t_det := t_det || coalesce(pg_temp.bd_code(r, 'ZZBDMA500')::text, 'missing');
    t_pass := t_pass || (pg_temp.bd_code(r, 'ZZBDMA500')->>'used_count' = '7' and pg_temp.bd_code(r, 'ZZBDMA500')->>'paid' = '1');

    -- ════ D. order of the BDMs ════
    txt := (select string_agg(e->>'key', ',' order by o) from jsonb_array_elements(r->'bdms') with ordinality x(e, o)
             where e->>'key' in (ka, kb, kn, kg));
    t_name := t_name || text 'D most paid first, then by name'; t_det := t_det || coalesce(txt, 'missing');
    t_pass := t_pass || (txt = ka || ',' || kb || ',' || kn || ',' || kg);

    -- ════ E. the students list ════
    n := (select count(*) from jsonb_array_elements(r->'students') e where e->>'full_name' like 'ZZTEST 0223 %');
    t_name := t_name || text 'E 5 fake students listed (s1 s2 s3 s9 s11), each once'; t_det := t_det || n::text; t_pass := t_pass || (n = 5);
    q := pg_temp.bd_stu(r, '2');
    t_name := t_name || text 'E s2: BDM, coupon as in the catalog, IST paid date, amount, application, enrolled';
    t_det := t_det || coalesce(q::text, 'missing');
    t_pass := t_pass || (q->>'bdm_key' = ka and q->>'bdm' = 'ZZ Alpha BDM' and q->>'coupon' = 'ZZBDMA750'
                         and q->>'paid_on' = '2093-03-11' and (q->>'amount')::numeric = 250
                         and q->>'application_no' = 'ZZ0223-2' and q->>'enrollment_stage' = 'approved' and (q->>'enrolled')::boolean
                         and q->>'email' = 'zztest-0223-2@example.invalid' and q ? 'phone' and q ? 'user_id');
    q := pg_temp.bd_stu(r, '9');
    t_name := t_name || text 'E s9 (two paid orders) is under Beta with ZZBDMB750'; t_det := t_det || coalesce(q::text, 'missing');
    t_pass := t_pass || (q->>'bdm_key' = kb and q->>'coupon' = 'ZZBDMB750');
    ok := pg_temp.bd_stu(r, '4') is null and pg_temp.bd_stu(r, '5') is null and pg_temp.bd_stu(r, '6') is null
      and pg_temp.bd_stu(r, '7') is null and pg_temp.bd_stu(r, '8') is null and pg_temp.bd_stu(r, '10') is null
      and pg_temp.bd_stu(r, '12') is null;
    t_name := t_name || text 'E left-out students are not in the list'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    txt := (select string_agg(replace(e->>'full_name', 'ZZTEST 0223 ', ''), ',' order by o)
              from jsonb_array_elements(r->'students') with ordinality x(e, o) where e->>'full_name' like 'ZZTEST 0223 %');
    t_name := t_name || text 'E newest payment first'; t_det := t_det || coalesce(txt, 'missing');
    t_pass := t_pass || (txt = '2,1,3,11,9');
    n := (select count(*) from jsonb_array_elements(r->'students') e
           where not exists (select 1 from jsonb_array_elements(r->'bdms') b where b->>'key' = e->>'bdm_key'));
    t_name := t_name || text 'E every student belongs to a listed BDM'; t_det := t_det || n::text; t_pass := t_pass || (n = 0);
    n := (select coalesce(sum((b->>'paid')::int), 0) from jsonb_array_elements(r->'bdms') b) - jsonb_array_length(r->'students');
    t_name := t_name || text 'E BDM paid counts add up to the students list'; t_det := t_det || n::text; t_pass := t_pass || (n = 0);

    -- ════ R. reading writes nothing ════
    select count(*) into n from public.vsat_payment_orders where cf_order_id like 'ZZ0223-%';
    txt := (select string_agg(code || ':' || used_count, ',' order by code) from public.vsat_coupons where code like 'ZZBDM%' or code = 'ZZNOTBDM');
    perform pg_temp.bd_call(adm, pg_temp.bd_rpc('{}'::jsonb));
    ok := n = 13 and n = (select count(*) from public.vsat_payment_orders where cf_order_id like 'ZZ0223-%')
      and txt = (select string_agg(code || ':' || used_count, ',' order by code) from public.vsat_coupons where code like 'ZZBDM%' or code = 'ZZNOTBDM');
    t_name := t_name || text 'R the report changes no order or coupon data'; t_det := t_det || (n::text || ' ' || coalesce(txt, '')); t_pass := t_pass || ok;

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(t_name, t_pass, t_det);
end $$;

select * from pg_temp.run_sc_bdm_coupon_tests();
