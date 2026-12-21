-- Growth → VSAT Online Acq Report → Source-wise performance (online) · tests for migration 0265 (STAGING ONLY)
--
-- How to run: apply 0265 on staging first, then paste this whole file into the staging SQL editor
-- or run it through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names), all dated April 2093 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
--
-- Campaign 2093-04-01 .. 2093-04-20, "today" = 2093-04-10 (so the window is 04-01 .. 04-10).
-- A student's UTM is source <tag> / medium zzmed / campaign "zz vs"; a listing row's link carries the same triple.
--
-- Listing rows
--   Influencer posts  zzig1  Instagram Reel, Live, 04-02, 1000        zzyt1  YouTube Shorts, Live, 04-03, 2000
--                     zzyt2  YouTube - Dedicated, PLANNED, 04-04, 5000 (students still match; its cost is not spend)
--                     zzig9  Instagram Story, Live, 04-15, 700 (after today: not spend)
--                     zzdup  on TWO posts: Instagram Reel PLANNED 04-01 and YouTube Shorts LIVE 04-05, 300 → the Live one wins
--   Telegram rows     zztg1 · zzyt1 (same link as a YouTube post) · zzmt (same link as a Meta ad); CPL 10, CPA 100
--   Ads rows          zzg1 Google 04-02 400 · zzm1 Meta 04-03 600 · zzmt Meta 04-04 50 · zzm2 Meta 04-05 999 DELETED
--   Vedantu row       zzvd1 04-02, video 100, CPA 50
--
-- Students registered in the window (04-05) and the row they must land in (stage leads):
--   s1 zzig1 → instagram        s2 zzyt1 → youtube (post beats Telegram)   s3 zzyt2 → youtube   s4 zzdup → youtube
--   s5 zztg1 → telegram         s6 "telegram" → telegram                   s7 "Influencer" → infl_unmatched
--   s8 zzg1 → google            s9 zzm1 → meta                             s10 "paid" → ads_unmatched
--   s11 zzmt → telegram (Telegram beats Ads, as in 0254)                   s12 zzvd1 → vedantu  s13 "vedantu" → vedantu
--   s14 "College Predictor" · s15 "codesprint" · s16 "bootcamp" · s17 "PYQs" → the four product rows
--   s18 zzother + a live referral invite → referral    s19 zzother + a CANCELLED invite → organic   s20 no source → organic
--   s21 "School Connect" → offline, not in the table   s22 zzig1 but @vedam.org → not counted
--   s23 zzig1 + a live referral invite → instagram (Referral only takes students of the Organic bucket)
--   s25 zzother as a lead (organic), application source "paid" → as PAID it is ads_unmatched (bucket is per stage)
-- Not leads of the window: s24 zzg1, registered 03-20, paid 04-06 → paid google · s26 zzg1, registered 03-20, paid 04-12 (after today)
-- Paid in the window: s1, s5, s8, s12, s18, s24, s25.   Enrolled in the window: s8.
--
-- Expected  leads 22: instagram 2, youtube 3, telegram 3, infl_unmatched 1, google 1, meta 1, ads_unmatched 1, vedantu 2,
--                     college_predictor 1, codesprint 1, bootcamp 1, pyq 1, referral 1, organic 3
--           paid 7:   instagram 1, telegram 1, google 2, ads_unmatched 1, vedantu 1, referral 1
--           enrolled 1: google
--           spend:    instagram 1000, youtube 2300, google 400, meta 650; vedantu and telegram = growth__season_spend

create or replace function pg_temp.vs_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- runs p_sql as a browser would (role authenticated with p_uid, or anon); returns the result or {sqlstate, message}
create or replace function pg_temp.vs_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.vs_link(p_src text)
returns text language sql as $$ select 'https://zz.invalid/?utm_source=' || p_src || '&utm_medium=zzmed&utm_campaign=zz%20vs' $$;

-- a fake student: source p_src, registered p_at; optional payment day, application source, email
create or replace function pg_temp.vs_lead(p_tag text, p_src text, p_at timestamptz, p_paid_at timestamptz default null,
                                           p_app_src text default null, p_email text default null)
returns uuid language plpgsql as $$
declare v uuid := pg_temp.vs_user('zztest-vs-' || p_tag || '@example.invalid');
begin
  delete from public.lead_manager where lead_id = v;   -- in case a sign-up trigger already made an empty row
  insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, utm_medium, utm_campaign, created_at, user_registration_date)
  values (v, 'ZZTEST VS ' || p_tag, coalesce(p_email, 'zz-vs-' || p_tag || '@example.invalid'), p_src, 'zzmed', 'zz vs', p_at, p_at);
  if p_paid_at is not null then
    insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
    values (v, p_paid_at, 'ZZTEST-VS-' || p_tag, 'simulated', 'ZZTEST-VS-' || p_tag, 500, 'INR');
  end if;
  if p_app_src is not null then
    insert into public.application_manager (application_id, lead_id, application_no, registered_name, primary_utm_source)
    values ('ZZTEST-VS-' || p_tag, v, 'ZZVS' || p_tag, 'ZZTEST VS ' || p_tag, p_app_src);
  end if;
  return v;
