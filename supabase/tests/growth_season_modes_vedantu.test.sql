-- Growth → Season Dashboard · Online vs Offline · Telegram in Influencer, Vedantu bucket · tests for migration 0254 — STAGING ONLY
--
-- How to run: apply 0254 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names, zzsv* UTMs), dated 2096 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
-- Every count is checked as a difference from a baseline taken before the fake rows are made.
-- A result is written "influencer/paid_ads/vedantu/other_products/organic|school_connect/education_fair/consultant/other_offline".
--
-- Fake students (window = March 2096). "src" is the lead's utm_source.
--   V1  src telegram                                      → influencer
--   V2  src "Tele Gram" (spaces / case are ignored)       → influencer
--   V3  UTM = link of a live Telegram row, paid           → influencer (leads, paid)
--   V4  UTM = link of a Telegram row in the Trash         → organic
--   V5  src vedantu, paid                                 → vedantu (leads, paid)
--   V6  src "VEDANTU"                                     → vedantu
--   V7  UTM = link of a live Vedantu row                  → vedantu
--   V8  UTM = link of a Vedantu row in the Trash          → organic
--   V9  UTM = link of a live Influencer post AND a live Vedantu row → influencer (Influencer comes first)
--   V10 UTM = link of a live Ads row AND a live Vedantu row          → paid_ads (Ads comes before Vedantu)
--   V11 src School Connect, UTM also on a live Telegram row?  no: src schoolconnect → school_connect (offline first)
--   V12 staff (@vedam.org), src telegram                  → not a lead
-- March:  leads 4/1/3/0/2|1/0/0/0 = 11 · paid 1/0/1/0/0|0/0/0/0 = 2

create or replace function pg_temp.sv_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- a fake lead: source p_src (medium zzmed, campaign "zz sv"), registered 2096-03-05
create or replace function pg_temp.sv_lead(p_n int, p_src text, p_email text default null)
returns uuid language plpgsql as $$
declare u uuid := pg_temp.sv_user('zztest-sv-' || p_n || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, utm_medium, utm_campaign, created_at, user_registration_date)
  values (u, 'ZZTEST SV ' || p_n, coalesce(p_email, 'zzsv-' || p_n || '@example.invalid'), p_src, 'zzmed', 'zz sv',
          '2096-03-05 12:00+05:30', '2096-03-05 12:00+05:30')
  on conflict (lead_id) do update set registered_email = excluded.registered_email, utm_source = excluded.utm_source,
    utm_medium = excluded.utm_medium, utm_campaign = excluded.utm_campaign, created_at = excluded.created_at,
    user_registration_date = excluded.user_registration_date;
  return u;
end $$;

create or replace function pg_temp.sv_pay(p_uid uuid, p_n int)
returns void language sql as $$
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_uid, '2096-03-06 12:00+05:30', 'ZZ0254-' || p_n, 'simulated', 'ZZ0254-' || p_n, 500, 'INR');
$$;

create or replace function pg_temp.sv_link(p_src text)
returns text language sql as $$ select 'https://zz.invalid/?utm_source=' || p_src || '&utm_medium=zzmed&utm_campaign=zz%20sv' $$;

create or replace function pg_temp.sv_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.sv_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- the 9 buckets of (a − b) for a stage, "5 online | 4 offline"
create or replace function pg_temp.sv_sig(a jsonb, b jsonb, p_stage text)
returns text language sql as $$
  select string_agg(((x.e->>p_stage)::bigint - (y.e->>p_stage)::bigint)::text, case when x.i = 6 then '|' else '/' end order by x.i)
    from jsonb_array_elements(a->'buckets') with ordinality x(e, i)
    join jsonb_array_elements(b->'buckets') with ordinality y(e, i) on y.i = x.i
$$;

