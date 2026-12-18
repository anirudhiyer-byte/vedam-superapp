-- Growth → Season Dashboard · Total Spend · tests for migration 0225 — STAGING ONLY
--
-- How to run: apply 0225 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names, zzss* UTMs), dated 2014 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
-- Staging may hold real channel rows (Consultants spend has no date and is always added), so every amount is checked
-- as a difference from a baseline taken before the fake rows are made.
--
-- Fake rows (VSAT campaign "ZZSS Mar" = 2014-03-01 .. 2014-03-31):
--   Ads          A1 03-10 ₹1000.50 · A2 03-01 ₹200 (first day) · A3 03-31 ₹300 (last day) · A4 04-01 ₹5000 (outside)
--                A5 no Live Date ₹7000 · A6 03-15 ₹9000 in the Trash                              → March 1500.50
--   Influencers  P1 03-15 ₹400 Live · P2 03-20 ₹600 Planned · P3 02-28 ₹800 (outside) · P4 03-16 ₹5000 in the Trash
--                P5 no Live Date ₹900                                                             → March 400
--                (0257, owner approved 17 Dec 2026: only Live posts count, so the Planned P2 does not)
--   Vedantu      V1 03-12 Video Spend ₹2000, CPA ₹50, 2 payments all time (one lead of January)   → March 2100
--                V2 06-01 ₹3000 (outside) · V3 03-14 ₹9999 in the Trash
--   Telegram     T1 (ZZSS Mar) CPL ₹10, CPA ₹100. Leads on its UTM: a registered 03-05 paid 03-06 · b 03-07 not paid
--                c 03-08 paid 04-02 · d 02-20 (outside the VSAT → not a Telegram lead) paid 03-10 · s staff 03-09 paid
--                March: 3 leads × 10 + 1 payment × 100                                            → March 130
--                T2 in the Trash, CPL ₹1000, with one lead                                        → 0
--   Consultants  C1 Enrollment Spend ₹1200 + Slab Spend ₹300 (no date → every window) · C2 ₹4000 in the Trash → 1500
--   March total = 1500.50 + 400 + 2100 + 130 + 1500 = 5630.50

create or replace function pg_temp.ss_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- a fake lead on UTM <p_src>/zzmed/zz ss, registered p_reg; paid at p_paid when given
create or replace function pg_temp.ss_lead(p_tag text, p_email text, p_src text, p_reg timestamptz, p_paid timestamptz default null)
returns uuid language plpgsql as $$
declare u uuid := pg_temp.ss_user('zztest-ss-' || p_tag || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, utm_medium, utm_campaign, created_at, user_registration_date)
  values (u, 'ZZTEST SS ' || p_tag, p_email, p_src, 'zzmed', 'zz ss', p_reg, p_reg)
  on conflict (lead_id) do update set registered_email = excluded.registered_email, utm_source = excluded.utm_source,
    utm_medium = excluded.utm_medium, utm_campaign = excluded.utm_campaign, created_at = excluded.created_at,
    user_registration_date = excluded.user_registration_date;
  if p_paid is not null then
    insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount, currency)
    values (u, p_paid, 'ZZTEST-SS-' || p_tag, 'simulated', 500, 'INR');
  end if;
  return u;
end $$;

create or replace function pg_temp.ss_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.ss_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- the private helper's answer for a window as { channel: amount } (the test runs as the owner, so it may call it)
create or replace function pg_temp.ss_by(p_from date, p_to date)
returns jsonb language sql as $$
  select coalesce(jsonb_object_agg(s.channel, s.amount), '{}'::jsonb) from public.growth__season_spend(p_from, p_to) s
$$;

-- "ads/influencers/vedantu/telegram/consultants" of (after − before)
create or replace function pg_temp.ss_diff(a jsonb, b jsonb)
returns text language sql as $$
  select format('%s/%s/%s/%s/%s',
    round((a->>'ads')::numeric - (b->>'ads')::numeric, 2), round((a->>'influencers')::numeric - (b->>'influencers')::numeric, 2),
    round((a->>'vedantu')::numeric - (b->>'vedantu')::numeric, 2), round((a->>'telegram')::numeric - (b->>'telegram')::numeric, 2),
    round((a->>'consultants')::numeric - (b->>'consultants')::numeric, 2))
