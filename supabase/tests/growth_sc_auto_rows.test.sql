-- Growth → School Connect · Listing rows made automatically from Elevate pushes (migration 0205) · STAGING ONLY
--
-- How to run: apply 0205 on staging, then paste this whole file into the staging SQL editor (or the Supabase MCP) in ONE call.
-- Returns one row per test: test | pass | detail. Everything is rolled back at the end (ZDONE).
-- Fake data only (partner "zztest-ar", zzar-* schools, ZZAR campaigns in 2092). Refuses to run unless app_flags.environment = 'staging'.
-- growth_schoolconnect.test.sql (0146) and growth_sc_source_alias.test.sql (0197) must still pass as well.

-- one fake Elevate push (a pending partner_leads row with its own phone)
create or replace function pg_temp.gar_push(p_n int, p_source text, p_medium text, p_campaign text, p_at timestamptz)
returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into public.partner_leads (partner, name, phone, utm_source, utm_medium, utm_campaign, created_at)
  values ('zztest-ar', 'ZZTEST AR ' || p_n, '90000920' || lpad(p_n::text, 2, '0'), p_source, p_medium, p_campaign, p_at)
  returning id into v;
  return v;
end $$;

create or replace function pg_temp.gar_signup(p_tag text, p_primary text, p_signup timestamptz)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid(); v_email text := 'zztest-ar-' || p_tag || '@example.invalid';
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (u, v_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name, utm_primary, utm_source, utm_medium, utm_campaign, created_at)
  values (u, v_email, 'ZZTEST ' || p_tag, p_primary, split_part(p_primary, '/', 1),
          nullif(split_part(p_primary, '/', 2), ''), nullif(split_part(p_primary, '/', 3), ''), p_signup)
  on conflict (id) do update set email = excluded.email, utm_primary = excluded.utm_primary, utm_source = excluded.utm_source,
    utm_medium = excluded.utm_medium, utm_campaign = excluded.utm_campaign, created_at = excluded.created_at;
  return u;
end $$;

create or replace function pg_temp.gar_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

-- live / all rows and "seen" notes of one session key
create or replace function pg_temp.gar_n(p_key text)
returns text language sql as $$
  select (select count(*) from public.growth_sc_rows where utm_key = p_key and deleted_at is null) || ' live / '
      || (select count(*) from public.growth_sc_rows where utm_key = p_key) || ' rows / '
      || (select count(*) from public.growth_sc_auto_seen where utm_key = p_key) || ' seen'
$$;