end $$;

-- a referral invite bound to a friend (status as given)
create or replace function pg_temp.vs_invite(p_referrer uuid, p_friend uuid, p_n int, p_status text)
returns void language plpgsql as $$
declare v_c uuid;
begin
  insert into public.vsat_coupons (code, amount) values ('ZZVSREF' || p_n, 100) returning id into v_c;
  insert into public.referral_invites (referrer_id, friend_name, friend_email, token, coupon_id, coupon_code, discount_amount, expires_at, status, friend_user_id)
  values (p_referrer, 'ZZTEST VS friend ' || p_n, 'zz-vs-friend-' || p_n || '@example.invalid', md5('zzvs-invite-' || p_n), v_c, 'ZZVSREF' || p_n,
          100, now() + interval '30 days', p_status, p_friend);
end $$;

-- "leads/paid/enrolled" of one row of the answer ('missing' when the row is not there)
create or replace function pg_temp.vs_row(r jsonb, k text) returns text language sql as $$
  select coalesce((select format('%s/%s/%s', e->>'leads', e->>'paid', e->>'enrolled') from jsonb_array_elements(r->'rows') e where e->>'key' = k), 'missing') $$;
create or replace function pg_temp.vs_spend(r jsonb, k text) returns numeric language sql as $$
  select (select (e->>'spend')::numeric from jsonb_array_elements(r->'rows') e where e->>'key' = k) $$;

