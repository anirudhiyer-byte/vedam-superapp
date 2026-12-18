-- Growth → Season Dashboard · Total Spend counts influencer posts only when Live · tests for migration 0257 — STAGING ONLY
--
-- How to run: apply 0257 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names). It refuses to run unless app_flags.environment = 'staging'.
-- Dates are relative to t = today in Asia/Kolkata. Staging holds real rows, so amounts are checked as a difference from
-- a baseline taken before the fake rows are made. The same day / status cases are in src/lib/growth/spend-rule.test.ts.
--
-- Fake rows are added one at a time; after each, the Season Dashboard spend for t-2 .. t+2 (as an admin) is checked as a
-- difference from the baseline, so every case is shown on its own (t = today IST):
--   1 Live    post t-1 ₹1,000        → counts            influencers +1,000
--   2 Planned post t-1 ₹72,000       → does not (S2)     still +1,000
--   3 Live    post t+1 ₹5,000        → does not (0256)   still +1,000
--   4 Live    post t-1 ₹9,000, Trash → does not          still +1,000
--   5 Live    post t   ₹200          → counts            +1,200
--   6 Ad, Paused, t-1 ₹300           → counts (ads keep their own status logic): ads +300, spend +1,500

create or replace function pg_temp.lp_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.lp_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.lp_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- the private helper's answer for a window as { channel: amount } (the test runs as the owner, so it may call it)
create or replace function pg_temp.lp_by(p_from date, p_to date)
returns jsonb language sql as $$
  select coalesce(jsonb_object_agg(s.channel, s.amount), '{}'::jsonb) from public.growth__season_spend(p_from, p_to) s
$$;

-- influencer spend of the Season Dashboard for window w (as user p_uid) minus the baseline answer b
create or replace function pg_temp.lp_infl(p_uid uuid, w jsonb, b jsonb)
returns numeric language sql as $$
  select (pg_temp.lp_call(p_uid, pg_temp.lp_rpc('growth_season_spend', w))->'by_channel'->>'influencers')::numeric
       - (b->'by_channel'->>'influencers')::numeric
$$;