create or replace function pg_temp.run_gar_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; usr uuid; r jsonb; r1 jsonb; x jsonb; a record; s text; s2 text; n int; n2 int; c1 uuid; c2 uuid; c3 uuid;
  rA uuid; rC uuid; rD uuid;
  kA text := 'school connect/zzar-school-a/zzar-bdm';
  kB text := 'school connect/zzar-school-b/zzar-bdm';
  kC text := 'school connect/zzar-school-c/zzar-bdm';
  kD text := 'school connect/zzar-school-d/zzar-bdm';
  kE text := 'school connect/zzar-school-e/zzar-bdm';
  kN text := 'school connect/zzar-school-n';
  kS text := 'school connect/zzar school s/zzar-bdm';
  lA text := 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzar-school-a&utm_campaign=zzar-bdm';
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where app_flags.key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    adm := pg_temp.gar_signup('admin', 'direct', now());
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.gar_signup('user', 'direct', now());
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZAR Mar', '2092-03-01', '2092-03-31') returning id into c1;
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZAR May', '2092-05-01', '2092-05-31') returning id into c2;

    -- ════ A. security ════
    r := pg_temp.gar_call(null, 'select public.growth__auto_sc_sync()', true);
    tn := tn || text 'A anon cannot run the job function'; td := td || (r::text); tp := tp || coalesce(r->>'sqlstate' = '42501', false);
    r := pg_temp.gar_call(adm, 'select public.growth__auto_sc_sync()');
    tn := tn || text 'A a signed-in user (even an admin) cannot run it from the browser'; td := td || (r::text); tp := tp || coalesce(r->>'sqlstate' = '42501', false);
    select count(*) into n from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'growth__auto_sc_sync'
       and p.prosecdef and p.proconfig = array['search_path=""']
       and not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
       and not has_function_privilege('public', p.oid, 'execute');
    tn := tn || text 'A the function is SECURITY DEFINER, empty search_path, no browser access'; td := td || (n::text); tp := tp || (n = 1);
    r := pg_temp.gar_call(null, 'select to_jsonb(count(*)) from public.growth_sc_auto_seen', true);
    x := pg_temp.gar_call(usr, 'select to_jsonb(count(*)) from public.growth_sc_auto_seen');
    tn := tn || text 'A anon and signed-in users cannot read growth_sc_auto_seen'; td := td || (r::text || ' ' || x::text);
    tp := tp || coalesce(r->>'sqlstate' = '42501' and x->>'sqlstate' = '42501', false);
    select count(*) into n from unnest(array['anon', 'authenticated']) ro, unnest(array['select', 'insert', 'update', 'delete']) pr
     where has_table_privilege(ro, 'public.growth_sc_auto_seen', pr);
    select count(*) into n2 from pg_policies where schemaname = 'public' and tablename = 'growth_sc_auto_seen';
    tn := tn || text 'A the table has RLS on, no policies, no browser grants';
    td := td || ('grants=' || n || ' policies=' || n2 || ' rls=' || (select relrowsecurity from pg_class where oid = 'public.growth_sc_auto_seen'::regclass));
    tp := tp || (n = 0 and n2 = 0 and (select relrowsecurity from pg_class where oid = 'public.growth_sc_auto_seen'::regclass));
    select count(*) into n from pg_constraint where conrelid = 'public.growth_sc_auto_seen'::regclass and contype = 'f';
    tn := tn || text 'A no foreign key to growth_sc_rows (the trash purge must keep working)'; td := td || (n::text); tp := tp || (n = 0);
    if exists (select 1 from pg_extension where extname = 'pg_cron') then
      execute $q$select schedule || ' | ' || command from cron.job where jobname = 'growth-sc-auto-sync'$q$ into s;
      tn := tn || text 'A the job is scheduled every 15 minutes'; td := td || coalesce(s, '(no job)');
      tp := tp || coalesce(s = '*/15 * * * * | select public.growth__auto_sc_sync()', false);
    end if;

    -- ════ fake pushes (2092) ════
    perform pg_temp.gar_push(1, 'school connect', repeat('z', 2100), 'zzar-bdm', '2092-03-02 06:00+00');   -- too long for a link → fails
    perform pg_temp.gar_push(2, 'school connect', 'zzar-a&b', 'zzar-bdm', '2092-03-02 07:00+00');            -- cannot be written as a link
    perform pg_temp.gar_push(3, 'school connect', 'zzar-school-a', 'zzar-bdm', '2092-03-09 20:00+00');       -- 10 Mar 01:30 IST
    perform pg_temp.gar_push(4, 'school connect', 'zzar-school-a', 'zzar-bdm', '2092-03-12 06:00+00');
    perform pg_temp.gar_push(5, 'schoolconnect', 'zzar-school-b', 'zzar-bdm', '2092-03-11 06:00+00');
    perform pg_temp.gar_push(6, ' School Connect ', 'ZZAR-School-B', 'ZZAR-BDM', '2092-03-13 06:00+00');
    perform pg_temp.gar_push(7, 'consultant', 'zzar-cp', 'zzar-bdm', '2092-03-11 06:00+00');
    perform pg_temp.gar_push(8, 'education_fair', 'zzar-fair', 'zzar-bdm', '2092-03-11 06:00+00');
    perform pg_temp.gar_push(9, 'school connect', 'zzar-school-c', 'zzar-bdm', '2092-03-15 06:00+00');
    perform pg_temp.gar_push(10, 'school connect', 'zzar-school-d', 'zzar-bdm', '2092-07-10 06:00+00');      -- no VSAT campaign on that day
    perform pg_temp.gar_push(11, 'school connect', 'zzar-school-e', 'zzar-bdm', '2092-03-16 06:00+00');
    perform pg_temp.gar_push(12, 'school connect', 'zzar-school-n', null, '2092-03-17 06:00+00');
    perform pg_temp.gar_push(13, 'school connect', 'zzar school s', 'zzar-bdm', '2092-03-18 06:00+00');
    -- a hand-made row for school C in the same VSAT (typed "schoolconnect")
    insert into public.growth_sc_rows (channel, utm_link, live_date, notes)
    values ('ZZTEST manual C', 'https://one.invalid/apply?utm_source=schoolconnect&utm_medium=zzar-school-c&utm_campaign=zzar-bdm', '2092-03-20', 'zz manual')
    returning id into rC;
    select md5(string_agg(pl::text, '|' order by pl.id)) into s from public.partner_leads pl where pl.partner = 'zztest-ar';

    r1 := public.growth__auto_sc_sync();

    -- ════ B. a new School Connect session gets one row ════
    select * into a from public.growth_sc_rows where utm_key = kA and deleted_at is null;
    rA := a.id;
    tn := tn || text 'B two pushes of one session make exactly one row'; td := td || (pg_temp.gar_n(kA) || ' ' || r1::text);
    tp := tp || ((select count(*) from public.growth_sc_rows where utm_key = kA) = 1 and (select count(*) from public.growth_sc_auto_seen where utm_key = kA) = 1);
    tn := tn || text 'B the row has the session link, channel "School Connect", notes "Auto from Elevate", no creator';
    td := td || coalesce(a.utm_link || ' | ' || a.channel || ' | ' || a.notes || ' | ' || coalesce(a.created_by::text, 'null') || ' | ' || a.extra::text, '(no row)');
    tp := tp || coalesce(a.utm_link = lA and a.channel = 'School Connect' and a.notes = 'Auto from Elevate' and a.created_by is null and a.extra = '{}'::jsonb, false);
    tn := tn || text 'B Live Date = the first push day in IST (9 Mar 20:00 UTC = 10 Mar), in VSAT "ZZAR Mar"';
    td := td || coalesce(a.live_date::text || ' ' || coalesce((select c.name from public.vsat_campaigns c where c.id = public.growth__vd_campaign(a.live_date)), 'none'), '(no row)');
    tp := tp || coalesce(a.live_date = '2092-03-10' and public.growth__vd_campaign(a.live_date) = c1
                         and (select campaign_id = c1 and row_id = rA and live_date = '2092-03-10' from public.growth_sc_auto_seen where utm_key = kA), false);
    tn := tn || text 'B "schoolconnect" and " School Connect " pushes are one session: one row'; td := td || pg_temp.gar_n(kB);
    tp := tp || coalesce((select count(*) from public.growth_sc_rows where utm_key = kB) = 1
                 and (select min(live_date) = '2092-03-11' from public.growth_sc_rows where utm_key = kB), false);
    select utm_link into s2 from public.growth_sc_rows where utm_key = kS;
    tn := tn || text 'B a space inside a value is written as %20 and reads back to the same key'; td := td || coalesce(s2, '(no row)');
    tp := tp || coalesce(s2 = 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzar%20school%20s&utm_campaign=zzar-bdm', false);
    select utm_link into s2 from public.growth_sc_rows where utm_key = kN;
    tn := tn || text 'B a push without a campaign value gets a link without utm_campaign'; td := td || coalesce(s2, '(no row)');
    tp := tp || coalesce(s2 = 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzar-school-n', false);

    -- ════ C. other sources ════
    select count(*) into n from public.growth_sc_rows where utm_key like '%zzar-cp%' or utm_key like '%zzar-fair%';
    select count(*) into n2 from public.growth_sc_auto_seen where utm_key like '%zzar-cp%' or utm_key like '%zzar-fair%';
    tn := tn || text 'C consultant / education_fair pushes get no row'; td := td || (n || ' rows, ' || n2 || ' seen'); tp := tp || (n = 0 and n2 = 0);

    -- ════ D. a hand-made row wins ════
    tn := tn || text 'D a hand-made row for the same UTM in the same VSAT: no auto row is added'; td := td || pg_temp.gar_n(kC);
    tp := tp || coalesce((select count(*) from public.growth_sc_rows where utm_key = kC) = 1
                 and (select bool_and(id = rC and notes = 'zz manual') from public.growth_sc_rows where utm_key = kC)
                 and not exists (select 1 from public.growth_sc_auto_seen where utm_key = kC), false);

    -- ════ E. one failure does not stop the rest ════
    select count(*) into n from public.growth_sc_rows where utm_key like 'school connect/zzzz%' or utm_key like '%zzar-a&b%' or utm_link like '%zzar-a&b%';
    tn := tn || text 'E two bad sessions fail (too long, "&" in a value) and the good ones are still made';
    td := td || (r1::text || ' bad rows=' || n || ' E: ' || pg_temp.gar_n(kE));
    tp := tp || ((r1->>'failed')::int >= 2 and n = 0 and (select count(*) from public.growth_sc_rows where utm_key = kE) = 1);

    -- ════ F. running again ════
    select count(*) into n from public.growth_sc_rows where utm_key like 'school connect/zzar%';
    r := public.growth__auto_sc_sync();
    select count(*) into n2 from public.growth_sc_rows where utm_key like 'school connect/zzar%';
    tn := tn || text 'F a second run creates nothing'; td := td || (r::text || ' rows ' || n || ' → ' || n2);
    tp := tp || (n = n2 and (r->>'created')::int = 0);
    perform pg_temp.gar_push(14, 'school connect', 'zzar-school-a', 'zzar-bdm', '2092-03-25 06:00+00');
    r := public.growth__auto_sc_sync();
    tn := tn || text 'F one more push of the same session in the same VSAT: still one row'; td := td || (r::text || ' ' || pg_temp.gar_n(kA));
    tp := tp || ((select count(*) from public.growth_sc_rows where utm_key = kA) = 1 and (r->>'created')::int = 0);
    select md5(string_agg(pl::text, '|' order by pl.id)) into s2 from public.partner_leads pl where pl.partner = 'zztest-ar' and pl.name <> 'ZZTEST AR 14';
    tn := tn || text 'F the job does not change partner_leads'; td := td || (s || ' = ' || s2); tp := tp || (s = s2);

    -- ════ G. the Listing shows the auto row with its students ════
    perform pg_temp.gar_signup('a1', 'school connect/zzar-school-a/zzar-bdm', '2092-03-11 06:00+00');
    perform pg_temp.gar_signup('a2', 'SchoolConnect/zzar-school-a/zzar-bdm', '2092-06-11 06:00+00');
    r := pg_temp.gar_call(adm, 'select public.growth_sc_list(''{}''::jsonb)');
    select y into x from jsonb_array_elements(r->'rows') y where y->>'id' = rA::text;
    tn := tn || text 'G growth_sc_list (admin): the auto row counts its sign-ups (1 in window, 2 all time) in "ZZAR Mar"';
    td := td || coalesce((x->>'campaign') || ' in-window=' || (x->>'signups') || ' all=' || (x->>'signups_all'), r::text);
    tp := tp || coalesce(x->>'campaign' = 'ZZAR Mar' and x->>'signups' = '1' and x->>'signups_all' = '2', false);

    -- ════ H. trash and purge: never made again ════
    update public.growth_sc_rows set deleted_at = now() where id = rA;
    r := public.growth__auto_sc_sync();
    tn := tn || text 'H a trashed auto row is not made again'; td := td || (r::text || ' ' || pg_temp.gar_n(kA));
    tp := tp || ((select count(*) from public.growth_sc_rows where utm_key = kA) = 1 and (select count(*) from public.growth_sc_rows where utm_key = kA and deleted_at is null) = 0);
    update public.growth_sc_rows set deleted_at = now() - interval '31 days' where id = rA;
    perform public.growth__sc_purge_old();
    tn := tn || text 'H the 30-day purge still deletes a trashed auto row'; td := td || pg_temp.gar_n(kA);
    tp := tp || (not exists (select 1 from public.growth_sc_rows where id = rA));
    r := public.growth__auto_sc_sync();
    tn := tn || text 'H after the purge it is still not made again'; td := td || (r::text || ' ' || pg_temp.gar_n(kA));
    tp := tp || ((select count(*) from public.growth_sc_rows where utm_key = kA) = 0 and (r->>'created')::int = 0);
    update public.growth_sc_rows set deleted_at = now() where id = rC;
    r := public.growth__auto_sc_sync();
    tn := tn || text 'H when the hand-made row is trashed, the session gets its auto row (once)'; td := td || (r::text || ' ' || pg_temp.gar_n(kC));
    tp := tp || coalesce((select count(*) from public.growth_sc_rows where utm_key = kC and deleted_at is null and notes = 'Auto from Elevate') = 1
                 and (select min(live_date) = '2092-03-15' from public.growth_sc_rows where utm_key = kC and deleted_at is null), false);

    -- ════ I. the same session in a new VSAT ════
    perform pg_temp.gar_push(15, 'school connect', 'zzar-school-a', 'zzar-bdm', '2092-05-05 06:00+00');
    r := public.growth__auto_sc_sync();
    select * into a from public.growth_sc_rows where utm_key = kA and deleted_at is null;
    tn := tn || text 'I a push of the same session in the next VSAT makes a new row there';
    td := td || (r::text || ' ' || pg_temp.gar_n(kA) || ' live_date=' || coalesce(a.live_date::text, 'none'));
    tp := tp || coalesce((r->>'created')::int = 1 and a.live_date = '2092-05-05' and public.growth__vd_campaign(a.live_date) = c2
                         and (select count(*) from public.growth_sc_rows where utm_key = kA) = 1, false);

    -- ════ J. a session pushed outside every VSAT ════
    select id into rD from public.growth_sc_rows where utm_key = kD and deleted_at is null;
    tn := tn || text 'J a push on a day with no VSAT campaign gets a row without a campaign'; td := td || pg_temp.gar_n(kD);
    tp := tp || coalesce((select live_date = '2092-07-10' and public.growth__vd_campaign(live_date) is null from public.growth_sc_rows where id = rD)
                         and (select campaign_id is null from public.growth_sc_auto_seen where utm_key = kD), false);
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZAR Jul', '2092-07-01', '2092-07-31') returning id into c3;
    r := public.growth__auto_sc_sync();
    tn := tn || text 'J when that VSAT is added later, no second row is made'; td := td || (r::text || ' ' || pg_temp.gar_n(kD));
    tp := tp || ((select count(*) from public.growth_sc_rows where utm_key = kD) = 1 and (r->>'created')::int = 0);
    update public.growth_sc_rows set deleted_at = now() where id = rD;
    r := public.growth__auto_sc_sync();
    tn := tn || text 'J and once trashed it is not made again, although its VSAT was added after it'; td := td || (r::text || ' ' || pg_temp.gar_n(kD));
    tp := tp || ((select count(*) from public.growth_sc_rows where utm_key = kD) = 1 and (select count(*) from public.growth_sc_rows where utm_key = kD and deleted_at is null) = 0);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_gar_tests();
