-- Growth → School Connect → Listing: the BDM's coupon on each row · tests for migration 0224 — STAGING ONLY
--
-- How to run: apply 0224 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names, ZZLB* coupons, zzlb-* schools), dated 2093.
-- It refuses to run unless app_flags.environment = 'staging'.
--
-- Coupons (Exam Center → Coupons, vsat_coupons):
--   ZZLBA500  "Offline Connect - ZZ Alpha Rao"       ₹500 ┐ BDM "zz alpha rao"
--   ZZLBA750  "  offline connect – zz  alpha rao "   ₹750 ┘ (case, dash and spaces ignored)
--   ZZLBY750  "Offline Connect: Zzyogi Kumar"        ₹750   BDM "zzyogi kumar" (campaign "zzyogi" = first name)
--   ZZLBD1    "Offline Connect - Zzdup One"          ₹500 ┐ two BDMs with first name "zzdup":
--   ZZLBD2    "Offline Connect - Zzdup Two"          ₹500 ┘ campaign "zzdup" matches neither
--   ZZLBN500  "ZZ influencer"                        ₹500   not a BDM coupon
--   ZZLBX750  "Offline Connect - ZZ Alpha Rao", coupon_type 'zzother' → not a VSAT coupon
-- Listing rows (UTM: school connect / <school> / <BDM>), VSAT campaign ZZ 2093-03:
--   RA   zzlb-school-a  / zz-alpha-rao  live 2093-03-10
--   RAO  zzlb-school-a  / zz-alpha-rao  live 2093-01-05 (same UTM, older, outside the campaign)
--   RA2  zzlb-school-a2 / zz-alpha-rao
--   RY   zzlb-school-y  / zzyogi
--   RD   zzlb-school-d  / zzdup
--   RX   zzlb-school-x  / zz-nobody     (BDM has no coupon)
--   RT   zzlb-school-t  / zz-alpha-rao  typed coupon ZZLBTYPED → 0222's rule, no auto coupon
--   RTR  zzlb-school-tr / zz-alpha-rao  in the trash
-- Students (push = Elevate partner_leads claimed by the student; paid = order 'paid' + vsat_payments):
--   s1  push school-a · paid ZZLBA500                                 → RA (its campaign holds the paid day, not RAO)
--   s2  own sign-up UTM school-a (no push) · paid " zzlba750 " + approved → RA, enrolled
--   s3  push school-a2 · paid ZZLBA500                                → RA2
--   s4  push school-a · paid ZZLBY750 (another BDM's coupon)          → nowhere
--   s5  whatsapp, no push · paid ZZLBA500                             → nowhere (no school known)
--   s6  push school-y · paid ZZLBY750                                 → RY
--   s7  push school-d · paid ZZLBD1                                   → nowhere (RD has no BDM match)
--   s8  @vedam.org email · push school-a · paid ZZLBA500              → nowhere (staff)
--   s9  push school-a · paid order ZZLBA500, no vsat_payments row     → nowhere
--   s10 push school-a · paid ZZLBN500                                 → nowhere (not a BDM coupon)
--   s11 pushes school-a2 (first) then school-a · paid ZZLBA500        → RA2 (first push)
--   s12 push school-tr · paid ZZLBA750                                → RTR in the Trash view
--   s13 push school-t · paid ZZLBA500                                 → nowhere (RT has a typed coupon)
--   s14 push school-a · order ZZLBA500 status 'created'               → nowhere (not paid)
--   s15 push school-a · paid ZZLBX750 (coupon_type 'zzother')         → nowhere
--   s16 push school-a2 · paid ZZLBA500 then ZZLBA750 (two orders)     → RA2 once
-- Expected Active: RA 2/1, RAO 0/0, RA2 3/0, RY 1/0, RD 0/0 (no code), RX 0/0 (no code), RT 0/0 (typed). Trash: RTR 1/0.

create or replace function pg_temp.lb_user(p_tag text, p_email text, p_src text default null, p_med text default null, p_camp text default null)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST 0224 ' || p_tag)
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  if p_src is not null then
    update public.profiles set utm_source = p_src, utm_medium = p_med, utm_campaign = p_camp, created_at = '2093-03-05 12:00+05:30'
     where id = v;
  end if;
  insert into public.lead_manager (lead_id, registered_name, registered_email, created_at, user_registration_date)
  values (v, 'ZZTEST 0224 ' || p_tag, p_email, '2093-03-05 12:00+05:30', '2093-03-05 12:00+05:30')
  on conflict (lead_id) do nothing;
  return v;
end $$;

create or replace function pg_temp.lb_push(p_uid uuid, p_n int, p_school text, p_bdm text, p_at timestamptz default '2093-03-04 12:00+05:30')
returns void language sql as $$
  insert into public.partner_leads (partner, name, phone, utm_source, utm_medium, utm_campaign, created_at, claimed_by)
  values ('zztest-lb', 'ZZTEST LB ' || p_n, '90000924' || lpad(p_n::text, 2, '0'), 'school connect', p_school, p_bdm, p_at, p_uid);
$$;

create or replace function pg_temp.lb_coupon(p_code text, p_note text, p_amount numeric, p_type text default 'vsat')
returns void language sql as $$
  insert into public.vsat_coupons (code, coupon_type, discount_type, amount, active, note, created_at)
  values (p_code, p_type, 'flat', p_amount, true, p_note, '2093-01-01 10:00+05:30');
$$;

create or replace function pg_temp.lb_row(p_school text, p_bdm text, p_live date, p_at timestamptz, p_coupon text default null)
returns uuid language sql as $$
  insert into public.growth_sc_rows (channel, utm_link, live_date, notes, coupon_code, created_at)
  values ('ZZTEST SC 0224', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=' || p_school || '&utm_campaign=' || p_bdm,
          p_live, 'ZZTEST', p_coupon, p_at)
  returning id;
$$;

create or replace function pg_temp.lb_order(p_uid uuid, p_tag text, p_coupon text, p_status text default 'paid',
                                            p_at timestamptz default '2093-03-10 12:00+05:30')
returns void language sql as $$
  insert into public.vsat_payment_orders (cf_order_id, lead_id, base_amount, discount, discount_coupon, amount, status, kind, created_at)
  values ('ZZ0224-' || p_tag, p_uid, 1000, 500, p_coupon, 500, p_status, 'vsat_fee', p_at);
$$;

create or replace function pg_temp.lb_pay(p_uid uuid, p_tag text)
returns void language sql as $$
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_uid, '2093-03-10 12:00+05:30', 'ZZ0224-' || p_tag, 'simulated', 'ZZ0224-' || p_tag, 500, 'INR');
$$;

