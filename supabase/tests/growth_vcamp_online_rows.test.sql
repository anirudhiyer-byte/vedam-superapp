-- Growth → VSAT Online Acq Report · tests for migration 0263: EVERY row counts online students only (STAGING ONLY)
--
-- How to run: apply 0263 on staging first, then paste this whole file into the staging SQL editor
-- or run it through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names), all dated July 2092 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
--
-- Campaign 2092-07-01 .. 2092-07-20, "today" = 2092-07-10.
--   Payments (registered before the window, so they are not leads of it):
--     ONLINE  o1 "paid" GGN 07-02 · o2 "Influencer" Pune 07-03 · o3 no source, no campus, TODAY · o10 "paid" Pune 07-08
--     OFFLINE o4 "School Connect" TODAY · o5 "education_fair" YESTERDAY · o6 "consultants" 07-05
--             o7 "paid" but paid through Elevate (partner) 07-06 · o8 lead "paid", application "schoolconnect" 07-04
--     outside: o9 online, paid 06-30 (before the campaign)
--   Leads registered in the window: l1 online GGN 07-08 · l2 School Connect Pune 07-08 · l3 online GGN TODAY ·
--     l4 School Connect GGN TODAY · l5 online Pune YESTERDAY · l6 education_fair Pune YESTERDAY
-- Expected: achievement 4/1/2/1 · today's payments 1 (o3) · yesterday's 0 (o5 is offline) · last 3 days 1 (o10) ·
--           today's leads 1 (l3) · yesterday's leads 1 (l5) · total leads 3 (l1, l3, l5).

create or replace function pg_temp.vo_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.vo_call(p_uid uuid, p_sql text)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  set local role authenticated;
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

-- a fake student: lead source p_src, campus p_campus, registered p_at; optional payment (provider) and application source
create or replace function pg_temp.vo_lead(p_tag text, p_src text, p_campus text, p_at timestamptz,
                                           p_paid_at timestamptz default null, p_provider text default 'simulated',
                                           p_app_src text default null)
returns uuid language plpgsql as $$
declare v uuid := pg_temp.vo_user('zztest-vo-' || p_tag || '@example.invalid');
begin
  delete from public.lead_manager where lead_id = v;   -- in case a sign-up trigger already made an empty row
  insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, campus_preference, created_at, user_registration_date)
  values (v, 'ZZTEST VO ' || p_tag, 'zz-vo-' || p_tag || '@example.invalid', p_src, p_campus, p_at, p_at);
  if p_paid_at is not null then
    insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
    values (v, p_paid_at, 'ZZTEST-VO-' || p_tag, p_provider, 'ZZTEST-VO-' || p_tag, 500, 'INR');
  end if;
  if p_app_src is not null then
    insert into public.application_manager (application_id, lead_id, application_no, registered_name, primary_utm_source)
    values ('ZZTEST-VO-' || p_tag, v, 'ZZVO' || p_tag, 'ZZTEST VO ' || p_tag, p_app_src);
  end if;
  return v;
end $$;

create or replace function pg_temp.vo_split(r jsonb, k text) returns text language sql as $$
  select format('%s/%s/%s/%s', r->'rows'->k->>'total', r->'rows'->k->>'ggn', r->'rows'->k->>'pune', r->'rows'->k->>'other') $$;