create or replace function pg_temp.run_season_spend_live_posts_only_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  t date := (now() at time zone 'Asia/Kolkata')::date;
  adm uuid; usr uuid; infl uuid; camp uuid; r jsonb; r0 jsonb; h0 jsonb; s text; n bigint; ok boolean; x numeric;
  w jsonb;
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    w := jsonb_build_object('from', t - 2, 'to', t + 2);
    adm := pg_temp.lp_user('zztest-lp-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.lp_user('zztest-lp-user@example.invalid');

    -- ════ A. security (unchanged from 0225) ════
    r := pg_temp.lp_call(adm, format('select to_jsonb(count(*)) from public.growth__season_spend(%L::date, %L::date)', t, t));
    tn := tn || text 'A the private helper is still not callable, even by an admin (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.lp_call(null, pg_temp.lp_rpc('growth_season_spend', w), true);
    tn := tn || text 'A anon cannot call growth_season_spend (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.lp_call(usr, pg_temp.lp_rpc('growth_season_spend', w));
    tn := tn || text 'A a signed-in non-admin gets FORBIDDEN'; td := td || r::text; tp := tp || (r->>'message' = 'FORBIDDEN');
    select count(*) into n from pg_proc p
     where p.oid = 'public.growth__season_spend(date, date)'::regprocedure and p.prosecdef and p.proconfig = array['search_path=""'];
    tn := tn || text 'A growth__season_spend: SECURITY DEFINER, search_path empty'; td := td || n::text; tp := tp || (n = 1);
    ok := not has_function_privilege('anon', 'public.growth__season_spend(date, date)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__season_spend(date, date)', 'execute')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name = 'growth__season_spend' and grantee = 'PUBLIC');
    tn := tn || text 'A grants: the helper for no browser role, nothing for PUBLIC'; td := td || ok::text; tp := tp || ok;
    s := (select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.lp_by(t - 2, t + 2)) k);
    tn := tn || text 'A the helper still returns exactly the 5 channels'; td := td || coalesce(s, '');
    tp := tp || (s = 'ads,consultants,influencers,telegram,vedantu');

    -- ════ baseline (before any fake row) ════
    r0 := pg_temp.lp_call(adm, pg_temp.lp_rpc('growth_season_spend', w));
    h0 := pg_temp.lp_by(t + 1, t + 1);

    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZLP Now', t - 2, t + 2) returning id into camp;
    insert into public.growth_influencers (name) values ('ZZTEST LP creator') returning id into infl;

    -- ════ B. one case at a time ════
    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, campaign_id)
      values (infl, 'Instagram Reel', t - 1, 1000, 'Live', camp);
    x := pg_temp.lp_infl(adm, w, r0);
    tn := tn || text 'B1 a Live post dated yesterday counts (+1,000)'; td := td || x::text; tp := tp || (x = 1000);

    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, campaign_id)
      values (infl, 'Instagram Reel', t - 1, 72000, 'Planned', camp);
    x := pg_temp.lp_infl(adm, w, r0);
    tn := tn || text 'B2 a Planned post dated yesterday does not count (still +1,000, not +73,000)'; td := td || x::text; tp := tp || (x = 1000);

    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, campaign_id)
      values (infl, 'Instagram Reel', t + 1, 5000, 'Live', camp);
    x := pg_temp.lp_infl(adm, w, r0);
    tn := tn || text 'B3 a Live post dated tomorrow does not count (still +1,000, not +6,000)'; td := td || x::text; tp := tp || (x = 1000);

    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, campaign_id, deleted_at)
      values (infl, 'Instagram Reel', t - 1, 9000, 'Live', camp, now());
    x := pg_temp.lp_infl(adm, w, r0);
    tn := tn || text 'B4 a Live post in the Trash does not count (still +1,000, not +10,000)'; td := td || x::text; tp := tp || (x = 1000);

    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, campaign_id)
      values (infl, 'Instagram Reel', t, 200, 'Live', camp);
    x := pg_temp.lp_infl(adm, w, r0);
    tn := tn || text 'B5 a Live post dated today counts (+1,200)'; td := td || x::text; tp := tp || (x = 1200);

    insert into public.growth_ad_rows (ad_name, platform, campaign_id, live_date, spend, campaign_status)
      values ('ZZTEST LP A1', 'Meta', camp, t - 1, 300, 'Paused');
    r := pg_temp.lp_call(adm, pg_temp.lp_rpc('growth_season_spend', w));
    s := format('%s/%s/%s',
      round((r->'by_channel'->>'influencers')::numeric - (r0->'by_channel'->>'influencers')::numeric, 2),
      round((r->'by_channel'->>'ads')::numeric - (r0->'by_channel'->>'ads')::numeric, 2),
      round((r->>'spend')::numeric - (r0->>'spend')::numeric, 2));
    tn := tn || text 'B6 a Paused ad still counts (ads keep their own status logic): influencers +1,200 · ads +300 · spend +1,500';
    td := td || s; tp := tp || (s = '1200.00/300.00/1500.00');

    -- ════ C. the helper alone, a campaign, and the shape ════
    x := (pg_temp.lp_by(t + 1, t + 1)->>'influencers')::numeric - (h0->>'influencers')::numeric;
    tn := tn || text 'C the helper on tomorrow alone sees the Live post (5,000): the today limit stays in growth_season_spend (0256)';
    td := td || x::text; tp := tp || (x = 5000);
    s := (select string_agg(a.live_status || ':' || a.cost::int, ',' order by a.cost)
            from public.growth_infl_posts a where a.influencer_id = infl and a.deleted_at is null and a.live_status <> 'Live');
    tn := tn || text 'C the Planned post is still in the table (nothing hidden or removed)'; td := td || coalesce(s, ''); tp := tp || (s = 'Planned:72000');
    r := pg_temp.lp_call(adm, pg_temp.lp_rpc('growth_season_spend', jsonb_build_object('campaign_id', camp)));
    x := (r->'by_channel'->>'influencers')::numeric - (r0->'by_channel'->>'influencers')::numeric;
    tn := tn || text 'C the campaign (t-2 .. t+2) gives the same +1,200 for influencers (a campaign only sets the dates)';
    td := td || x::text; tp := tp || (x = 1200);
    ok := (r->>'spend')::numeric = (r->'by_mode'->>'online')::numeric + (r->'by_mode'->>'offline')::numeric
      and (select count(*) from jsonb_object_keys(r->'by_channel')) = 5;
    tn := tn || text 'C the answer keeps its shape: 5 channels, spend = online + offline'; td := td || (r - 'by_channel' - 'manual')::text; tp := tp || ok;

    -- ════ D. a change of status shows at once ════
    update public.growth_infl_posts set live_status = 'Live' where influencer_id = infl and live_status = 'Planned';
    x := pg_temp.lp_infl(adm, w, r0);
    tn := tn || text 'D when the Planned post is marked Live it counts (+73,200)'; td := td || x::text; tp := tp || (x = 73200);
    update public.growth_infl_posts set deleted_at = now() where influencer_id = infl and cost = 72000;
    x := pg_temp.lp_infl(adm, w, r0);
    tn := tn || text 'D moving it to the Trash takes it out again (+1,200)'; td := td || x::text; tp := tp || (x = 1200);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_season_spend_live_posts_only_tests();