create or replace function pg_temp.lb_app(p_uid uuid, p_tag text, p_stage text)
returns void language plpgsql as $$
begin
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email)
  values ('ZZ0224-' || p_tag, p_uid, 'ZZ0224-' || p_tag, 'ZZTEST 0224 ' || p_tag, 'zztest-0224-' || p_tag || '@example.invalid');
  update public.application_manager set enrollment_stage = p_stage,
         enrollment_paid_at = case when p_stage = 'approved' then '2093-03-20 12:00+05:30'::timestamptz end
   where application_id = 'ZZ0224-' || p_tag;
end $$;

create or replace function pg_temp.lb_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

-- a row of a growth_sc_list result as "coupon_code|coupon_auto|apps/enr"
create or replace function pg_temp.lb_got(r jsonb, p_id uuid)
returns text language sql immutable as $$
  select coalesce(e->>'coupon_code', '-') || '|' || coalesce(e->>'coupon_auto', '-') || '|' || (e->>'apps_coupon') || '/' || (e->>'enr_coupon')
    from jsonb_array_elements(r->'rows') e where e->>'id' = p_id::text
$$;

create or replace function pg_temp.run_sc_listing_bdm_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; stu uuid; s uuid[] := '{}'; i int;
  ra uuid; rao uuid; ra2 uuid; ry uuid; rd uuid; rx uuid; rt uuid; rtr uuid;
  r jsonb; q jsonb; ok boolean; n bigint; txt text;
  ka text := 'school connect/zzlb-school-a/zz-alpha-rao';
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.lb_user('admin', 'zztest-0224-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    stu := pg_temp.lb_user('student', 'zztest-0224-student@example.invalid');
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZTEST VSAT 0224', '2093-03-01', '2093-03-31');

    perform pg_temp.lb_coupon('ZZLBA500', 'Offline Connect - ZZ Alpha Rao', 500);
    perform pg_temp.lb_coupon('ZZLBA750', '  offline connect – zz  alpha rao ', 750);
    perform pg_temp.lb_coupon('ZZLBY750', 'Offline Connect: Zzyogi Kumar', 750);
    perform pg_temp.lb_coupon('ZZLBD1', 'Offline Connect - Zzdup One', 500);
    perform pg_temp.lb_coupon('ZZLBD2', 'Offline Connect - Zzdup Two', 500);
    perform pg_temp.lb_coupon('ZZLBN500', 'ZZ influencer', 500);
    perform pg_temp.lb_coupon('ZZLBX750', 'Offline Connect - ZZ Alpha Rao', 750, 'zzother');

    rao := pg_temp.lb_row('zzlb-school-a',  'zz-alpha-rao', '2093-01-05', '2093-01-05 10:00+00');
    ra  := pg_temp.lb_row('zzlb-school-a',  'zz-alpha-rao', '2093-03-10', '2093-03-01 10:00+00');
    ra2 := pg_temp.lb_row('zzlb-school-a2', 'zz-alpha-rao', '2093-03-10', '2093-03-01 11:00+00');
    ry  := pg_temp.lb_row('zzlb-school-y',  'zzyogi',       '2093-03-10', '2093-03-01 12:00+00');
    rd  := pg_temp.lb_row('zzlb-school-d',  'zzdup',        '2093-03-10', '2093-03-01 13:00+00');
    rx  := pg_temp.lb_row('zzlb-school-x',  'zz-nobody',    '2093-03-10', '2093-03-01 14:00+00');
    rt  := pg_temp.lb_row('zzlb-school-t',  'zz-alpha-rao', '2093-03-10', '2093-03-01 15:00+00', 'ZZLBTYPED');
    rtr := pg_temp.lb_row('zzlb-school-tr', 'zz-alpha-rao', '2093-03-10', '2093-03-01 16:00+00');
    update public.growth_sc_rows set deleted_at = now() where id = rtr;

    for i in 1..16 loop
      s := s || case i
        when 2 then pg_temp.lb_user(i::text, 'zztest-0224-' || i || '@example.invalid', 'school connect', 'zzlb-school-a', 'zz-alpha-rao')
        when 5 then pg_temp.lb_user(i::text, 'zztest-0224-' || i || '@example.invalid', 'whatsapp', 'zz', 'zz')
        when 8 then pg_temp.lb_user(i::text, 'zztest-0224-' || i || '@vedam.org')
        else pg_temp.lb_user(i::text, 'zztest-0224-' || i || '@example.invalid') end;
    end loop;
    perform pg_temp.lb_push(s[1], 1, 'zzlb-school-a', 'zz-alpha-rao');
    perform pg_temp.lb_push(s[3], 3, 'zzlb-school-a2', 'zz-alpha-rao');
    perform pg_temp.lb_push(s[4], 4, 'zzlb-school-a', 'zz-alpha-rao');
    perform pg_temp.lb_push(s[6], 6, 'zzlb-school-y', 'zzyogi');
    perform pg_temp.lb_push(s[7], 7, 'zzlb-school-d', 'zzdup');
    perform pg_temp.lb_push(s[8], 8, 'zzlb-school-a', 'zz-alpha-rao');
    perform pg_temp.lb_push(s[9], 9, 'zzlb-school-a', 'zz-alpha-rao');
    perform pg_temp.lb_push(s[10], 10, 'zzlb-school-a', 'zz-alpha-rao');
    perform pg_temp.lb_push(s[11], 11, 'zzlb-school-a2', 'zz-alpha-rao', '2093-03-02 12:00+05:30');
    perform pg_temp.lb_push(s[11], 21, 'zzlb-school-a', 'zz-alpha-rao', '2093-03-03 12:00+05:30');
    perform pg_temp.lb_push(s[12], 12, 'zzlb-school-tr', 'zz-alpha-rao');
    perform pg_temp.lb_push(s[13], 13, 'zzlb-school-t', 'zz-alpha-rao');
    perform pg_temp.lb_push(s[14], 14, 'zzlb-school-a', 'zz-alpha-rao');
    perform pg_temp.lb_push(s[15], 15, 'zzlb-school-a', 'zz-alpha-rao');
    perform pg_temp.lb_push(s[16], 16, 'zzlb-school-a2', 'zz-alpha-rao');

    perform pg_temp.lb_order(s[1], '1', 'ZZLBA500', 'paid', '2093-03-10 11:00+05:30');  perform pg_temp.lb_pay(s[1], '1');
    perform pg_temp.lb_order(s[2], '2', ' zzlba750 ', 'paid', '2093-03-10 12:00+05:30'); perform pg_temp.lb_pay(s[2], '2');
    perform pg_temp.lb_app(s[2], '2', 'approved');
    perform pg_temp.lb_order(s[3], '3', 'ZZLBA500', 'paid', '2093-03-10 13:00+05:30');  perform pg_temp.lb_pay(s[3], '3');
    perform pg_temp.lb_order(s[4], '4', 'ZZLBY750');   perform pg_temp.lb_pay(s[4], '4');
    perform pg_temp.lb_order(s[5], '5', 'ZZLBA500');   perform pg_temp.lb_pay(s[5], '5');
    perform pg_temp.lb_order(s[6], '6', 'ZZLBY750');   perform pg_temp.lb_pay(s[6], '6');
    perform pg_temp.lb_order(s[7], '7', 'ZZLBD1');     perform pg_temp.lb_pay(s[7], '7');
    perform pg_temp.lb_order(s[8], '8', 'ZZLBA500');   perform pg_temp.lb_pay(s[8], '8');
    perform pg_temp.lb_order(s[9], '9', 'ZZLBA500');
    perform pg_temp.lb_order(s[10], '10', 'ZZLBN500'); perform pg_temp.lb_pay(s[10], '10');
    perform pg_temp.lb_order(s[11], '11', 'ZZLBA500'); perform pg_temp.lb_pay(s[11], '11');
    perform pg_temp.lb_order(s[12], '12', 'ZZLBA750'); perform pg_temp.lb_pay(s[12], '12');
    perform pg_temp.lb_order(s[13], '13', 'ZZLBA500'); perform pg_temp.lb_pay(s[13], '13');
    perform pg_temp.lb_order(s[14], '14', 'ZZLBA500', 'created');
    perform pg_temp.lb_order(s[15], '15', 'ZZLBX750'); perform pg_temp.lb_pay(s[15], '15');
    perform pg_temp.lb_order(s[16], '16a', 'ZZLBA500', 'paid', '2093-03-10 09:00+05:30');
    perform pg_temp.lb_order(s[16], '16b', 'ZZLBA750', 'paid', '2093-03-11 09:00+05:30'); perform pg_temp.lb_pay(s[16], '16');

    -- ════ S. the setup itself is right ════
    ok := (select utm_key from public.growth_sc_rows where id = ra) = ka
      and (select utm_key from public.growth_sc_rows where id = rao) = ka
      and (select utm_key from public.growth_sc_rows where id = ry) = 'school connect/zzlb-school-y/zzyogi'
      and exists (select 1 from public.growth__sc_signups(array[ka]) g where g.user_id = s[2]);
    t_name := t_name || text 'S row keys and s2 sign-up UTM are as planned'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ A. security ════
    ok := not has_function_privilege('anon', 'public.growth__coupon_sc_auto(boolean)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__coupon_sc_auto(boolean)', 'execute')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name = 'growth__coupon_sc_auto' and grantee = 'PUBLIC');
    t_name := t_name || text 'A growth__coupon_sc_auto: no browser role can call it'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    select count(*) into n from pg_proc p
     where p.oid in ('public.growth__coupon_sc_auto(boolean)'::regprocedure, 'public.growth_sc_list(jsonb)'::regprocedure)
       and p.prosecdef and p.proconfig = array['search_path=""'];
    t_name := t_name || text 'A new + changed functions: SECURITY DEFINER, search_path empty'; t_det := t_det || n::text; t_pass := t_pass || (n = 2);
    ok := has_function_privilege('authenticated', 'public.growth_sc_list(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_sc_list(jsonb)', 'execute');
    t_name := t_name || text 'A growth_sc_list: authenticated only'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    r := pg_temp.lb_call(adm, 'select to_jsonb(count(*)) from public.growth__coupon_sc_auto(false)');
    t_name := t_name || text 'A even an admin cannot call the helper directly (42501)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.lb_call(null, 'select public.growth_sc_list(''{}''::jsonb)', true);
    q := pg_temp.lb_call(stu, 'select public.growth_sc_list(''{}''::jsonb)');
    t_name := t_name || text 'A anon gets 42501, a signed-in non-admin gets FORBIDDEN'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and q->>'message' like '%FORBIDDEN%');
    ok := to_regprocedure('public.growth_sc_bdm_coupons(jsonb)') is null;
    t_name := t_name || text 'A the BDM Coupons page function (0223) is gone'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ B. Active view ════
    r := pg_temp.lb_call(adm, 'select public.growth_sc_list(''{}''::jsonb)');
    txt := pg_temp.lb_got(r, ra);
    t_name := t_name || text 'B RA: both Alpha codes, 2 paid (s1 by push, s2 by own sign-up UTM), 1 enrolled (s2)'; t_det := t_det || coalesce(txt, r::text);
    t_pass := t_pass || (txt = '-|ZZLBA500, ZZLBA750|2/1');
    txt := pg_temp.lb_got(r, rao);
    t_name := t_name || text 'B RAO (same UTM, older, outside the campaign): codes shown, 0/0 (RA holds the paid day)'; t_det := t_det || coalesce(txt, 'missing');
    t_pass := t_pass || (txt = '-|ZZLBA500, ZZLBA750|0/0');
    txt := pg_temp.lb_got(r, ra2);
    t_name := t_name || text 'B RA2: 3 paid (s3, s11 by first push, s16 once), 0 enrolled'; t_det := t_det || coalesce(txt, 'missing');
    t_pass := t_pass || (txt = '-|ZZLBA500, ZZLBA750|3/0');
    txt := pg_temp.lb_got(r, ry);
    t_name := t_name || text 'B RY: campaign "zzyogi" = the only BDM with that first name, 1 paid (s6)'; t_det := t_det || coalesce(txt, 'missing');
    t_pass := t_pass || (txt = '-|ZZLBY750|1/0');
    txt := pg_temp.lb_got(r, rd);
    t_name := t_name || text 'B RD: two BDMs share the first name "zzdup" → no code, 0/0 (no guessing)'; t_det := t_det || coalesce(txt, 'missing');
    t_pass := t_pass || (txt = '-|-|0/0');
    txt := pg_temp.lb_got(r, rx);
    t_name := t_name || text 'B RX: BDM with no coupon → no code, 0/0'; t_det := t_det || coalesce(txt, 'missing');
    t_pass := t_pass || (txt = '-|-|0/0');
    txt := pg_temp.lb_got(r, rt);
    t_name := t_name || text 'B RT: typed coupon wins, no auto code, 0222 counts (0/0)'; t_det := t_det || coalesce(txt, 'missing');
    t_pass := t_pass || (txt = 'ZZLBTYPED|-|0/0');
    n := (select coalesce(sum((e->>'apps_coupon')::int), 0) from jsonb_array_elements(r->'rows') e
           where e->>'id' in (ra::text, rao::text, ra2::text, ry::text, rd::text, rx::text, rt::text));
    t_name := t_name || text 'B left out: other BDM coupon, no school, staff, unpaid, no payment, not BDM, other type, typed row'; t_det := t_det || n::text;
    t_pass := t_pass || (n = 6);
    ok := pg_temp.lb_got(r, rtr) is null;
    t_name := t_name || text 'B the trashed row is not in the Active view'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ C. Trash view ════
    r := pg_temp.lb_call(adm, 'select public.growth_sc_list(''{"view":"trash"}''::jsonb)');
    txt := pg_temp.lb_got(r, rtr);
    t_name := t_name || text 'C Trash view: RTR 1 paid (s12), 0 enrolled'; t_det := t_det || coalesce(txt, 'missing');
    t_pass := t_pass || (txt = '-|ZZLBA500, ZZLBA750|1/0');

    -- ════ D. other values of the list are untouched ════
    r := pg_temp.lb_call(adm, 'select public.growth_sc_list(''{}''::jsonb)');
    ok := (select (e->>'payments_all')::int from jsonb_array_elements(r->'rows') e where e->>'id' = ra::text) = 1
      and r ? 'columns' and r ? 'counts';
    t_name := t_name || text 'D UTM counts still work: RA payments_all 1 (s2 by own UTM)'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ R. reading writes nothing ════
    select count(*) into n from public.vsat_payment_orders where cf_order_id like 'ZZ0224-%';
    txt := (select string_agg(code || ':' || used_count, ',' order by code) from public.vsat_coupons where code like 'ZZLB%');
    perform pg_temp.lb_call(adm, 'select public.growth_sc_list(''{}''::jsonb)');
    ok := n = 17 and n = (select count(*) from public.vsat_payment_orders where cf_order_id like 'ZZ0224-%')
      and txt = (select string_agg(code || ':' || used_count, ',' order by code) from public.vsat_coupons where code like 'ZZLB%');
    t_name := t_name || text 'R the Listing changes no order or coupon data'; t_det := t_det || (n::text || ' ' || coalesce(txt, '')); t_pass := t_pass || ok;

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(t_name, t_pass, t_det);
end $$;

select * from pg_temp.run_sc_listing_bdm_tests();