create or replace function pg_temp.run_vr_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; camp uuid; c_fut uuid; c_nod uuid; r jsonb; k text; alt int; bad text := '';
  gg constant text := 'Sushant University — Gurugram';
  pu constant text := 'Ajeenkya DY Patil University — Pune';
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    adm := pg_temp.vo_user('zztest-vo-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    insert into public.vsat_campaigns (name, campaign_start, campaign_end, exam_date, application_target)
      values ('ZZTEST VR Main', '2092-07-01', '2092-07-20', '2092-07-25', 10) returning id into camp;
    insert into public.vsat_campaigns (name, campaign_start, campaign_end, exam_date, application_target)
      values ('ZZTEST VR Future', '2092-08-01', '2092-08-20', '2092-08-25', 5) returning id into c_fut;
    insert into public.vsat_campaigns (name, campaign_start, campaign_end, exam_date)
      values ('ZZTEST VR NoDates', null, null, '2092-08-25') returning id into c_nod;
    perform set_config('vedam.allow_simulated_payments', 'on', true);

    perform pg_temp.vo_lead('o1',  'paid',           gg,   '2092-06-15 10:00+05:30', '2092-07-02 11:00+05:30');
    perform pg_temp.vo_lead('o2',  'Influencer',     pu,   '2092-06-15 10:00+05:30', '2092-07-03 11:00+05:30');
    perform pg_temp.vo_lead('o3',  null,             null, '2092-06-15 10:00+05:30', '2092-07-10 11:00+05:30');
    perform pg_temp.vo_lead('o10', 'paid',           pu,   '2092-06-15 10:00+05:30', '2092-07-08 11:00+05:30');
    perform pg_temp.vo_lead('o4',  'School Connect', gg,   '2092-06-15 10:00+05:30', '2092-07-10 12:00+05:30');
    perform pg_temp.vo_lead('o5',  'education_fair', pu,   '2092-06-15 10:00+05:30', '2092-07-09 11:00+05:30');
    perform pg_temp.vo_lead('o6',  'consultants',    gg,   '2092-06-15 10:00+05:30', '2092-07-05 11:00+05:30');
    perform pg_temp.vo_lead('o7',  'paid',           gg,   '2092-06-15 10:00+05:30', '2092-07-06 11:00+05:30', 'partner');
    perform pg_temp.vo_lead('o8',  'paid',           pu,   '2092-06-15 10:00+05:30', '2092-07-04 11:00+05:30', 'simulated', 'schoolconnect');
    perform pg_temp.vo_lead('o9',  'paid',           gg,   '2092-06-15 10:00+05:30', '2092-06-30 11:00+05:30');
    perform pg_temp.vo_lead('l1',  'paid',           gg,   '2092-07-08 10:00+05:30');
    perform pg_temp.vo_lead('l2',  'School Connect', pu,   '2092-07-08 11:00+05:30');
    perform pg_temp.vo_lead('l3',  'Influencer',     gg,   '2092-07-10 09:00+05:30');
    perform pg_temp.vo_lead('l4',  'School Connect', gg,   '2092-07-10 10:00+05:30');
    perform pg_temp.vo_lead('l5',  null,             pu,   '2092-07-09 10:00+05:30');
    perform pg_temp.vo_lead('l6',  'education_fair', pu,   '2092-07-09 11:00+05:30');

    r := public.growth__vcamp_data(camp, '2092-07-10');

    -- ════ A. every row is online only ════
    t_name := t_name || text 'A achievement = online paid o1 GGN, o2 Pune, o10 Pune, o3 other = 4/1/2/1';
    t_det := t_det || pg_temp.vo_split(r, 'achievement'); t_pass := t_pass || (pg_temp.vo_split(r, 'achievement') = '4/1/2/1');
    t_name := t_name || text 'A today''s payments = o3 only (o4 School Connect is offline) = 1/0/0/1';
    t_det := t_det || pg_temp.vo_split(r, 'today_pay'); t_pass := t_pass || (pg_temp.vo_split(r, 'today_pay') = '1/0/0/1');
    t_name := t_name || text 'A yesterday''s payments = 0 (o5 Education Fair is offline)';
    t_det := t_det || pg_temp.vo_split(r, 'yday_pay'); t_pass := t_pass || (pg_temp.vo_split(r, 'yday_pay') = '0/0/0/0');
    t_name := t_name || text 'A last 3 days (07-07..07-09) = o10 only (o5 is offline) = 1/0/1/0';
    t_det := t_det || pg_temp.vo_split(r, 'last3_pay'); t_pass := t_pass || (pg_temp.vo_split(r, 'last3_pay') = '1/0/1/0' and r->>'last3_valid' = 'true');
    t_name := t_name || text 'A today''s leads = l3 only (l4 School Connect is offline) = 1/1/0/0';
    t_det := t_det || pg_temp.vo_split(r, 'today_leads'); t_pass := t_pass || (pg_temp.vo_split(r, 'today_leads') = '1/1/0/0');
    t_name := t_name || text 'A yesterday''s leads = l5 only (l6 Education Fair is offline) = 1/0/1/0';
    t_det := t_det || pg_temp.vo_split(r, 'yday_leads'); t_pass := t_pass || (pg_temp.vo_split(r, 'yday_leads') = '1/0/1/0');
    t_name := t_name || text 'A total leads = l1, l3 GGN + l5 Pune (l2, l4, l6 offline) = 3/2/1/0';
    t_det := t_det || pg_temp.vo_split(r, 'total_leads'); t_pass := t_pass || (pg_temp.vo_split(r, 'total_leads') = '3/2/1/0');

    -- ════ B. one call over the campaign window = the rule applied to each row's own window ════
    for k in select unnest(array['achievement','today_pay','yday_pay','last3_pay','today_leads','yday_leads','total_leads']) loop
      select case k
        when 'achievement' then (select count(*) from public.growth__paid_rows('2092-07-01','2092-07-10') x where x.lead_id in (select m.lead_id from public.growth__season_mode_ids('2092-07-01','2092-07-10',null) m where m.stage='paid' and m.mode='online'))
        when 'today_pay'   then (select count(*) from public.growth__paid_rows('2092-07-10','2092-07-10') x where x.lead_id in (select m.lead_id from public.growth__season_mode_ids('2092-07-10','2092-07-10',null) m where m.stage='paid' and m.mode='online'))
        when 'yday_pay'    then (select count(*) from public.growth__paid_rows('2092-07-09','2092-07-09') x where x.lead_id in (select m.lead_id from public.growth__season_mode_ids('2092-07-09','2092-07-09',null) m where m.stage='paid' and m.mode='online'))
        when 'last3_pay'   then (select count(*) from public.growth__paid_rows('2092-07-07','2092-07-09') x where x.lead_id in (select m.lead_id from public.growth__season_mode_ids('2092-07-07','2092-07-09',null) m where m.stage='paid' and m.mode='online'))
        when 'today_leads' then (select count(*) from public.growth__lead_rows('2092-07-10','2092-07-10') x where x.lead_id in (select m.lead_id from public.growth__season_mode_ids('2092-07-10','2092-07-10',null) m where m.stage='leads' and m.mode='online'))
        when 'yday_leads'  then (select count(*) from public.growth__lead_rows('2092-07-09','2092-07-09') x where x.lead_id in (select m.lead_id from public.growth__season_mode_ids('2092-07-09','2092-07-09',null) m where m.stage='leads' and m.mode='online'))
        else                    (select count(*) from public.growth__lead_rows('2092-07-01','2092-07-10') x where x.lead_id in (select m.lead_id from public.growth__season_mode_ids('2092-07-01','2092-07-10',null) m where m.stage='leads' and m.mode='online'))
      end into alt;
      if alt <> (r->'rows'->k->>'total')::int then bad := bad || format('%s: %s vs %s; ', k, r->'rows'->k->>'total', alt); end if;
    end loop;
    t_name := t_name || text 'B every row equals the online rule applied to that row''s own window (one call is enough)';
    t_det := t_det || coalesce(nullif(bad, ''), 'all 7 match'); t_pass := t_pass || (bad = '');

    -- ════ C. unchanged ════
    t_name := t_name || text 'C campaign block and target unchanged (target 10, not over, today)';
    t_det := t_det || (r->'campaign')::text;
    t_pass := t_pass || ((r->'campaign'->>'application_target')::int = 10 and r->>'over' = 'false' and r->>'today' = '2092-07-10');
    t_name := t_name || text 'C same answer keys (7 rows), every row total = ggn + pune + other';
    t_det := t_det || (select string_agg(x, ',' order by x) from jsonb_object_keys(r->'rows') x);
    t_pass := t_pass || ((select string_agg(x, ',' order by x) from jsonb_object_keys(r->'rows') x)
                         = 'achievement,last3_pay,today_leads,today_pay,total_leads,yday_leads,yday_pay'
                         and (select count(*) from jsonb_each(r->'rows') e
                               where (e.value->>'total')::int = (e.value->>'ggn')::int + (e.value->>'pune')::int + (e.value->>'other')::int) = 7);

    -- ════ D. edges ════
    r := public.growth__vcamp_data(camp, '2092-07-25');
    t_name := t_name || text 'D ended campaign: online achievement 4 and total leads 3 stop at the end date; today / yesterday / last 3 days 0';
    t_det := t_det || r::text;
    t_pass := t_pass || (r->>'over' = 'true' and pg_temp.vo_split(r, 'achievement') = '4/1/2/1' and pg_temp.vo_split(r, 'total_leads') = '3/2/1/0'
                         and pg_temp.vo_split(r, 'today_pay') = '0/0/0/0' and pg_temp.vo_split(r, 'yday_pay') = '0/0/0/0'
                         and pg_temp.vo_split(r, 'last3_pay') = '0/0/0/0' and pg_temp.vo_split(r, 'today_leads') = '0/0/0/0'
                         and pg_temp.vo_split(r, 'yday_leads') = '0/0/0/0');
    r := public.growth__vcamp_data(camp, '2092-07-01');
    t_name := t_name || text 'D first day: nobody online yet, every row 0';
    t_det := t_det || r::text;
    t_pass := t_pass || ((select count(*) from jsonb_each(r->'rows') e where (e.value->>'total')::int = 0) = 7);
    r := public.growth__vcamp_data(c_fut, '2092-07-10');
    t_name := t_name || text 'D campaign that has not started: every row 0, no error';
    t_det := t_det || r::text;
    t_pass := t_pass || ((select count(*) from jsonb_each(r->'rows') e where (e.value->>'total')::int = 0) = 7 and r->>'over' = 'false');
    r := public.growth__vcamp_data(c_nod, '2092-07-10');
    t_name := t_name || text 'D campaign without dates: every row 0, no error';
    t_det := t_det || r::text;
    t_pass := t_pass || ((select count(*) from jsonb_each(r->'rows') e where (e.value->>'total')::int = 0) = 7);

    -- ════ E. security and fingerprint ════
    r := pg_temp.vo_call(adm, 'select public.growth__vcamp_data(gen_random_uuid(), ''2092-07-10'')');
    t_name := t_name || text 'E growth__vcamp_data is still not callable by a browser role';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.vo_call(adm, format('select public.growth_vcamp_report(%L::jsonb)', jsonb_build_object('campaign_id', camp)::text));
    t_name := t_name || text 'E the page RPC still works for an admin (real today: the 2092 campaign has not started = 0)';
    t_det := t_det || left(r::text, 160); t_pass := t_pass || (r->'campaign'->>'id' = camp::text and (r->'rows'->'achievement'->>'total')::int = 0);
    t_name := t_name || text 'E growth__vcamp_data: SECURITY DEFINER, search_path empty, closed to browsers, prosrc md5 = 0263 file';
    t_det := t_det || (select md5(p.prosrc) from pg_proc p where p.oid = 'public.growth__vcamp_data(uuid,date)'::regprocedure);
    t_pass := t_pass || (select p.prosecdef and p.proconfig @> array['search_path=""'] and md5(p.prosrc) = 'ff25857ca07b4fc3a83c56b52f7359ce'
                           and not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
                          from pg_proc p where p.oid = 'public.growth__vcamp_data(uuid,date)'::regprocedure);

    raise exception 'ZDONE';
  exception when others then
    if sqlerrm <> 'ZDONE' then
      t_name := t_name || text 'Z the test itself crashed'; t_pass := t_pass || false; t_det := t_det || (sqlstate || ' ' || sqlerrm);
    end if;
  end;
  return query select u.n, u.p, u.d from unnest(t_name, t_pass, t_det) u(n, p, d);
end $$;

select * from pg_temp.run_vr_tests();
