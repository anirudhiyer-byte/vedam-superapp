-- Growth → Season Dashboard · Total Spend counts only up to today (IST) · tests for migration 0256 — STAGING ONLY
--
-- How to run: apply 0256 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names / notes). It refuses to run unless app_flags.environment = 'staging'.
-- The rule is about today, so every date is relative to t = today in Asia/Kolkata. Staging holds real rows around
-- today, so amounts are checked as a difference from a baseline taken before the fake rows are made; the "nothing
-- counts" and "same as before" checks are absolute.
--
-- Fake rows (t = today IST):
--   Ads          AP t-3 ₹1 · AY t-1 ₹10 · AT t ₹100 · AM t+1 ₹2,000 (tomorrow: must not count)
--   Influencers  PL t-1 ₹40 Live · PT t ₹500 Planned (0257: Planned never counts) · PM t+1 ₹72,000 Planned (must not count)
--   Offline      O1 School Connect  t-1 .. t+1 ₹3,000 (₹1,000 a day: 2 of 3 days counted today)
--                O2 Education Fair  t+2 .. t+4 ₹900   (wholly after today: never counted yet)
--                O3 Education Fair  t-1 .. t+5 ₹700   (₹100 a day: 2 of 7 counted today)
--   Campaign     ZZST Now = t-3 .. t+5
-- Windows:
--   W1 t-2 .. t+5  → ads 110 · influencers 40 · school 2,000 · fair 200 · spend +2,350 (same as W4)
--   W4 t-2 .. t    → the same numbers; a window ending today is worked out exactly as before
--   W3 t-10 .. t-1 → ads 11 · influencers 40 · school 1,000 · fair 100 · spend +1,151 (a past window: unchanged)
--   W2 t+1 .. t+10, Wt t+1 .. t+1, W7 t+3 .. t+4 → every amount 0 (W7: O3 started before today, never negative)
--   Campaign       → the same as t-3 .. t: ads 111 · influencers 40 · school 2,000 · fair 200 · spend +2,351
-- (0257, owner approved 17 Dec 2026: only Live posts count, so the Planned PT no longer adds 500.)

create or replace function pg_temp.st_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.st_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.st_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

create or replace function pg_temp.st_win(p_from date, p_to date)
returns jsonb language sql as $$ select jsonb_build_object('from', p_from, 'to', p_to) $$;

-- what the two private helpers say for a window (the 0255 formula; the test runs as the owner, so it may call them)
create or replace function pg_temp.st_helpers(p_from date, p_to date)
returns jsonb language sql as $$
  select jsonb_build_object(
    'by_channel', (select coalesce(jsonb_object_agg(s.channel, s.amount), '{}'::jsonb) from public.growth__season_spend(p_from, p_to) s),
    'manual',     (select coalesce(jsonb_object_agg(m.channel, m.amount), '{}'::jsonb) from public.growth__offline_spend(p_from, p_to) m))
$$;

-- "spend/online/offline/ads/influencers/school_connect/education_fair" of (a − b)
create or replace function pg_temp.st_diff(a jsonb, b jsonb)
returns text language sql as $$
  select format('%s/%s/%s/%s/%s/%s/%s',
    round((a->>'spend')::numeric - (b->>'spend')::numeric, 2),
    round((a->'by_mode'->>'online')::numeric - (b->'by_mode'->>'online')::numeric, 2),
    round((a->'by_mode'->>'offline')::numeric - (b->'by_mode'->>'offline')::numeric, 2),
    round((a->'by_channel'->>'ads')::numeric - (b->'by_channel'->>'ads')::numeric, 2),
    round((a->'by_channel'->>'influencers')::numeric - (b->'by_channel'->>'influencers')::numeric, 2),
    round((a->'manual'->>'school_connect')::numeric - (b->'manual'->>'school_connect')::numeric, 2),
    round((a->'manual'->>'education_fair')::numeric - (b->'manual'->>'education_fair')::numeric, 2))
$$;

