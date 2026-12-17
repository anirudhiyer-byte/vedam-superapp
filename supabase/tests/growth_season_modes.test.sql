-- Growth → Season Dashboard · Online vs Offline · tests for migration 0226 — STAGING ONLY
--
-- How to run: apply 0226 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names, zzsm* UTMs), dated 2095 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
-- Every count is checked as a difference from a baseline taken before the fake rows are made.
-- A result is written "influencer/paid_ads/vedantu/other_products/organic|school_connect/education_fair/consultant/other_offline".
--
-- Updated for 0254 (owner approved, 17 Dec 2026): 9 buckets — vedantu (Online) after paid_ads. No fake student here is
-- Telegram / Vedantu, so its count is always 0; the rule under test is unchanged. Telegram / Vedantu: growth_season_modes_vedantu.test.sql
--
-- Fake students (window = March 2095). "src" is the lead's utm_source.
--   L1  src paid, paid                                   → paid_ads (leads, paid)
--   L2  Code_Sprint · L3 PYQs · L4 CollegePredictor · L5 bootcamp → other_products
--   L6  whatsapp · L7 no source                          → organic
--   L8  School Connect                                   → school_connect
--   L9  schoolconnect, Elevate payment                   → school_connect (by source, not by proof)
--   L10 education_fair                                   → education_fair
--   L11 Consultant, paid with a BDM coupon               → consultant (an offline source wins over the coupon)
--   L12 vsatoffline                                      → other_offline
--   L13 src paid, paid with a BDM coupon, enrolled       → school_connect by proof (leads, paid, enrolled)
--   L14 whatsapp, Elevate payment, pushed from education_fair → education_fair by proof
--   L15 whatsapp, Elevate payment, pushed from school connect → school_connect by proof
--   L16 UTM = the link of a live Influencer post         → influencer
--   L17 UTM = the link of a live Ads row                 → paid_ads
--   L18 UTM = the link of an Influencer post in the Trash → organic
--   L19 whatsapp, BDM coupon order that was never paid   → organic
--   L20 whatsapp, paid with a coupon that is not a BDM coupon → organic (leads, paid)
--   L21 staff (@vedam.org), src paid                     → not a lead
--   L22 registered in February, src paid, paid in March  → not a March lead; paid_ads in Paid
--   L23 whatsapp; application source Consultant; paid; enrolled → organic in Leads, consultant in Paid and Enrolments
--   L24 src influencer                                   → influencer
-- March:  leads    2/2/0/4/6|4/2/1/1 = 22, by proof 3
--         paid     0/2/0/0/1|3/1/2/0 = 9,  by proof 3
--         enrolled 0/0/0/0/0|1/0/1/0 = 2,  by proof 1

create or replace function pg_temp.sm_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- a fake lead: source p_src (medium zzmed, campaign "zz sm"), registered p_reg
create or replace function pg_temp.sm_lead(p_n int, p_src text, p_reg timestamptz, p_email text default null)
returns uuid language plpgsql as $$
declare u uuid := pg_temp.sm_user('zztest-sm-' || p_n || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, utm_medium, utm_campaign, created_at, user_registration_date)
  values (u, 'ZZTEST SM ' || p_n, coalesce(p_email, 'zzsm-' || p_n || '@example.invalid'), p_src, 'zzmed', 'zz sm', p_reg, p_reg)
  on conflict (lead_id) do update set registered_email = excluded.registered_email, utm_source = excluded.utm_source,
    utm_medium = excluded.utm_medium, utm_campaign = excluded.utm_campaign, created_at = excluded.created_at,
    user_registration_date = excluded.user_registration_date;
  return u;
end $$;

create or replace function pg_temp.sm_pay(p_uid uuid, p_n int, p_provider text, p_at timestamptz)
returns void language sql as $$
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_uid, p_at, 'ZZ0226-' || p_n, p_provider, 'ZZ0226-' || p_n, 500, 'INR');
$$;