create or replace function pg_temp.run_season_modes_vedantu_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; usr uuid; r jsonb; r0 jsonb; q jsonb; f0 jsonb; f1 jsonb; s text; ok boolean; n bigint;
  l uuid[] := '{}'; infl uuid; camp uuid; i int;
  mar jsonb := '{"from":"2096-03-01","to":"2096-03-31"}'::jsonb;
  srcs text[] := array['telegram', 'Tele Gram', 'zzsv1', 'zzsv2', 'vedantu', 'VEDANTU', 'zzsv3', 'zzsv4', 'zzsv5', 'zzsv6',
                       'School Connect', 'telegram'];
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.sv_user('zztest-sv-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.sv_user('zztest-sv-user@example.invalid');

    -- ════ A. security (unchanged by 0254) ════
    r := pg_temp.sv_call(null, pg_temp.sv_rpc('growth_season_modes', mar), true);
    tn := tn || text 'A anon cannot call growth_season_modes (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sv_call(usr, pg_temp.sv_rpc('growth_season_modes', mar));
    tn := tn || text 'A a signed-in non-admin gets FORBIDDEN'; td := td || r::text; tp := tp || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.sv_call(adm, 'select to_jsonb(count(*)) from public.growth__season_mode_ids(date ''2096-03-01'', date ''2096-03-31'', null)');
    tn := tn || text 'A the private helper is not callable, even by an admin (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    select count(*) into n from pg_proc p
     where p.oid in ('public.growth_season_modes(jsonb)'::regprocedure, 'public.growth__season_modes(date, date, date)'::regprocedure,
                     'public.growth__season_mode_ids(date, date, date)'::regprocedure)
       and p.prosecdef and p.proconfig = array['search_path=""'];
    tn := tn || text 'A the three functions: SECURITY DEFINER, search_path empty'; td := td || n::text; tp := tp || (n = 3);
    ok := has_function_privilege('authenticated', 'public.growth_season_modes(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_season_modes(jsonb)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__season_modes(date, date, date)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__season_mode_ids(date, date, date)', 'execute')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name in ('growth_season_modes', 'growth__season_modes', 'growth__season_mode_ids')
                         and grantee = 'PUBLIC');
    tn := tn || text 'A grants: the RPC is for authenticated only, the helpers for no browser role, nothing for PUBLIC'; td := td || ok::text; tp := tp || ok;
    r := pg_temp.sv_call(adm, pg_temp.sv_rpc('growth_season_modes', mar || '{"bucket":"vedantu"}'));
    tn := tn || text 'A an unknown key is refused'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: bucket');

    -- ════ baseline ════
    r0 := pg_temp.sv_call(adm, pg_temp.sv_rpc('growth_season_modes', mar));
    f0 := pg_temp.sv_call(adm, pg_temp.sv_rpc('growth_season_funnel', mar || '{"mode":"online"}'));
    s := (select string_agg((e->>'mode') || ':' || (e->>'bucket'), ',' order by x.ord) from jsonb_array_elements(r0->'buckets') with ordinality x(e, ord));
    tn := tn || text 'C the answer has the 9 buckets in order, vedantu (Online) after paid_ads, also when empty'; td := td || coalesce(s, r0::text);
    tp := tp || (s = 'online:influencer,online:paid_ads,online:vedantu,online:other_products,online:organic,'
                     'offline:school_connect,offline:education_fair,offline:consultant,offline:other_offline');

    -- ════ fixture ════
    for i in 1..12 loop
      l := l || pg_temp.sv_lead(i, srcs[i], case when i = 12 then 'zzsv-12@VEDAM.org' end);
    end loop;
    perform pg_temp.sv_pay(l[3], 3);
    perform pg_temp.sv_pay(l[5], 5);

    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZSV Mar', '2096-03-01', '2096-03-31') returning id into camp;
    insert into public.growth_tg_rows (influencer_name, utm_link, campaign_id, cpl, cpa) values ('ZZTEST SV T1', pg_temp.sv_link('zzsv1'), camp, 10, 100);
    insert into public.growth_tg_rows (influencer_name, utm_link, campaign_id, cpl, cpa, deleted_at)
      values ('ZZTEST SV T2', pg_temp.sv_link('zzsv2'), camp, 10, 100, now());
    insert into public.growth_vd_rows (channel, utm_link, live_date, video_spend, cpa) values
      ('ZZTEST SV D1', pg_temp.sv_link('zzsv3'), '2096-03-02', 100, 0),
      ('ZZTEST SV D3', pg_temp.sv_link('zzsv5'), '2096-03-02', 100, 0),
      ('ZZTEST SV D4', pg_temp.sv_link('zzsv6'), '2096-03-02', 100, 0);
    insert into public.growth_vd_rows (channel, utm_link, live_date, video_spend, cpa, deleted_at)
      values ('ZZTEST SV D2', pg_temp.sv_link('zzsv4'), '2096-03-02', 100, 0, now());
    insert into public.growth_influencers (name) values ('ZZTEST SV creator') returning id into infl;
    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, utm_link)
      values (infl, 'Instagram Reel', '2096-03-02', 100, 'Live', pg_temp.sv_link('zzsv5'));
    insert into public.growth_ad_rows (ad_name, platform, live_date, spend, utm_link)
      values ('ZZTEST SV A1', 'Meta', '2096-03-02', 100, pg_temp.sv_link('zzsv6'));

    -- ════ D. the buckets ════
    q := pg_temp.sv_call(adm, pg_temp.sv_rpc('growth_season_modes', mar));
    s := pg_temp.sv_sig(q, r0, 'leads');
    tn := tn || text 'D leads: Telegram (V1–V3) + V9 → influencer 4 · V10 paid_ads · Vedantu (V5–V7) 3 · Trash rows (V4, V8) organic · V11 school_connect · staff not counted';
    td := td || coalesce(s, q::text); tp := tp || (s = '4/1/3/0/2|1/0/0/0');
    s := pg_temp.sv_sig(q, r0, 'paid');
    tn := tn || text 'D paid: V3 (Telegram UTM) influencer · V5 (src vedantu) vedantu'; td := td || coalesce(s, q::text); tp := tp || (s = '1/0/1/0/0|0/0/0/0');

    select string_agg(m.bucket, ',' order by m.bucket) into s
      from public.growth__season_mode_ids('2096-03-01', '2096-03-31', null) m where m.stage = 'leads' and m.lead_id in (l[9], l[10]);
    tn := tn || text 'D priority: Influencer before Vedantu (V9), Ads before Vedantu (V10)'; td := td || coalesce(s, '-');
    tp := tp || (s = 'influencer,paid_ads');

    select count(*) into n from public.growth__season_mode_ids('2096-03-01', '2096-03-31', null) m
     where m.lead_id = any (l[1:10]) and m.mode <> 'online';
    tn := tn || text 'D every Telegram / Vedantu student stays Online'; td := td || n::text; tp := tp || (n = 0);

    -- ════ E. Online / Offline totals and the Online funnel do not move because of the new bucket ════
    f1 := pg_temp.sv_call(adm, pg_temp.sv_rpc('growth_season_funnel', mar || '{"mode":"online"}'));
    ok := ((f1->'steps'->0->>'n')::bigint - (f0->'steps'->0->>'n')::bigint) =
          (select sum((x.e->>'leads')::bigint - (y.e->>'leads')::bigint)
             from jsonb_array_elements(q->'buckets') with ordinality x(e, i)
             join jsonb_array_elements(r0->'buckets') with ordinality y(e, i) on y.i = x.i where x.e->>'mode' = 'online');
    tn := tn || text 'E Online funnel leads = the five Online buckets added up (10)'; td := td || coalesce(f1::text, '-'); tp := tp || coalesce(ok, false);

    -- ════ F. a Telegram row that goes to the Trash takes its students back to organic ════
    update public.growth_tg_rows set deleted_at = now() where campaign_id = camp and deleted_at is null;
    q := pg_temp.sv_call(adm, pg_temp.sv_rpc('growth_season_modes', mar));
    s := pg_temp.sv_sig(q, r0, 'leads');
    tn := tn || text 'F Telegram row in the Trash: V3 → organic (V1, V2 stay influencer by source)'; td := td || coalesce(s, q::text);
    tp := tp || (s = '3/1/3/0/3|1/0/0/0');

    -- ════ G. reading writes nothing ════
    select (select count(*) from public.lead_manager) + (select count(*) from public.vsat_payments) into n;
    perform pg_temp.sv_call(adm, pg_temp.sv_rpc('growth_season_modes', mar));
    tn := tn || text 'G reading changes no row'; td := td || n::text;
    tp := tp || (n = (select count(*) from public.lead_manager) + (select count(*) from public.vsat_payments));

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_season_modes_vedantu_tests();
