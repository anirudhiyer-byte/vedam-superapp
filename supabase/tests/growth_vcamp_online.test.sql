-- Growth → VSAT Online Acq Report · tests for migration 0259 (STAGING ONLY)
--
-- How to run: apply 0259 on staging first, then paste this whole file into the staging SQL editor
-- or run it through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names), all dated July 2091 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
--
-- Campaign 2091-07-01 .. 2091-07-20, "today" = 2091-07-10. Eight students paid inside the window:
--   ONLINE  o1 source "paid" (Paid Ads), GGN · o2 source "Influencer", Pune · o3 no source (Organic), no campus, paid today
--   OFFLINE o4 "School Connect" (paid today) · o5 "education_fair" (paid yesterday) · o6 "consultants"
--           o7 source "paid" but the fee came through Elevate (provider partner) · o8 lead "paid" but the application
--           source is "schoolconnect" (for payments the application's source wins)
-- Expected: achievement 3 (1 GGN / 1 Pune / 1 other). Since 0263 the other rows are online only too:
-- today's payments 1 (o3), yesterday's 0 and last 3 days 0 (o5 is offline), total leads 1 (l1; l2 is School Connect).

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

create or replace function pg_temp.run_vo_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; camp uuid; c_fut uuid; r jsonb; n_all int; n_on int; n_off int;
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
      values ('ZZTEST VO Main', '2091-07-01', '2091-07-20', '2091-07-25', 10) returning id into camp;
    insert into public.vsat_campaigns (name, campaign_start, campaign_end, exam_date, application_target)
      values ('ZZTEST VO Future', '2091-08-01', '2091-08-20', '2091-08-25', 5) returning id into c_fut;
    perform set_config('vedam.allow_simulated_payments', 'on', true);

    perform pg_temp.vo_lead('o1', 'paid',           gg,   '2091-06-15 10:00+05:30', '2091-07-02 11:00+05:30');
    perform pg_temp.vo_lead('o2', 'Influencer',     pu,   '2091-06-15 10:00+05:30', '2091-07-03 11:00+05:30');
    perform pg_temp.vo_lead('o3', null,             null, '2091-06-15 10:00+05:30', '2091-07-10 11:00+05:30');
    perform pg_temp.vo_lead('o4', 'School Connect', gg,   '2091-06-15 10:00+05:30', '2091-07-10 12:00+05:30');
    perform pg_temp.vo_lead('o5', 'education_fair', pu,  '2091-06-15 10:00+05:30', '2091-07-09 11:00+05:30');
    perform pg_temp.vo_lead('o6', 'consultants',    gg,   '2091-06-15 10:00+05:30', '2091-07-05 11:00+05:30');
    perform pg_temp.vo_lead('o7', 'paid',           gg,   '2091-06-15 10:00+05:30', '2091-07-06 11:00+05:30', 'partner');
    perform pg_temp.vo_lead('o8', 'paid',           pu,   '2091-06-15 10:00+05:30', '2091-07-04 11:00+05:30', 'simulated', 'schoolconnect');
    -- outside the window: an online student who paid before the campaign
    perform pg_temp.vo_lead('o9', 'paid',           gg,   '2091-06-15 10:00+05:30', '2091-06-30 11:00+05:30');
    -- two leads registered in the window (one online, one offline): since 0263 the lead rows count only l1 (online)
    perform pg_temp.vo_lead('l1', 'paid',           gg,   '2091-07-08 10:00+05:30');
    perform pg_temp.vo_lead('l2', 'School Connect', pu,   '2091-07-08 11:00+05:30');

    r := public.growth__vcamp_data(camp, '2091-07-10');

    -- ════ A. achievement = online only ════
    t_name := t_name || text 'A achievement counts only online paid: o1 Paid Ads GGN, o2 Influencer Pune, o3 Organic = 3/1/1/1';
    t_det := t_det || pg_temp.vo_split(r, 'achievement'); t_pass := t_pass || (pg_temp.vo_split(r, 'achievement') = '3/1/1/1');

    select count(*) into n_all from public.growth__paid_rows('2091-07-01', '2091-07-10');
    select count(*) filter (where m.mode = 'online'), count(*) filter (where m.mode = 'offline') into n_on, n_off
      from public.growth__season_mode_ids('2091-07-01', '2091-07-10', null) m where m.stage = 'paid';
    t_name := t_name || text 'A online + offline = every paid student of the window (8 = 3 + 5), and achievement = the online part';
    t_det := t_det || format('all %s, online %s, offline %s, achievement %s', n_all, n_on, n_off, r->'rows'->'achievement'->>'total');
    t_pass := t_pass || (n_all = 8 and n_on = 3 and n_off = 5 and (r->'rows'->'achievement'->>'total')::int = n_on);

    t_name := t_name || text 'A offline proof wins over an online source: o7 (Elevate payment) and o8 (application source School Connect) are out';
    t_det := t_det || (select string_agg(m.bucket, ',' order by m.bucket) from public.growth__season_mode_ids('2091-07-01', '2091-07-10', null) m
                        join public.lead_manager lm on lm.lead_id = m.lead_id
                       where m.stage = 'paid' and lm.registered_name in ('ZZTEST VO o7', 'ZZTEST VO o8'));
    t_pass := t_pass || ((select count(*) from public.growth__season_mode_ids('2091-07-01', '2091-07-10', null) m
                           join public.lead_manager lm on lm.lead_id = m.lead_id
                          where m.stage = 'paid' and m.mode = 'offline' and lm.registered_name in ('ZZTEST VO o7', 'ZZTEST VO o8')) = 2);

    -- ════ B. since 0263 the other rows are online only too (owner, 19 Dec) ════
    t_name := t_name || text 'B today''s payments count online only: o3 = 1 (o4 School Connect is offline)';
    t_det := t_det || pg_temp.vo_split(r, 'today_pay'); t_pass := t_pass || ((r->'rows'->'today_pay'->>'total')::int = 1);
    t_name := t_name || text 'B yesterday''s payments count online only: o5 is offline = 0';
    t_det := t_det || pg_temp.vo_split(r, 'yday_pay'); t_pass := t_pass || ((r->'rows'->'yday_pay'->>'total')::int = 0);
    t_name := t_name || text 'B last 3 days (07-07..07-09) count online only: o5 is offline = 0';
    t_det := t_det || pg_temp.vo_split(r, 'last3_pay'); t_pass := t_pass || ((r->'rows'->'last3_pay'->>'total')::int = 0 and r->>'last3_valid' = 'true');
    t_name := t_name || text 'B total leads in the window count online only: l1 = 1 (l2 School Connect is offline)';
    t_det := t_det || pg_temp.vo_split(r, 'total_leads'); t_pass := t_pass || ((r->'rows'->'total_leads'->>'total')::int = 1);
    t_name := t_name || text 'B campaign block and target unchanged (target 10, not over)';
    t_det := t_det || (r->'campaign')::text;
    t_pass := t_pass || ((r->'campaign'->>'application_target')::int = 10 and r->>'over' = 'false' and r->>'today' = '2091-07-10');
    t_name := t_name || text 'B same answer keys as before (7 rows)';
    t_det := t_det || (select string_agg(k, ',' order by k) from jsonb_object_keys(r->'rows') k);
    t_pass := t_pass || ((select string_agg(k, ',' order by k) from jsonb_object_keys(r->'rows') k)
                         = 'achievement,last3_pay,today_leads,today_pay,total_leads,yday_leads,yday_pay');

    -- ════ C. edges ════
    r := public.growth__vcamp_data(camp, '2091-07-25');
    t_name := t_name || text 'C ended campaign: achievement stops at the end date and is still online only (3)';
    t_det := t_det || pg_temp.vo_split(r, 'achievement'); t_pass := t_pass || ((r->'rows'->'achievement'->>'total')::int = 3 and r->>'over' = 'true');
    r := public.growth__vcamp_data(c_fut, '2091-07-10');
    t_name := t_name || text 'C campaign that has not started: achievement 0, no error';
    t_det := t_det || pg_temp.vo_split(r, 'achievement'); t_pass := t_pass || (pg_temp.vo_split(r, 'achievement') = '0/0/0/0');
    r := public.growth__vcamp_data(camp, '2091-07-01');
    t_name := t_name || text 'C first day of the campaign: nobody paid online yet = 0';
    t_det := t_det || pg_temp.vo_split(r, 'achievement'); t_pass := t_pass || (pg_temp.vo_split(r, 'achievement') = '0/0/0/0');

    -- ════ D. security and fingerprint ════
    r := pg_temp.vo_call(adm, 'select public.growth__vcamp_data(gen_random_uuid(), ''2091-07-10'')');
    t_name := t_name || text 'D growth__vcamp_data is still not callable by a browser role';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.vo_call(adm, format('select public.growth_vcamp_report(%L::jsonb)', jsonb_build_object('campaign_id', camp)::text));
    t_name := t_name || text 'D the page RPC still works for an admin (real today: 2091 campaign has not started = 0)';
    t_det := t_det || left(r::text, 160); t_pass := t_pass || (r->'campaign'->>'id' = camp::text and (r->'rows'->'achievement'->>'total')::int = 0);
    t_name := t_name || text 'D growth__vcamp_data: SECURITY DEFINER, search_path empty, prosrc md5 = 0263 file';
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

select * from pg_temp.run_vo_tests();