create or replace function pg_temp.sm_order(p_uid uuid, p_n int, p_coupon text, p_status text)
returns void language sql as $$
  insert into public.vsat_payment_orders (cf_order_id, lead_id, base_amount, discount, discount_coupon, amount, status, kind, created_at)
  values ('ZZ0226-' || p_n, p_uid, 1000, 500, p_coupon, 500, p_status, 'vsat_fee', '2095-03-06 11:00+05:30');
$$;

create or replace function pg_temp.sm_push(p_uid uuid, p_n int, p_src text)
returns void language sql as $$
  insert into public.partner_leads (partner, external_id, name, email, phone, utm_source, utm_medium, utm_campaign,
                                    prepaid, prepaid_amount, status, claimed_by, claimed_at, created_at)
  values ('elevate', 'ZZ0226-' || p_n, 'ZZTEST push ' || p_n, 'zz0226-' || p_n || '@example.invalid', '90000026' || lpad(p_n::text, 2, '0'),
          p_src, 'zzschool', 'zzbdm', true, 250, 'claimed', p_uid, '2095-03-05 10:00+05:30', '2095-03-05 10:00+05:30');
$$;

create or replace function pg_temp.sm_app(p_uid uuid, p_n int, p_src text, p_enrolled boolean)
returns void language plpgsql as $$
begin
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, primary_utm_source)
  values ('ZZ0226-' || p_n, p_uid, 'ZZ0226-' || p_n, 'ZZTEST 0226 ' || p_n, 'zztest-0226-' || p_n || '@example.invalid', p_src);
  if p_enrolled then
    update public.application_manager set enrollment_stage = 'approved', enrollment_paid_at = '2095-03-20 12:00+05:30'
     where application_id = 'ZZ0226-' || p_n;
  end if;
end $$;

create or replace function pg_temp.sm_call(p_uid uuid, p_sql text, p_anon boolean default false)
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
  return jsonb_build_object('sqlstate', sqlstate, 'message', left(sqlerrm, 200));
end $$;

create or replace function pg_temp.sm_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- "influencer/paid_ads/vedantu/other_products/organic|school_connect/education_fair/consultant/other_offline" of (a − b) for a stage
create or replace function pg_temp.sm_sig(a jsonb, b jsonb, p_stage text)
returns text language sql as $$
  select string_agg(((x.e->>p_stage)::bigint - (y.e->>p_stage)::bigint)::text, case when x.i = 6 then '|' else '/' end order by x.i)
    from jsonb_array_elements(a->'buckets') with ordinality x(e, i)
    join jsonb_array_elements(b->'buckets') with ordinality y(e, i) on y.i = x.i
$$;

create or replace function pg_temp.sm_sum(r jsonb, p_stage text)
returns bigint language sql as $$
  select coalesce(sum((e->>p_stage)::bigint), 0)::bigint from jsonb_array_elements(r->'buckets') e
$$;