create or replace function pg_temp.run_vs_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; grow uuid; plain uuid; refr uuid; infl uuid; camp uuid; c_fut uuid; c_nod uuid; c_zero uuid;
  s uuid[] := array_fill(null::uuid, array[26]);
  r jsonb; q jsonb; rep jsonb; x text; n int; n2 int; bad text := ''; rc record; a numeric; b numeric;
  d0 constant date := '2093-04-01'; d1 constant date := '2093-04-10';
  reg constant timestamptz := '2093-04-05 12:00+05:30'; old constant timestamptz := '2093-03-20 12:00+05:30';
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;

    adm   := pg_temp.vs_user('zztest-vs-admin@example.invalid');
    grow  := pg_temp.vs_user('zztest-vs-growth@example.invalid');
    plain := pg_temp.vs_user('zztest-vs-plain@example.invalid');
    refr  := pg_temp.vs_user('zztest-vs-referrer@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin'), (grow, 'growth');
    insert into public.referral_referrers (user_id, kind, code) values (refr, 'applicant', 'ZZVSRFAA');

    insert into public.vsat_campaigns (name, campaign_start, campaign_end, exam_date, application_target)
      values ('ZZTEST VS Main', d0, '2093-04-20', '2093-04-25', 10) returning id into camp;
    insert into public.vsat_campaigns (name, campaign_start, campaign_end, exam_date, application_target)
      values ('ZZTEST VS Future', '2093-08-01', '2093-08-20', '2093-08-25', 5) returning id into c_fut;
    insert into public.vsat_campaigns (name, campaign_start, campaign_end, exam_date)
      values ('ZZTEST VS NoDates', null, null, '2093-08-25') returning id into c_nod;
    insert into public.vsat_campaigns (name, campaign_start, campaign_end, exam_date)
      values ('ZZTEST VS Zero', '2093-06-01', '2093-06-10', '2093-06-15') returning id into c_zero;
    perform set_config('vedam.allow_simulated_payments', 'on', true);

    -- listing rows
    insert into public.growth_influencers (name) values ('ZZTEST VS creator') returning id into infl;
    insert into public.growth_infl_posts (influencer_id, platform, live_date, cost, live_status, utm_link) values
      (infl, 'Instagram Reel',      '2093-04-02', 1000, 'Live',    pg_temp.vs_link('zzig1')),
      (infl, 'YouTube Shorts',      '2093-04-03', 2000, 'Live',    pg_temp.vs_link('zzyt1')),
      (infl, 'YouTube - Dedicated', '2093-04-04', 5000, 'Planned', pg_temp.vs_link('zzyt2')),
      (infl, 'Instagram Story',     '2093-04-15',  700, 'Live',    pg_temp.vs_link('zzig9')),
      (infl, 'Instagram Reel',      '2093-04-01',    0, 'Planned', pg_temp.vs_link('zzdup')),
      (infl, 'YouTube Shorts',      '2093-04-05',  300, 'Live',    pg_temp.vs_link('zzdup'));
    insert into public.growth_tg_rows (influencer_name, utm_link, campaign_id, cpl, cpa) values
      ('ZZTEST VS T1', pg_temp.vs_link('zztg1'), camp, 10, 100),
      ('ZZTEST VS T2', pg_temp.vs_link('zzyt1'), camp, 10, 100),
      ('ZZTEST VS T3', pg_temp.vs_link('zzmt'),  camp, 10, 100);
    insert into public.growth_ad_rows (ad_name, platform, live_date, spend, utm_link) values
      ('ZZTEST VS G1', 'Google', '2093-04-02', 400, pg_temp.vs_link('zzg1')),
      ('ZZTEST VS M1', 'Meta',   '2093-04-03', 600, pg_temp.vs_link('zzm1')),
      ('ZZTEST VS MT', 'Meta',   '2093-04-04',  50, pg_temp.vs_link('zzmt'));
    insert into public.growth_ad_rows (ad_name, platform, live_date, spend, utm_link, deleted_at)
      values ('ZZTEST VS M2', 'Meta', '2093-04-05', 999, pg_temp.vs_link('zzm2'), now());
    insert into public.growth_vd_rows (channel, utm_link, live_date, video_spend, cpa)
      values ('ZZTEST VS D1', pg_temp.vs_link('zzvd1'), '2093-04-02', 100, 50);

    -- students
    s[1]  := pg_temp.vs_lead('1',  'zzig1',             reg, '2093-04-06 11:00+05:30');
    s[2]  := pg_temp.vs_lead('2',  'zzyt1',             reg);
    s[3]  := pg_temp.vs_lead('3',  'zzyt2',             reg);
    s[4]  := pg_temp.vs_lead('4',  'zzdup',             reg);
    s[5]  := pg_temp.vs_lead('5',  'zztg1',             reg, '2093-04-08 11:00+05:30');
    s[6]  := pg_temp.vs_lead('6',  'telegram',          reg);
    s[7]  := pg_temp.vs_lead('7',  'Influencer',        reg);
    s[8]  := pg_temp.vs_lead('8',  'zzg1',              reg, '2093-04-07 11:00+05:30');
    s[9]  := pg_temp.vs_lead('9',  'zzm1',              reg);
    s[10] := pg_temp.vs_lead('10', 'paid',              reg);
    s[11] := pg_temp.vs_lead('11', 'zzmt',              reg);
    s[12] := pg_temp.vs_lead('12', 'zzvd1',             reg, '2093-04-08 12:00+05:30');
    s[13] := pg_temp.vs_lead('13', 'vedantu',           reg);
    s[14] := pg_temp.vs_lead('14', 'College Predictor', reg);
    s[15] := pg_temp.vs_lead('15', 'codesprint',        reg);
    s[16] := pg_temp.vs_lead('16', 'bootcamp',          reg);
    s[17] := pg_temp.vs_lead('17', 'PYQs',              reg);
    s[18] := pg_temp.vs_lead('18', 'zzother',           reg, '2093-04-09 11:00+05:30');
    s[19] := pg_temp.vs_lead('19', 'zzother',           reg);
    s[20] := pg_temp.vs_lead('20', null,                reg);
    s[21] := pg_temp.vs_lead('21', 'School Connect',    reg);
    s[22] := pg_temp.vs_lead('22', 'zzig1',             reg, null, null, 'zz-vs-22@vedam.org');
    s[23] := pg_temp.vs_lead('23', 'zzig1',             reg);
    s[24] := pg_temp.vs_lead('24', 'zzg1',              old, '2093-04-06 12:00+05:30');
    s[25] := pg_temp.vs_lead('25', 'zzother',           reg, '2093-04-07 12:00+05:30', 'paid');
    s[26] := pg_temp.vs_lead('26', 'zzg1',              old, '2093-04-12 12:00+05:30');
    -- s8 is enrolled on 04-09
    insert into public.application_manager (application_id, lead_id, application_no, registered_name, enrollment_stage, enrollment_paid_at)
      values ('ZZTEST-VS-8', s[8], 'ZZVS8', 'ZZTEST VS 8', 'approved', '2093-04-09 12:00+05:30');
    perform pg_temp.vs_invite(refr, s[18], 1, 'signed_up');
    perform pg_temp.vs_invite(refr, s[19], 2, 'cancelled');
    perform pg_temp.vs_invite(refr, s[23], 3, 'signed_up');

    r   := public.growth__vcamp_sources_data(camp, d1);
    rep := public.growth__vcamp_data(camp, d1);

    -- ════ A. who may call it ════
    q := pg_temp.vs_call(null, 'select public.growth_vcamp_sources(''{}''::jsonb)', true);
    t_name := t_name || text 'A anon cannot call growth_vcamp_sources'; t_det := t_det || q::text; t_pass := t_pass || (q->>'sqlstate' = '42501');
    q := pg_temp.vs_call(plain, 'select public.growth_vcamp_sources(''{}''::jsonb)');
    t_name := t_name || text 'A a signed-in user who is not admin / growth is FORBIDDEN'; t_det := t_det || q::text; t_pass := t_pass || (q->>'message' = 'FORBIDDEN');
    q := pg_temp.vs_call(adm, format('select public.growth_vcamp_sources(%L::jsonb)', jsonb_build_object('campaign_id', camp)));
    t_name := t_name || text 'A an admin gets the table (campaign, window, rows, total)'; t_det := t_det || left(q::text, 160);
    t_pass := t_pass || (q->'campaign'->>'id' = camp::text and jsonb_typeof(q->'rows') = 'array' and q ? 'total' and q ? 'window');
    q := pg_temp.vs_call(grow, format('select public.growth_vcamp_sources(%L::jsonb)', jsonb_build_object('campaign_id', camp)));
    t_name := t_name || text 'A a Growth member gets it too (same rule as the report)'; t_det := t_det || left(q::text, 80);
    t_pass := t_pass || (q->'campaign'->>'id' = camp::text);
    t_name := t_name || text 'A the four helpers cannot be called by a browser; anon has nothing';
    t_det := t_det || text 'see test';
    t_pass := t_pass || (not has_function_privilege('authenticated', 'public.growth__vcamp_source_ids(date, date)', 'execute')
                     and not has_function_privilege('authenticated', 'public.growth__vcamp_source_spend(date, date)', 'execute')
                     and not has_function_privilege('authenticated', 'public.growth__vcamp_product_leads(date, date)', 'execute')
                     and not has_function_privilege('authenticated', 'public.growth__vcamp_sources_data(uuid, date)', 'execute')
                     and not has_function_privilege('anon', 'public.growth_vcamp_sources(jsonb)', 'execute')
                     and has_function_privilege('authenticated', 'public.growth_vcamp_sources(jsonb)', 'execute'));
    t_name := t_name || text 'A all five functions are SECURITY DEFINER with search_path empty';
    select count(*) into n from pg_proc p where p.pronamespace = 'public'::regnamespace
       and p.proname in ('growth_vcamp_sources', 'growth__vcamp_sources_data', 'growth__vcamp_source_ids', 'growth__vcamp_source_spend', 'growth__vcamp_product_leads')
       and p.prosecdef and p.proconfig @> array['search_path=""'];
    t_det := t_det || n::text; t_pass := t_pass || (n = 5);

    -- ════ B. bad input ════
    q := pg_temp.vs_call(adm, 'select public.growth_vcamp_sources(''{"campaign_id":"abc"}''::jsonb)');
    t_name := t_name || text 'B a bad campaign id is refused cleanly'; t_det := t_det || q::text; t_pass := t_pass || (q->>'message' = 'BAD_VALUE: campaign_id');
    q := pg_temp.vs_call(adm, 'select public.growth_vcamp_sources(''{"campaign_id":12}''::jsonb)');
    t_name := t_name || text 'B a campaign id that is not text is refused'; t_det := t_det || q::text; t_pass := t_pass || (q->>'message' = 'BAD_VALUE: campaign_id');
    q := pg_temp.vs_call(adm, 'select public.growth_vcamp_sources(''{"campaign_id":"00000000-0000-4000-8000-000000000000"}''::jsonb)');
    t_name := t_name || text 'B an unknown campaign is NOT_FOUND'; t_det := t_det || q::text; t_pass := t_pass || (q->>'message' = 'NOT_FOUND');
    q := pg_temp.vs_call(adm, 'select public.growth_vcamp_sources(''{"from":"2093-01-01"}''::jsonb)');
    t_name := t_name || text 'B unknown keys are refused (no way to pass dates)'; t_det := t_det || q::text; t_pass := t_pass || (q->>'message' = 'UNKNOWN_KEY: from');
    q := pg_temp.vs_call(adm, 'select public.growth_vcamp_sources(''[]''::jsonb)');
    t_name := t_name || text 'B a non-object request is refused'; t_det := t_det || q::text; t_pass := t_pass || (q->>'message' = 'BAD_REQUEST');
    q := pg_temp.vs_call(adm, 'select public.growth_vcamp_sources(''{"campaign_id":"x''''; select 1; --"}''::jsonb)');
    t_name := t_name || text 'B SQL text in the id is only a bad value'; t_det := t_det || q::text;
    t_pass := t_pass || (q->>'message' = 'BAD_VALUE: campaign_id');
    q := pg_temp.vs_call(adm, 'select public.growth_vcamp_sources(null)');
    t_name := t_name || text 'B no request body opens the default campaign (the same one as the report)';
    x := (pg_temp.vs_call(adm, 'select public.growth_vcamp_report(null)'))->'campaign'->>'id';
    t_det := t_det || format('%s vs report %s', q->'campaign'->>'id', x); t_pass := t_pass || (q->'campaign'->>'id' is not distinct from x);

    -- ════ C. the rows ════
    for rc in select * from (values
        ('instagram', '2/1/0'), ('youtube', '3/0/0'), ('telegram', '3/1/0'), ('infl_unmatched', '1/0/0'),
        ('google', '1/2/1'), ('meta', '1/0/0'), ('ads_unmatched', '1/1/0'), ('vedantu', '2/1/0'),
        ('college_predictor', '1/0/0'), ('codesprint', '1/0/0'), ('bootcamp', '1/0/0'), ('pyq', '1/0/0'),
        ('referral', '1/1/0'), ('organic', '3/0/0')) v(k, want)
    loop
      t_name := t_name || format('C row %s = leads/paid/enrolled %s', rc.k, rc.want);
      t_det := t_det || pg_temp.vs_row(r, rc.k); t_pass := t_pass || (pg_temp.vs_row(r, rc.k) = rc.want);
    end loop;
    t_name := t_name || text 'C rows come in the fixed order; "not matched" rows only because they have students; no empty optional row';
    select string_agg(e->>'key', ',' order by o) into x from jsonb_array_elements(r->'rows') with ordinality t(e, o);
    t_det := t_det || x;
    t_pass := t_pass || (x = 'instagram,youtube,telegram,infl_unmatched,google,meta,ads_unmatched,vedantu,college_predictor,codesprint,bootcamp,pyq,referral,organic');
    t_name := t_name || text 'C tie-breaks: s2 (post + Telegram row) youtube, s4 (two posts) the Live one, s11 (Telegram + Ads) telegram, s23 (referred, Instagram link) instagram';
    select string_agg(i.src_row, ',' order by array_position(array[s[2], s[4], s[11], s[23]], i.lead_id)) into x
      from public.growth__vcamp_source_ids(d0, d1) i where i.stage = 'leads' and i.lead_id in (s[2], s[4], s[11], s[23]);
    t_det := t_det || x; t_pass := t_pass || (x = 'youtube,youtube,telegram,instagram');
    t_name := t_name || text 'C the row is decided per stage: s25 is organic as a lead and ads_unmatched as paid';
    select string_agg(i.stage || ':' || i.src_row, ',' order by i.stage) into x from public.growth__vcamp_source_ids(d0, d1) i where i.lead_id = s[25];
    t_det := t_det || x; t_pass := t_pass || (x = 'leads:organic,paid:ads_unmatched');
    t_name := t_name || text 'C offline (s21), staff (s22) and a payment after today (s26) are not in the table';
    select count(*) into n from public.growth__vcamp_source_ids(d0, d1) i where i.lead_id in (s[21], s[22], s[26]);
    t_det := t_det || n::text; t_pass := t_pass || (n = 0);

    -- ════ D. the table partitions the students of the page ════
    t_name := t_name || text 'D no student is in two rows of the same stage';
    select count(*) into n from (select i.stage, i.lead_id from public.growth__vcamp_source_ids(d0, d1) i group by 1, 2 having count(*) > 1) z;
    t_det := t_det || n::text; t_pass := t_pass || (n = 0);
    t_name := t_name || text 'D sum of Paid Apps = the Achievement card (7); sum of Leads on NPF = Total leads (22)';
    t_det := t_det || format('paid %s vs %s · leads %s vs %s', r->'total'->>'paid', rep->'rows'->'achievement'->>'total', r->'total'->>'leads', rep->'rows'->'total_leads'->>'total');
    t_pass := t_pass || ((r->'total'->>'paid')::int = 7 and (r->'total'->>'leads')::int = 22
                     and r->'total'->>'paid' = rep->'rows'->'achievement'->>'total' and r->'total'->>'leads' = rep->'rows'->'total_leads'->>'total');
    t_name := t_name || text 'D the Total row is the sum of the rows shown (leads, paid, enrolled, spend, Total Leads, MQL)';
    select format('%s/%s/%s/%s/%s/%s', sum((e->>'leads')::int), sum((e->>'paid')::int), sum((e->>'enrolled')::int), sum((e->>'spend')::numeric),
                  coalesce(sum((e->>'total_leads')::int), 0), coalesce(sum((e->>'mql')::int), 0)) into x from jsonb_array_elements(r->'rows') e;
    t_det := t_det || x;
    t_pass := t_pass || (x = format('%s/%s/%s/%s/%s/%s', r->'total'->>'leads', r->'total'->>'paid', r->'total'->>'enrolled', (r->'total'->>'spend')::numeric,
                                    r->'total'->>'total_leads', r->'total'->>'mql'));
    t_name := t_name || text 'D enrolled = the online enrolled students of the window (Season Dashboard rule): s8';
    select count(*) into n from public.growth__season_mode_ids(d0, d1, null) m where m.stage = 'enrolled' and m.mode = 'online';
    t_det := t_det || format('%s vs %s', r->'total'->>'enrolled', n); t_pass := t_pass || ((r->'total'->>'enrolled')::int = n and n = 1);
    t_name := t_name || text 'D every student stays inside its Season Dashboard bucket (influencer / paid_ads / vedantu / other_products / organic)';
    select count(*) into n from public.growth__vcamp_source_ids(d0, d1) i
     where i.bucket is distinct from case when i.src_row in ('instagram', 'youtube', 'infl_other', 'telegram', 'infl_unmatched') then 'influencer'
                                          when i.src_row in ('google', 'meta', 'ads_other', 'ads_unmatched') then 'paid_ads'
                                          when i.src_row = 'vedantu' then 'vedantu'
                                          when i.src_row in ('college_predictor', 'codesprint', 'bootcamp', 'pyq') then 'other_products'
                                          else 'organic' end;
    t_det := t_det || n::text; t_pass := t_pass || (n = 0);
    t_name := t_name || text 'D per bucket and stage, paid / enrolled counts = growth__season_mode_ids online';
    select count(*) into n from (
      select m.stage, m.bucket, count(*) c from public.growth__season_mode_ids(d0, d1, null) m where m.mode = 'online' and m.stage <> 'leads' group by 1, 2
      except
      select i.stage, i.bucket, count(*) from public.growth__vcamp_source_ids(d0, d1) i where i.stage <> 'leads' group by 1, 2) z;
    t_det := t_det || n::text; t_pass := t_pass || (n = 0);

    -- every real campaign of staging: the sums equal the report (leads, paid), each on its own window
    bad := ''; n := 0;
    for rc in select c.id, c.name from public.vsat_campaigns c where c.campaign_start is not null and c.campaign_end is not null and c.name not like 'ZZTEST VS%' loop
      n := n + 1;
      q := public.growth__vcamp_sources_data(rc.id, (now() at time zone 'Asia/Kolkata')::date);
      rep := public.growth__vcamp_data(rc.id, (now() at time zone 'Asia/Kolkata')::date);
      if q->'total'->>'paid' is distinct from rep->'rows'->'achievement'->>'total' or q->'total'->>'leads' is distinct from rep->'rows'->'total_leads'->>'total' then
        bad := bad || format('%s: paid %s vs %s, leads %s vs %s; ', rc.name, q->'total'->>'paid', rep->'rows'->'achievement'->>'total', q->'total'->>'leads', rep->'rows'->'total_leads'->>'total');
      end if;
    end loop;
    t_name := t_name || text 'D on every existing staging campaign: sum Paid = Achievement and sum Leads = Total leads';
    t_det := t_det || format('%s campaigns; %s', n, coalesce(nullif(bad, ''), 'all equal')); t_pass := t_pass || (bad = '' and n >= 1);

    -- ════ E. spend ════
    t_name := t_name || text 'E Instagram 1000 (Planned and after-today posts are not spend), YouTube 2300, Google 400, Meta 650 (deleted ad is not spend)';
    x := format('%s/%s/%s/%s', pg_temp.vs_spend(r, 'instagram'), pg_temp.vs_spend(r, 'youtube'), pg_temp.vs_spend(r, 'google'), pg_temp.vs_spend(r, 'meta'));
    t_det := t_det || x;
    t_pass := t_pass || (pg_temp.vs_spend(r, 'instagram') = 1000 and pg_temp.vs_spend(r, 'youtube') = 2300
                     and pg_temp.vs_spend(r, 'google') = 400 and pg_temp.vs_spend(r, 'meta') = 650);
    t_name := t_name || text 'E per channel the spend equals growth__season_spend for the same window (influencers, ads, vedantu, telegram)';
    select format('%s/%s/%s/%s', (select s2.amount from public.growth__season_spend(d0, d1) s2 where s2.channel = 'influencers'),
                  (select s2.amount from public.growth__season_spend(d0, d1) s2 where s2.channel = 'ads'),
                  (select s2.amount from public.growth__season_spend(d0, d1) s2 where s2.channel = 'vedantu'),
                  (select s2.amount from public.growth__season_spend(d0, d1) s2 where s2.channel = 'telegram')) into x;
    t_det := t_det || format('table %s/%s/%s/%s · season %s', pg_temp.vs_spend(r, 'instagram') + pg_temp.vs_spend(r, 'youtube'),
                             pg_temp.vs_spend(r, 'google') + pg_temp.vs_spend(r, 'meta'), pg_temp.vs_spend(r, 'vedantu'), pg_temp.vs_spend(r, 'telegram'), x);
    t_pass := t_pass || (x = format('%s/%s/%s/%s', pg_temp.vs_spend(r, 'instagram') + pg_temp.vs_spend(r, 'youtube'),
                                    pg_temp.vs_spend(r, 'google') + pg_temp.vs_spend(r, 'meta'), pg_temp.vs_spend(r, 'vedantu'), pg_temp.vs_spend(r, 'telegram')));
    t_name := t_name || text 'E Vedantu 150 (100 + CPA 50 × 1 payment), Telegram 130 (3 leads × 10 + 1 payment × 100)';
    x := format('%s/%s', pg_temp.vs_spend(r, 'vedantu'), pg_temp.vs_spend(r, 'telegram'));
    t_det := t_det || x; t_pass := t_pass || (pg_temp.vs_spend(r, 'vedantu') = 150 and pg_temp.vs_spend(r, 'telegram') = 130);
    t_name := t_name || text 'E rows without a stored spend have spend null (shown as a dash): products, referral, organic, not-matched rows';
    select count(*) into n from jsonb_array_elements(r->'rows') e
     where e->>'key' in ('college_predictor', 'codesprint', 'bootcamp', 'pyq', 'referral', 'organic', 'infl_unmatched', 'ads_unmatched') and jsonb_typeof(e->'spend') = 'null';
    t_det := t_det || n::text; t_pass := t_pass || (n = 8);
    t_name := t_name || text 'E Total: spend = sum of known spend; spend_leads / spend_paid / spend_enrolled count only rows that have a spend';
    t_det := t_det || format('%s · %s/%s/%s', r->'total'->>'spend', r->'total'->>'spend_leads', r->'total'->>'spend_paid', r->'total'->>'spend_enrolled');
    t_pass := t_pass || ((r->'total'->>'spend')::numeric = 1000 + 2300 + 400 + 650 + 150 + 130
                     and r->'total'->>'spend_leads' = '12' and r->'total'->>'spend_paid' = '5' and r->'total'->>'spend_enrolled' = '1');
    -- real data: the same equality on every existing campaign
    bad := ''; n := 0;
    for rc in select c.id, c.name, c.campaign_start f, least((now() at time zone 'Asia/Kolkata')::date, c.campaign_end) t
                from public.vsat_campaigns c where c.campaign_start is not null and c.campaign_end is not null and c.name not like 'ZZTEST VS%' loop
      n := n + 1;
      select coalesce(sum(s2.amount), 0) into a from public.growth__season_spend(rc.f, rc.t) s2 where s2.channel in ('ads', 'influencers', 'vedantu', 'telegram');
      b := (public.growth__vcamp_sources_data(rc.id, (now() at time zone 'Asia/Kolkata')::date)->'total'->>'spend')::numeric;
      if a <> b then bad := bad || format('%s: %s vs %s; ', rc.name, b, a); end if;
    end loop;
    t_name := t_name || text 'E on every existing staging campaign: total spend = growth__season_spend (ads + influencers + vedantu + telegram)';
    t_det := t_det || format('%s campaigns; %s', n, coalesce(nullif(bad, ''), 'all equal')); t_pass := t_pass || (bad = '' and n >= 1);

    -- ════ F. Total Leads / MQL (product rows only) ════
    t_name := t_name || text 'F only the four product rows carry Total Leads / MQL; every other row has null';
    select count(*) filter (where jsonb_typeof(e->'total_leads') = 'number' and jsonb_typeof(e->'mql') = 'number'),
           count(*) filter (where jsonb_typeof(e->'total_leads') = 'null' and jsonb_typeof(e->'mql') = 'null')
      into n, n2 from jsonb_array_elements(r->'rows') e;
    t_det := t_det || format('%s with, %s without', n, n2); t_pass := t_pass || (n = 4 and n2 = 10);
    -- College Predictor (0012 rule): two profiles created in the window, one of them MQL
    update public.profiles set utm_medium = 'College Predictor', stream = 'PCM', grad_year = 2026, created_at = '2093-04-06 10:00+05:30' where id = s[14];
    update public.profiles set utm_medium = 'College Predictor', stream = 'PCB', grad_year = 2026, created_at = '2093-04-06 10:00+05:30' where id = s[15];
    update public.profiles set utm_medium = 'College Predictor', stream = 'PCM', grad_year = 2026, created_at = '2093-04-11 10:00+05:30' where id = s[16];
    select format('%s/%s', d.total_leads, d.mql) into x from public.growth__vcamp_product_leads(d0, d1) d where d.src_row = 'college_predictor';
    t_name := t_name || text 'F College Predictor: 2 profiles in the window, 1 MQL (PCM + 2026); one created after today is not counted';
    t_det := t_det || x; t_pass := t_pass || (x = '2/1');
    -- Bootcamp / Codesprint / PYQs: the same numbers as dash_product_leads (as an admin) on the largest real window
    bad := '';
    for rc in select * from (values ('bootcamp'), ('codesprint'), ('pyq')) v(k) loop
      q := pg_temp.vs_call(adm, format('select to_jsonb(d) from public.dash_product_leads(%L, %L::timestamptz, %L::timestamptz) d',
                                       rc.k, '2026-10-20 00:00+05:30', '2026-12-01 00:00+05:30'));
      select format('%s/%s', coalesce(d.total_leads, 0), coalesce(d.mql, 0)) into x
        from (select 1) one left join public.growth__vcamp_product_leads('2026-10-20', '2026-11-30') d on d.src_row = rc.k;
      if x is distinct from format('%s/%s', q->>'leads', q->>'mql') then bad := bad || format('%s: %s vs %s/%s; ', rc.k, x, q->>'leads', q->>'mql'); end if;
    end loop;
    t_name := t_name || text 'F Bootcamp / Codesprint / PYQs sign-ups and MQL = dash_product_leads for 20 Oct – 30 Nov 2026';
    t_det := t_det || coalesce(nullif(bad, ''), 'all equal'); t_pass := t_pass || (bad = '');

    -- ════ G. empty cases ════
    q := public.growth__vcamp_sources_data(c_zero, '2093-06-05');
    t_name := t_name || text 'G a campaign with no students: the 12 fixed rows, every count 0, spend 0, no optional row';
    t_det := t_det || format('%s rows · total %s', jsonb_array_length(q->'rows'), q->'total');
    t_pass := t_pass || (jsonb_array_length(q->'rows') = 12 and (q->'total'->>'leads')::int = 0 and (q->'total'->>'paid')::int = 0
                     and (q->'total'->>'enrolled')::int = 0 and (q->'total'->>'spend')::numeric = 0 and (q->'window'->>'open')::boolean);
    q := public.growth__vcamp_sources_data(c_fut, d1);
    t_name := t_name || text 'G a campaign that has not started: all 0 and window.open = false';
    t_det := t_det || format('%s · total %s', q->'window', q->'total');
    t_pass := t_pass || ((q->'window'->>'open')::boolean = false and (q->'total'->>'leads')::int = 0 and (q->'total'->>'paid')::int = 0 and (q->'total'->>'spend')::numeric = 0);
    q := public.growth__vcamp_sources_data(c_nod, d1);
    t_name := t_name || text 'G a campaign without dates: no window, no rows';
    t_det := t_det || q::text; t_pass := t_pass || (jsonb_typeof(q->'window') = 'null' and q->'rows' = '[]'::jsonb and q->'campaign'->>'id' = c_nod::text);
    q := public.growth__vcamp_sources_data(camp, '2093-05-30');
    t_name := t_name || text 'G after the campaign ended the window stops at campaign_end (04-20): the late post (700) and s26''s payment now count';
    t_det := t_det || format('to %s · instagram %s · paid %s', q->'window'->>'to', pg_temp.vs_spend(q, 'instagram'), q->'total'->>'paid');
    t_pass := t_pass || (q->'window'->>'to' = '2093-04-20' and pg_temp.vs_spend(q, 'instagram') = 1700 and (q->'total'->>'paid')::int = 8);

    -- ════ H. nothing personal leaves; fingerprints ════
    t_name := t_name || text 'H the answer carries no name, email or phone (only keys, counts, amounts, the campaign)';
    t_det := t_det || (position('ZZTEST VS ' in (r - 'campaign')::text) > 0 or position('@' in r::text) > 0)::text;
    t_pass := t_pass || (position('ZZTEST VS ' in (r - 'campaign')::text) = 0 and position('@' in r::text) = 0);
    t_name := t_name || text 'H function bodies = the 0265 file';
    select string_agg(left(md5(p.prosrc), 8), ' ' order by p.proname) into x from pg_proc p where p.pronamespace = 'public'::regnamespace
       and p.proname in ('growth_vcamp_sources', 'growth__vcamp_sources_data', 'growth__vcamp_source_ids', 'growth__vcamp_source_spend', 'growth__vcamp_product_leads');
    t_det := t_det || x; t_pass := t_pass || (x = '78c1d3e8 40968b81 a7359d19 56b494c4 90e76beb');

    raise exception 'ZDONE';
  exception when others then
    if sqlerrm <> 'ZDONE' then
      t_name := t_name || text 'Z the test itself crashed'; t_pass := t_pass || false; t_det := t_det || (sqlstate || ' ' || sqlerrm);
    end if;
  end;
  return query select u.n, u.p, u.d from unnest(t_name, t_pass, t_det) u(n, p, d);
end $$;

select * from pg_temp.run_vs_tests();