$$;

create or replace function pg_temp.run_season_spend_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; usr uuid; r jsonb; q jsonb; s text; n bigint; n2 bigint; ok boolean; x numeric;
  cmar uuid; infl uuid;
  b_mar jsonb; b_ma jsonb; b_apr jsonb; b_jun jsonb; b_aug jsonb; b_day jsonb;
  r0_mar jsonb; k0 jsonb; v0 numeric;
  mar jsonb := '{"from":"2014-03-01","to":"2014-03-31"}'::jsonb;
  u_tg  text := 'https://t.me/zz?utm_source=zzss1&utm_medium=zzmed&utm_campaign=zz%20ss';
  u_tg2 text := 'https://t.me/zz?utm_source=zzss2&utm_medium=zzmed&utm_campaign=zz%20ss';
  u_vd  text := 'https://youtu.be/zz?utm_source=zzss3&utm_medium=zzmed&utm_campaign=zz%20ss';
  u_vd2 text := 'https://youtu.be/zz?utm_source=zzss4&utm_medium=zzmed&utm_campaign=zz%20ss';
  u_vd3 text := 'https://youtu.be/zz?utm_source=zzss5&utm_medium=zzmed&utm_campaign=zz%20ss';
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.ss_user('zztest-ss-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.ss_user('zztest-ss-user@example.invalid');

    -- ════ A. security ════
    r := pg_temp.ss_call(null, pg_temp.ss_rpc('growth_season_spend', mar), true);
    tn := tn || text 'A anon cannot call growth_season_spend (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.ss_call(usr, pg_temp.ss_rpc('growth_season_spend', mar));
    tn := tn || text 'A a signed-in non-admin gets FORBIDDEN'; td := td || r::text; tp := tp || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.ss_call(adm, 'select to_jsonb(count(*)) from public.growth__season_spend(date ''2014-03-01'', date ''2014-03-31'')');
    tn := tn || text 'A the private helper is not callable, even by an admin (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    select count(*) into n from pg_proc p
     where p.oid in ('public.growth_season_spend(jsonb)'::regprocedure, 'public.growth__season_spend(date, date)'::regprocedure)
       and p.prosecdef and p.proconfig = array['search_path=""'];
    tn := tn || text 'A both functions: SECURITY DEFINER, search_path empty'; td := td || n::text; tp := tp || (n = 2);
    ok := has_function_privilege('authenticated', 'public.growth_season_spend(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_season_spend(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth__season_spend(date, date)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__season_spend(date, date)', 'execute')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name in ('growth_season_spend', 'growth__season_spend') and grantee = 'PUBLIC');
    tn := tn || text 'A grants: the RPC is for authenticated only, the helper for no browser role, nothing for PUBLIC'; td := td || ok::text; tp := tp || ok;

    -- ════ B. bad requests are refused with a clean code ════
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', mar || '{"evil":1}'));
    tn := tn || text 'B an unknown key is refused'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: evil');
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', mar || '{"spend":999}'));
    tn := tn || text 'B a spend sent by the browser is refused, not used'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: spend');
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', '{}'));
    tn := tn || text 'B no dates → REQUIRED: from'; td := td || r::text; tp := tp || (r->>'message' = 'REQUIRED: from');
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', '{"from":"2014-03-01"}'));
    tn := tn || text 'B no To date → REQUIRED: to'; td := td || r::text; tp := tp || (r->>'message' = 'REQUIRED: to');
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', '{"from":"2014-03-31","to":"2014-03-01"}'));
    tn := tn || text 'B From after To → BAD_VALUE: to'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: to');
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', '{"from":"2014-02-30","to":"2014-03-01"}'));
    tn := tn || text 'B an impossible date → BAD_VALUE: from'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: from');
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', jsonb_build_object('from', '2014-03-01''; drop table public.growth_ad_rows; --', 'to', '2014-03-31')));
    tn := tn || text 'B SQL text in a date is refused as a bad value'; td := td || r::text;
    tp := tp || (r->>'message' = 'BAD_VALUE: from' and to_regclass('public.growth_ad_rows') is not null);
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', '{"from":20140301,"to":"2014-03-31"}'));
    tn := tn || text 'B a number in place of a date is refused'; td := td || r::text; tp := tp || (r->>'message' like 'BAD_VALUE: from%');
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', '{"campaign_id":"not-a-uuid"}'));
    tn := tn || text 'B a campaign id that is not a uuid → BAD_VALUE: campaign_id'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: campaign_id');
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', jsonb_build_object('campaign_id', gen_random_uuid())));
    tn := tn || text 'B a campaign that does not exist → NOT_FOUND'; td := td || r::text; tp := tp || (r->>'message' = 'NOT_FOUND');
    r := pg_temp.ss_call(adm, 'select public.growth_season_spend(null::jsonb)');
    tn := tn || text 'B a null request → BAD_REQUEST'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_REQUEST');
    r := pg_temp.ss_call(adm, 'select public.growth_season_spend(''[1,2]''::jsonb)');
    tn := tn || text 'B a request that is not an object → BAD_REQUEST'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_REQUEST');

    -- ════ baselines (before any fake row) ════
    b_mar := pg_temp.ss_by('2014-03-01', '2014-03-31');
    b_ma  := pg_temp.ss_by('2014-03-01', '2014-04-30');
    b_apr := pg_temp.ss_by('2014-04-01', '2014-04-30');
    b_jun := pg_temp.ss_by('2014-06-01', '2014-06-30');
    b_aug := pg_temp.ss_by('2014-08-01', '2014-08-31');
    b_day := pg_temp.ss_by('2014-03-10', '2014-03-10');
    r0_mar := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', mar));
    k0 := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_tg_perf', '{"start":"2014-03-01","end":"2014-03-31"}'))->'kpi';
    select coalesce(sum((e->>'enrollment_spend')::numeric + (e->>'slab_spend')::numeric), 0) into v0
      from jsonb_array_elements(pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_cons_list', '{}'))->'rows') e;
    tn := tn || text 'C the helper returns exactly the 5 channels, each once';
    td := td || (select string_agg(k, ',' order by k) from jsonb_object_keys(b_mar) k);
    tp := tp || ((select string_agg(k, ',' order by k) from jsonb_object_keys(b_mar) k) = 'ads,consultants,influencers,telegram,vedantu'
                 and (select count(*) from public.growth__season_spend('2014-03-01', '2014-03-31')) = 5);

    -- ════ fixture ════
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZSS Mar', '2014-03-01', '2014-03-31') returning id into cmar;

    insert into public.growth_ad_rows (ad_name, platform, campaign_id, live_date, spend) values
      ('ZZTEST SS A1', 'Meta',   cmar, '2014-03-10', 1000.50),
      ('ZZTEST SS A2', 'Google', cmar, '2014-03-01', 200),
      ('ZZTEST SS A3', 'Meta',   cmar, '2014-03-31', 300),
      ('ZZTEST SS A4', 'Meta',   cmar, '2014-04-01', 5000),
      ('ZZTEST SS A5', 'Meta',   cmar, null,         7000);
    insert into public.growth_ad_rows (ad_name, platform, campaign_id, live_date, spend, deleted_at)
      values ('ZZTEST SS A6', 'Meta', cmar, '2014-03-15', 9000, now());

    insert into public.growth_influencers (name) values ('ZZTEST SS creator') returning id into infl;
    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, campaign_id) values
      (infl, 'Instagram Reel', '2014-03-15', 400, 'Live',    cmar),
      (infl, 'Instagram Reel', '2014-03-20', 600, 'Planned', cmar),
      (infl, 'Instagram Reel', '2014-02-28', 800, 'Live',    cmar),
      (infl, 'Instagram Reel', null,         900, 'Planned', cmar);
    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, campaign_id, deleted_at)
      values (infl, 'Instagram Reel', '2014-03-16', 5000, 'Live', cmar, now());

    insert into public.growth_vd_rows (channel, utm_link, live_date, video_spend, cpa) values
      ('ZZTEST SS V1', u_vd,  '2014-03-12', 2000, 50),
      ('ZZTEST SS V2', u_vd2, '2014-06-01', 3000, 0);
    insert into public.growth_vd_rows (channel, utm_link, live_date, video_spend, cpa, deleted_at)
      values ('ZZTEST SS V3', u_vd3, '2014-03-14', 9999, 0, now());
    perform pg_temp.ss_lead('f', 'zzss-f@example.invalid', 'zzss3', '2014-03-13 12:00+05:30', '2014-03-14 12:00+05:30');
    perform pg_temp.ss_lead('g', 'zzss-g@example.invalid', 'zzss3', '2014-01-10 12:00+05:30', '2014-01-12 12:00+05:30');
    perform pg_temp.ss_lead('h', 'zzss-h@example.invalid', 'zzss3', '2014-03-15 12:00+05:30');

    insert into public.growth_tg_rows (influencer_name, utm_link, campaign_id, cpl, cpa) values ('ZZTEST SS T1', u_tg, cmar, 10, 100);
    insert into public.growth_tg_rows (influencer_name, utm_link, campaign_id, cpl, cpa, deleted_at) values ('ZZTEST SS T2', u_tg2, cmar, 1000, 1000, now());
    perform pg_temp.ss_lead('a', 'zzss-a@example.invalid', 'zzss1', '2014-03-05 12:00+05:30', '2014-03-06 12:00+05:30');
    perform pg_temp.ss_lead('b', 'zzss-b@example.invalid', 'zzss1', '2014-03-07 12:00+05:30');
    perform pg_temp.ss_lead('c', 'zzss-c@example.invalid', 'zzss1', '2014-03-08 12:00+05:30', '2014-04-02 12:00+05:30');
    perform pg_temp.ss_lead('d', 'zzss-d@example.invalid', 'zzss1', '2014-02-20 12:00+05:30', '2014-03-10 12:00+05:30');
    perform pg_temp.ss_lead('s', 'zzss-s@VEDAM.org',       'zzss1', '2014-03-09 12:00+05:30', '2014-03-10 12:00+05:30');
    perform pg_temp.ss_lead('e', 'zzss-e@example.invalid', 'zzss2', '2014-03-10 12:00+05:30', '2014-03-11 12:00+05:30');

    insert into public.growth_cons_rows (consultant_name, utm_link, category, enrollment_spend, slab_spend)
      values ('ZZTEST SS C1', 'https://zz.invalid/?utm_source=zzss6&utm_medium=zzmed&utm_campaign=zz%20ss', 'Not Associated with Sunstone', 1200, 300);
    insert into public.growth_cons_rows (consultant_name, utm_link, category, enrollment_spend, slab_spend, deleted_at)
      values ('ZZTEST SS C2', 'https://zz.invalid/?utm_source=zzss7&utm_medium=zzmed&utm_campaign=zz%20ss', 'Not Associated with Sunstone', 4000, 0, now());

    -- ════ D. each channel, by the private helper ════
    s := pg_temp.ss_diff(pg_temp.ss_by('2014-03-01', '2014-03-31'), b_mar);
    tn := tn || text 'D March: ads 1500.50 · influencers 400 (Live only) · vedantu 2100 · telegram 130 · consultants 1500'; td := td || s;
    tp := tp || (s = '1500.50/400.00/2100.00/130.00/1500.00');
    s := pg_temp.ss_diff(pg_temp.ss_by('2014-03-01', '2014-04-30'), b_ma);
    tn := tn || text 'D March–April: ad A4 (04-01) and payment c (04-02) come in: ads 6500.50 · telegram 230'; td := td || s;
    tp := tp || (s = '6500.50/400.00/2100.00/230.00/1500.00');
    s := pg_temp.ss_diff(pg_temp.ss_by('2014-04-01', '2014-04-30'), b_apr);
    tn := tn || text 'D April only: ads 5000 · telegram 100 (payment c; no lead registered in April) · consultants still 1500'; td := td || s;
    tp := tp || (s = '5000.00/0.00/0.00/100.00/1500.00');
    s := pg_temp.ss_diff(pg_temp.ss_by('2014-06-01', '2014-06-30'), b_jun);
    tn := tn || text 'D June: only the Vedantu video V2 (3000) and the consultants'; td := td || s;
    tp := tp || (s = '0.00/0.00/3000.00/0.00/1500.00');
    s := pg_temp.ss_diff(pg_temp.ss_by('2014-08-01', '2014-08-31'), b_aug);
    tn := tn || text 'D a window with nothing: every dated channel 0, consultants 1500 (no date → always added)'; td := td || s;
    tp := tp || (s = '0.00/0.00/0.00/0.00/1500.00');
    s := pg_temp.ss_diff(pg_temp.ss_by('2014-03-10', '2014-03-10'), b_day);
    tn := tn || text 'D one day (03-10): ad A1 only; Telegram 0 (lead d is outside the VSAT, staff s and the Trash row never count)'; td := td || s;
    tp := tp || (s = '1000.50/0.00/0.00/0.00/1500.00');

    -- ════ E. the public function (as an admin) ════
    r := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', mar));
    x := (r->>'spend')::numeric - (r0_mar->>'spend')::numeric;
    tn := tn || text 'E March total = 5630.50 (the five channels added up)'; td := td || coalesce(x::text, r::text); tp := tp || (x = 5630.50);
    ok := (r->>'spend')::numeric = (select sum(v::numeric) from jsonb_each_text(r->'by_channel') e(k, v))
      and (select count(*) from jsonb_object_keys(r->'by_channel')) = 5;
    tn := tn || text 'E spend = the sum of by_channel (5 channels)'; td := td || (r->'by_channel')::text; tp := tp || ok;
    tn := tn || text 'E the answer echoes the window: from, to, locked false, no campaign'; td := td || (r - 'by_channel')::text;
    tp := tp || (r->>'from' = '2014-03-01' and r->>'to' = '2014-03-31' and (r->>'locked')::boolean = false and r->>'campaign' is null);
    q := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', jsonb_build_object('campaign_id', cmar)));
    tn := tn || text 'E a campaign = its dates: same spend as March, locked, campaign name'; td := td || (q - 'by_channel')::text;
    tp := tp || ((q->>'spend')::numeric = (r->>'spend')::numeric and (q->>'locked')::boolean and q->>'campaign' = 'ZZSS Mar'
                 and q->>'from' = '2014-03-01' and q->>'to' = '2014-03-31');
    q := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', jsonb_build_object('campaign_id', cmar, 'from', '2014-03-01')));
    tn := tn || text 'E a campaign together with a date is refused'; td := td || q::text; tp := tp || (q->>'message' = 'BAD_VALUE: from');
    q := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', '{"from":"01-03-2014","to":"31-03-2014"}'));
    tn := tn || text 'E DD-MM-YYYY dates give the same answer (same reader as the other Growth pages)'; td := td || (q - 'by_channel')::text;
    tp := tp || ((q->>'spend')::numeric = (r->>'spend')::numeric and q->>'from' = '2014-03-01');
    q := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', mar));
    tn := tn || text 'E asking twice gives the same answer'; td := td || (q->>'spend'); tp := tp || (q = r);

    -- ════ F. the total agrees with each channel's own page ════
    q := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_tg_perf', '{"start":"2014-03-01","end":"2014-03-31"}'))->'kpi';
    x := ((q->>'cpl_spend')::numeric + (q->>'cpa_spend')::numeric) - ((k0->>'cpl_spend')::numeric + (k0->>'cpa_spend')::numeric);
    tn := tn || text 'F Telegram = Telegram Performance for the same period (CPL spend + CPA spend = 130)'; td := td || x::text;
    tp := tp || (x = 130 and x = (r->'by_channel'->>'telegram')::numeric - (r0_mar->'by_channel'->>'telegram')::numeric);
    select coalesce(sum((e->>'video_spend')::numeric + (e->>'cpa')::numeric * (e->>'payments_all')::numeric), 0) into x
      from jsonb_array_elements(pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_vd_list', '{}'))->'rows') e
     where (e->>'live_date')::date between '2014-03-01' and '2014-03-31';
    tn := tn || text 'F Vedantu = the Vedantu Listing rows of March: Video Spend + CPA × Payments (all time)'; td := td || x::text;
    tp := tp || (x = (r->'by_channel'->>'vedantu')::numeric and x - (b_mar->>'vedantu')::numeric = 2100);
    select coalesce(sum((e->>'enrollment_spend')::numeric + (e->>'slab_spend')::numeric), 0) into x
      from jsonb_array_elements(pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_cons_list', '{}'))->'rows') e;
    tn := tn || text 'F Consultants = the Consultant Listing total (Enrollment Spend + Slab Spend)'; td := td || x::text;
    tp := tp || (x = (r->'by_channel'->>'consultants')::numeric and x - v0 = 1500);
    select coalesce(sum((e->>'cost')::numeric), 0) into x
      from jsonb_array_elements(pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_perf', '{"channel":"ads"}'))->'rows') e
     where (e->>'live_date')::date between '2014-03-01' and '2014-03-31';
    tn := tn || text 'F Ads = the Ad Performance rows that went live in March'; td := td || x::text;
    tp := tp || (x = (r->'by_channel'->>'ads')::numeric and x - (b_mar->>'ads')::numeric = 1500.50);
    select coalesce(sum((e->>'cost')::numeric), 0) into x
      from jsonb_array_elements(pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_perf', '{"channel":"influencers"}'))->'rows') e
     where (e->>'live_date')::date between '2014-03-01' and '2014-03-31' and e->>'status' = 'Live';
    tn := tn || text 'F Influencers = the Influencer Performance rows (Live only) that went live in March'; td := td || x::text;
    tp := tp || (x = (r->'by_channel'->>'influencers')::numeric and x - (b_mar->>'influencers')::numeric = 400);

    -- ════ G. a change in a Listing shows at once (nothing is stored) ════
    update public.growth_ad_rows set spend = 2000.50 where ad_name = 'ZZTEST SS A1';
    q := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', mar));
    x := (q->>'spend')::numeric - (r->>'spend')::numeric;
    tn := tn || text 'G editing an ad''s spend (+1000) moves the total by 1000'; td := td || x::text; tp := tp || (x = 1000);
    update public.growth_ad_rows set deleted_at = now() where ad_name = 'ZZTEST SS A1';
    q := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', mar));
    x := (q->>'spend')::numeric - (r->>'spend')::numeric;
    tn := tn || text 'G moving that ad to the Trash takes its spend out (−1000.50 from the first answer)'; td := td || x::text; tp := tp || (x = -1000.50);
    update public.growth_ad_rows set deleted_at = null, spend = 1000.50 where ad_name = 'ZZTEST SS A1';

    -- ════ H. the three cards are untouched and reading writes nothing ════
    q := pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_counts', mar));
    tn := tn || text 'H growth_season_counts still answers with its own keys only (no spend in it)'; td := td || q::text;
    tp := tp || (q ? 'leads' and q ? 'paid' and q ? 'enrolled' and not q ? 'spend');
    select (select count(*) from public.growth_ad_rows) + (select count(*) from public.growth_infl_posts) + (select count(*) from public.growth_vd_rows)
         + (select count(*) from public.growth_tg_rows) + (select count(*) from public.growth_cons_rows) into n;
    select coalesce(sum(a.spend), 0) into x from public.growth_ad_rows a;
    perform pg_temp.ss_call(adm, pg_temp.ss_rpc('growth_season_spend', mar));
    select (select count(*) from public.growth_ad_rows) + (select count(*) from public.growth_infl_posts) + (select count(*) from public.growth_vd_rows)
         + (select count(*) from public.growth_tg_rows) + (select count(*) from public.growth_cons_rows) into n2;
    tn := tn || text 'H reading the spend changes no row'; td := td || (n::text || ' = ' || n2::text);
    tp := tp || (n = n2 and x = (select coalesce(sum(a.spend), 0) from public.growth_ad_rows a));

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_season_spend_tests();