create or replace function pg_temp.run_season_modes_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; usr uuid; r jsonb; r0 jsonb; q jsonb; k jsonb; s text; ok boolean; n bigint;
  l uuid[] := '{}'; infl uuid; i int;
  mar jsonb := '{"from":"2095-03-01","to":"2095-03-31"}'::jsonb;
  srcs text[] := array['paid', 'Code_Sprint', 'PYQs', 'CollegePredictor', 'bootcamp', 'whatsapp', null, 'School Connect', 'schoolconnect',
                       'education_fair', 'Consultant', 'vsatoffline', 'paid', 'whatsapp', 'whatsapp', 'zzsmi1', 'zzsma1', 'zzsmi2',
                       'whatsapp', 'whatsapp', 'paid', 'paid', 'whatsapp', 'influencer'];
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.sm_user('zztest-sm-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.sm_user('zztest-sm-user@example.invalid');

    -- ════ A. security ════
    r := pg_temp.sm_call(null, pg_temp.sm_rpc('growth_season_modes', mar), true);
    tn := tn || text 'A anon cannot call growth_season_modes (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sm_call(usr, pg_temp.sm_rpc('growth_season_modes', mar));
    tn := tn || text 'A a signed-in non-admin gets FORBIDDEN'; td := td || r::text; tp := tp || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.sm_call(adm, 'select to_jsonb(count(*)) from public.growth__season_modes(date ''2095-03-01'', date ''2095-03-31'', null)');
    tn := tn || text 'A the private helper is not callable, even by an admin (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    select count(*) into n from pg_proc p
     where p.oid in ('public.growth_season_modes(jsonb)'::regprocedure, 'public.growth__season_modes(date, date, date)'::regprocedure)
       and p.prosecdef and p.proconfig = array['search_path=""'];
    tn := tn || text 'A both functions: SECURITY DEFINER, search_path empty'; td := td || n::text; tp := tp || (n = 2);
    ok := has_function_privilege('authenticated', 'public.growth_season_modes(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_season_modes(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth__season_modes(date, date, date)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__season_modes(date, date, date)', 'execute')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name in ('growth_season_modes', 'growth__season_modes') and grantee = 'PUBLIC');
    tn := tn || text 'A grants: the RPC is for authenticated only, the helper for no browser role, nothing for PUBLIC'; td := td || ok::text; tp := tp || ok;

    -- ════ B. bad requests are refused with a clean code ════
    r := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', mar || '{"evil":1}'));
    tn := tn || text 'B an unknown key is refused'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: evil');
    r := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', '{}'));
    tn := tn || text 'B no dates → REQUIRED: from'; td := td || r::text; tp := tp || (r->>'message' = 'REQUIRED: from');
    r := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', '{"from":"2095-03-31","to":"2095-03-01"}'));
    tn := tn || text 'B From after To → BAD_VALUE: to'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: to');
    r := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', jsonb_build_object('from', '2095-03-01''; drop table public.lead_manager; --', 'to', '2095-03-31')));
    tn := tn || text 'B SQL text in a date is refused as a bad value'; td := td || r::text;
    tp := tp || (r->>'message' = 'BAD_VALUE: from' and to_regclass('public.lead_manager') is not null);
    r := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', '{"campaign_id":"not-a-uuid"}'));
    tn := tn || text 'B a campaign id that is not a uuid → BAD_VALUE: campaign_id'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: campaign_id');
    r := pg_temp.sm_call(adm, 'select public.growth_season_modes(null::jsonb)');
    tn := tn || text 'B a null request → BAD_REQUEST'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_REQUEST');

    -- ════ baseline (before any fake row) ════
    r0 := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', mar));
    s := (select string_agg((e->>'mode') || ':' || (e->>'bucket'), ',' order by x.ord) from jsonb_array_elements(r0->'buckets') with ordinality x(e, ord));
    tn := tn || text 'C the answer always has the 9 buckets, in order, also when a bucket is empty'; td := td || coalesce(s, r0::text);
    tp := tp || (s = 'online:influencer,online:paid_ads,online:vedantu,online:other_products,online:organic,offline:school_connect,offline:education_fair,offline:consultant,offline:other_offline');

    -- ════ fixture ════
    for i in 1..24 loop
      l := l || pg_temp.sm_lead(i, srcs[i],
        case when i = 22 then '2095-02-10 12:00+05:30'::timestamptz else '2095-03-05 12:00+05:30'::timestamptz end,
        case when i = 21 then 'zzsm-21@VEDAM.org' end);
    end loop;

    insert into public.vsat_coupons (code, coupon_type, discount_type, amount, active, note, created_at) values
      ('ZZSMBDM1', 'vsat', 'flat', 500, true, 'Offline Connect - ZZ Tester', '2095-01-01 10:00+05:30'),
      ('ZZSMCALL', 'vsat', 'flat', 500, true, 'ZZ Calling',                  '2095-01-01 10:00+05:30');

    insert into public.growth_influencers (name) values ('ZZTEST SM creator') returning id into infl;
    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, utm_link)
      values (infl, 'Instagram Reel', '2095-03-01', 100, 'Live', 'https://zz.invalid/?utm_source=zzsmi1&utm_medium=zzmed&utm_campaign=zz%20sm');
    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, utm_link, deleted_at)
      values (infl, 'Instagram Reel', '2095-03-01', 100, 'Live', 'https://zz.invalid/?utm_source=zzsmi2&utm_medium=zzmed&utm_campaign=zz%20sm', now());
    insert into public.growth_ad_rows (ad_name, platform, live_date, spend, utm_link)
      values ('ZZTEST SM A1', 'Meta', '2095-03-01', 100, 'https://zz.invalid/?utm_source=zzsma1&utm_medium=zzmed&utm_campaign=zz%20sm');

    perform pg_temp.sm_pay(l[1], 1, 'simulated', '2095-03-06 12:00+05:30');
    perform pg_temp.sm_push(l[9], 9, 'schoolconnect');
    perform pg_temp.sm_pay(l[9], 9, 'partner', '2095-03-06 12:00+05:30');
    perform pg_temp.sm_order(l[11], 11, 'zzsmbdm1', 'paid');           -- the coupon is matched without case
    perform pg_temp.sm_pay(l[11], 11, 'simulated', '2095-03-06 12:00+05:30');
    perform pg_temp.sm_order(l[13], 13, 'ZZSMBDM1', 'paid');
    perform pg_temp.sm_pay(l[13], 13, 'simulated', '2095-03-06 12:00+05:30');
    perform pg_temp.sm_app(l[13], 13, null, true);
    perform pg_temp.sm_push(l[14], 14, 'education_fair');
    perform pg_temp.sm_pay(l[14], 14, 'partner', '2095-03-06 12:00+05:30');
    perform pg_temp.sm_push(l[15], 15, 'school connect');
    perform pg_temp.sm_pay(l[15], 15, 'partner', '2095-03-06 12:00+05:30');
    perform pg_temp.sm_order(l[19], 19, 'ZZSMBDM1', 'created');
    perform pg_temp.sm_order(l[20], 20, 'ZZSMCALL', 'paid');
    perform pg_temp.sm_pay(l[20], 20, 'simulated', '2095-03-06 12:00+05:30');
    perform pg_temp.sm_pay(l[22], 22, 'simulated', '2095-03-06 12:00+05:30');
    perform pg_temp.sm_pay(l[23], 23, 'simulated', '2095-03-06 12:00+05:30');
    perform pg_temp.sm_app(l[23], 23, 'Consultant', true);

    -- ════ D. the buckets ════
    r := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', mar));
    s := pg_temp.sm_sig(r, r0, 'leads');
    tn := tn || text 'D Leads of March: 2/2/0/4/6|4/2/1/1'; td := td || coalesce(s, r::text); tp := tp || (s = '2/2/0/4/6|4/2/1/1');
    s := pg_temp.sm_sig(r, r0, 'paid');
    tn := tn || text 'D Paid of March: 0/2/0/0/1|3/1/2/0'; td := td || coalesce(s, r::text); tp := tp || (s = '0/2/0/0/1|3/1/2/0');
    s := pg_temp.sm_sig(r, r0, 'enrolled');
    tn := tn || text 'D Enrolments of March: 0/0/0/0/0|1/0/1/0'; td := td || coalesce(s, r::text); tp := tp || (s = '0/0/0/0/0|1/0/1/0');
    s := format('%s/%s/%s', (r->'proof'->>'leads')::bigint - (r0->'proof'->>'leads')::bigint,
                (r->'proof'->>'paid')::bigint - (r0->'proof'->>'paid')::bigint, (r->'proof'->>'enrolled')::bigint - (r0->'proof'->>'enrolled')::bigint);
    tn := tn || text 'D counted as Offline only by a BDM coupon or an Elevate payment: 3 leads / 3 paid / 1 enrolled'; td := td || s; tp := tp || (s = '3/3/1');

    -- ════ E. each stage adds up to its card ════
    k := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_counts', mar));
    s := format('%s=%s %s=%s %s=%s', pg_temp.sm_sum(r, 'leads'), k->>'leads', pg_temp.sm_sum(r, 'paid'), k->>'paid', pg_temp.sm_sum(r, 'enrolled'), k->>'enrolled');
    tn := tn || text 'E buckets of a stage add up to the Total Leads / Paid Applications / Enrolments cards'; td := td || s;
    tp := tp || (pg_temp.sm_sum(r, 'leads') = (k->>'leads')::bigint and pg_temp.sm_sum(r, 'paid') = (k->>'paid')::bigint
                 and pg_temp.sm_sum(r, 'enrolled') = (k->>'enrolled')::bigint);
    tn := tn || text 'E the answer echoes the window and holds counts only'; td := td || (r - 'buckets')::text;
    tp := tp || (r->>'from' = '2095-03-01' and r->>'to' = '2095-03-31' and (r->>'locked')::boolean = false
                 and (select array_agg(x order by x) from jsonb_object_keys(r) x) = array['buckets', 'campaign', 'from', 'locked', 'proof', 'to']);
    q := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', mar));
    tn := tn || text 'E asking twice gives the same answer'; td := td || (q = r)::text; tp := tp || (q = r);
    q := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', '{"from":"2095-02-01","to":"2095-02-28"}'));
    k := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_counts', '{"from":"2095-02-01","to":"2095-02-28"}'));
    tn := tn || text 'E February: the one lead registered then (L22, paid ads) and nothing paid'; td := td || (q->'buckets'->1)::text;
    tp := tp || (pg_temp.sm_sum(q, 'leads') = (k->>'leads')::bigint and pg_temp.sm_sum(q, 'paid') = (k->>'paid')::bigint
                 and (q->'buckets'->1->>'bucket') = 'paid_ads' and (q->'buckets'->1->>'leads')::bigint >= 1);

    -- ════ F. a change shows at once (nothing is stored) ════
    update public.growth_infl_posts set deleted_at = now() where influencer_id = infl and deleted_at is null;
    q := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', mar));
    s := pg_temp.sm_sig(q, r0, 'leads');
    tn := tn || text 'F the Influencer post goes to the Trash: its lead (L16) becomes organic'; td := td || coalesce(s, q::text); tp := tp || (s = '1/2/0/4/7|4/2/1/1');
    update public.vsat_coupons set note = 'ZZ not offline' where code = 'ZZSMBDM1';
    q := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', mar));
    s := pg_temp.sm_sig(q, r0, 'paid');
    tn := tn || text 'F the coupon is no longer a BDM coupon: L13 goes back to paid ads; L11 stays consultant'; td := td || coalesce(s, q::text); tp := tp || (s = '0/3/0/0/1|2/1/2/0');

    -- ════ G. reading writes nothing; the cards are untouched ════
    select (select count(*) from public.lead_manager) + (select count(*) from public.vsat_payments) + (select count(*) from public.application_manager) into n;
    perform pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_modes', mar));
    tn := tn || text 'G reading changes no row'; td := td || n::text;
    tp := tp || (n = (select count(*) from public.lead_manager) + (select count(*) from public.vsat_payments) + (select count(*) from public.application_manager));
    k := pg_temp.sm_call(adm, pg_temp.sm_rpc('growth_season_counts', mar));
    tn := tn || text 'G growth_season_counts still answers with its own keys only'; td := td || k::text;
    tp := tp || (k ? 'leads' and k ? 'paid' and k ? 'enrolled' and not k ? 'buckets');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_season_modes_tests();