-- true when the answer has the usual keys (by_channel 5, manual 2, by_mode 2) and every amount in it is exactly 0
create or replace function pg_temp.st_all_zero(r jsonb)
returns boolean language sql as $$
  select coalesce(
       (r->>'spend')::numeric = 0
   and (select string_agg(k, ',' order by k) from jsonb_object_keys(r->'by_channel') k) = 'ads,consultants,influencers,telegram,vedantu'
   and (select string_agg(k, ',' order by k) from jsonb_object_keys(r->'manual') k) = 'education_fair,school_connect'
   and (select string_agg(k, ',' order by k) from jsonb_object_keys(r->'by_mode') k) = 'offline,online'
   and (select bool_and(v::numeric = 0) from jsonb_each_text(r->'by_channel') e(k, v))
   and (select bool_and(v::numeric = 0) from jsonb_each_text(r->'manual') e(k, v))
   and (select bool_and(v::numeric = 0) from jsonb_each_text(r->'by_mode') e(k, v)), false)
$$;

create or replace function pg_temp.run_season_spend_till_today_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  t date := (now() at time zone 'Asia/Kolkata')::date;
  adm uuid; usr uuid; r jsonb; q jsonb; h jsonb; s text; n bigint; ok boolean;
  camp uuid; infl uuid; o1 uuid; o2 uuid; o3 uuid;
  b1 jsonb; b3 jsonb; b4 jsonb; b5 jsonb; bd jsonb;
  w1 jsonb; w2 jsonb; w3 jsonb; w4 jsonb; w5 jsonb; w7 jsonb; wd jsonb; wt jsonb;
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    w1 := pg_temp.st_win(t - 2, t + 5);
    w2 := pg_temp.st_win(t + 1, t + 10);
    w3 := pg_temp.st_win(t - 10, t - 1);
    w4 := pg_temp.st_win(t - 2, t);
    w5 := pg_temp.st_win(t - 3, t);
    w7 := pg_temp.st_win(t + 3, t + 4);
    wd := pg_temp.st_win(t, t);
    wt := pg_temp.st_win(t + 1, t + 1);
    adm := pg_temp.st_user('zztest-st-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.st_user('zztest-st-user@example.invalid');

    -- ════ A. security (unchanged from 0255) ════
    r := pg_temp.st_call(null, pg_temp.st_rpc('growth_season_spend', w1), true);
    tn := tn || text 'A anon cannot call growth_season_spend (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.st_call(usr, pg_temp.st_rpc('growth_season_spend', w1));
    tn := tn || text 'A a signed-in non-admin gets FORBIDDEN'; td := td || r::text; tp := tp || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.st_call(adm, format('select to_jsonb(count(*)) from public.growth__season_spend(%L::date, %L::date)', t, t));
    tn := tn || text 'A the private spend helper is not callable, even by an admin (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.st_call(adm, format('select to_jsonb(count(*)) from public.growth__offline_spend(%L::date, %L::date)', t, t));
    tn := tn || text 'A the private offline helper is not callable, even by an admin (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    select count(*) into n from pg_proc p
     where p.oid = 'public.growth_season_spend(jsonb)'::regprocedure and p.prosecdef and p.proconfig = array['search_path=""'];
    tn := tn || text 'A growth_season_spend: SECURITY DEFINER, search_path empty'; td := td || n::text; tp := tp || (n = 1);
    ok := has_function_privilege('authenticated', 'public.growth_season_spend(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_season_spend(jsonb)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__season_spend(date, date)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__offline_spend(date, date)', 'execute')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name in ('growth_season_spend', 'growth__season_spend', 'growth__offline_spend')
                         and grantee = 'PUBLIC');
    tn := tn || text 'A grants: the RPC for authenticated only, the helpers for no browser role, nothing for PUBLIC'; td := td || ok::text; tp := tp || ok;
    ok := pg_get_functiondef('public.growth_season_spend(jsonb)'::regprocedure) like '%(now() at time zone ''Asia/Kolkata'')::date%';
    tn := tn || text 'A "today" is the India date from the database clock, not a value from the request'; td := td || ok::text; tp := tp || ok;
    r := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w1 || '{"today":"2099-12-31"}'));
    tn := tn || text 'A a "today" sent by the browser is refused, not used'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: today');
    r := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', jsonb_build_object('from', t + 5, 'to', t - 2)));
    tn := tn || text 'A From after To is still refused (BAD_VALUE: to)'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: to');

    -- ════ baselines (before any fake row) ════
    b1 := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w1));
    b3 := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w3));
    b4 := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w4));
    b5 := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w5));
    bd := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', wd));

    -- ════ fixture ════
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZST Now', t - 3, t + 5) returning id into camp;
    insert into public.growth_ad_rows (ad_name, platform, campaign_id, live_date, spend) values
      ('ZZTEST ST AP', 'Meta',   camp, t - 3, 1),
      ('ZZTEST ST AY', 'Google', camp, t - 1, 10),
      ('ZZTEST ST AT', 'Meta',   camp, t,     100),
      ('ZZTEST ST AM', 'Meta',   camp, t + 1, 2000);
    insert into public.growth_influencers (name) values ('ZZTEST ST creator') returning id into infl;
    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, campaign_id) values
      (infl, 'Instagram Reel', t - 1, 40,    'Live',    camp),
      (infl, 'Instagram Reel', t,     500,   'Planned', camp),
      (infl, 'Instagram Reel', t + 1, 72000, 'Planned', camp);
    o1 := (pg_temp.st_call(adm, pg_temp.st_rpc('growth_offline_spend_save', jsonb_build_object(
            'channel', 'school_connect', 'date_from', t - 1, 'date_to', t + 1, 'amount', 3000, 'note', 'ZZTEST ST O1')))->>'id')::uuid;
    o2 := (pg_temp.st_call(adm, pg_temp.st_rpc('growth_offline_spend_save', jsonb_build_object(
            'channel', 'education_fair', 'date_from', t + 2, 'date_to', t + 4, 'amount', 900, 'note', 'ZZTEST ST O2')))->>'id')::uuid;
    o3 := (pg_temp.st_call(adm, pg_temp.st_rpc('growth_offline_spend_save', jsonb_build_object(
            'channel', 'education_fair', 'date_from', t - 1, 'date_to', t + 5, 'amount', 700, 'note', 'ZZTEST ST O3')))->>'id')::uuid;
    tn := tn || text 'B fixture: the three offline entries were saved through the RPC'; td := td || concat_ws(',', o1, o2, o3);
    tp := tp || (o1 is not null and o2 is not null and o3 is not null);

    -- ════ C. rows dated after today do not count ════
    r := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w1));
    s := pg_temp.st_diff(r, b1);
    tn := tn || text 'C t-2 .. t+5: ads 110 (tomorrow''s ₹2,000 left out) · influencers 40 (Planned posts left out) · school 2,000 · fair 200 · spend +2,350';
    td := td || s; tp := tp || (s = '2350.00/150.00/2200.00/110.00/40.00/2000.00/200.00');
    tn := tn || text 'C the answer still echoes the window asked for: from t-2, to t+5, locked false, no campaign';
    td := td || (r - 'by_channel' - 'manual' - 'by_mode')::text;
    tp := tp || (r->>'from' = (t - 2)::text and r->>'to' = (t + 5)::text and (r->>'locked')::boolean = false and r->>'campaign' is null);
    q := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w4));
    tn := tn || text 'C the days after today add nothing: t-2 .. t+5 gives the same amounts as t-2 .. t';
    td := td || format('%s vs %s', r->>'spend', q->>'spend');
    tp := tp || (r->'spend' = q->'spend' and r->'by_channel' = q->'by_channel' and r->'manual' = q->'manual' and r->'by_mode' = q->'by_mode');
    s := (select string_agg(k, ',' order by k) from jsonb_object_keys(r->'by_channel') k) || ' | '
      || (select string_agg(k, ',' order by k) from jsonb_object_keys(r->'manual') k) || ' | '
      || (select string_agg(k, ',' order by k) from jsonb_object_keys(r->'by_mode') k);
    tn := tn || text 'C the keys are unchanged: by_channel 5, manual 2, by_mode 2'; td := td || s;
    tp := tp || (s = 'ads,consultants,influencers,telegram,vedantu | education_fair,school_connect | offline,online');
    ok := (r->>'spend')::numeric = (r->'by_mode'->>'online')::numeric + (r->'by_mode'->>'offline')::numeric
      and (r->>'spend')::numeric = (select sum(v::numeric) from jsonb_each_text(r->'by_channel') e(k, v))
                                 + (select sum(v::numeric) from jsonb_each_text(r->'manual') e(k, v));
    tn := tn || text 'C spend = online + offline = by_channel + manual'; td := td || (r - 'from' - 'to' - 'locked' - 'campaign')::text; tp := tp || ok;

    r := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', wd));
    s := pg_temp.st_diff(r, bd);
    tn := tn || text 'C today only: ad 100 · Planned post 0 (Planned never counts) · school 1 of 3 days 1,000 · fair 1 of 7 days 100';
    td := td || s; tp := tp || (s = '1200.00/100.00/1100.00/100.00/0.00/1000.00/100.00');
    r := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', wt));
    tn := tn || text 'C tomorrow only: everything 0 (ad ₹2,000 and Planned post ₹72,000 are not spent yet), same keys';
    td := td || r::text; tp := tp || pg_temp.st_all_zero(r);

    -- ════ D. a window wholly after today ════
    r := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w2));
    tn := tn || text 'D t+1 .. t+10: spend 0 and every amount 0 (Consultants too), keys 5 / 2 / 2';
    td := td || r::text; tp := tp || pg_temp.st_all_zero(r);
    tn := tn || text 'D it still echoes the window asked for: from t+1, to t+10';
    td := td || format('%s .. %s', r->>'from', r->>'to'); tp := tp || (r->>'from' = (t + 1)::text and r->>'to' = (t + 10)::text);
    r := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w7));
    tn := tn || text 'D t+3 .. t+4 with an entry that began before today (O3): 0, never a negative amount';
    td := td || r::text; tp := tp || pg_temp.st_all_zero(r);

    -- ════ E. a past window is worked out exactly as before ════
    r := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w3));
    h := pg_temp.st_helpers(t - 10, t - 1);
    tn := tn || text 'E t-10 .. t-1: by_channel and manual equal the helpers over the whole window (the 0255 answer)';
    td := td || format('%s | %s', r->'by_channel', h->'by_channel');
    tp := tp || (r->'by_channel' = h->'by_channel' and r->'manual' = h->'manual');
    s := pg_temp.st_diff(r, b3);
    tn := tn || text 'E t-10 .. t-1: ads 11 · influencers 40 · school 1 of 3 days 1,000 · fair 1 of 7 days 100 · spend +1,151';
    td := td || s; tp := tp || (s = '1151.00/51.00/1100.00/11.00/40.00/1000.00/100.00');
    r := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w4));
    h := pg_temp.st_helpers(t - 2, t);
    tn := tn || text 'E a window that ends today: equal to the helpers over the whole window (today itself counts)';
    td := td || format('%s | %s', r->'by_channel', h->'by_channel');
    tp := tp || (r->'by_channel' = h->'by_channel' and r->'manual' = h->'manual');
    s := pg_temp.st_diff(r, b4);
    tn := tn || text 'E t-2 .. t: spend +2,350, the same numbers as t-2 .. t+5'; td := td || s;
    tp := tp || (s = '2350.00/150.00/2200.00/110.00/40.00/2000.00/200.00');

    -- ════ F. a campaign that ends after today stops at today ════
    r := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', jsonb_build_object('campaign_id', camp)));
    q := pg_temp.st_call(adm, pg_temp.st_rpc('growth_season_spend', w5));
    tn := tn || text 'F campaign t-3 .. t+5 = the dates t-3 .. t (same spend, by_channel, manual, by_mode)';
    td := td || format('%s vs %s', r->>'spend', q->>'spend');
    tp := tp || (r->'spend' = q->'spend' and r->'by_channel' = q->'by_channel' and r->'manual' = q->'manual' and r->'by_mode' = q->'by_mode');
    s := pg_temp.st_diff(r, b5);
    tn := tn || text 'F campaign: ads 111 · influencers 40 · school 2,000 · fair 200 · spend +2,351 (nothing from tomorrow on)';
    td := td || s; tp := tp || (s = '2351.00/151.00/2200.00/111.00/40.00/2000.00/200.00');
    tn := tn || text 'F the campaign answer still shows the campaign''s own dates, locked, with its name';
    td := td || (r - 'by_channel' - 'manual' - 'by_mode')::text;
    tp := tp || (r->>'from' = (t - 3)::text and r->>'to' = (t + 5)::text and (r->>'locked')::boolean and r->>'campaign' = 'ZZST Now');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_season_spend_till_today_tests();
