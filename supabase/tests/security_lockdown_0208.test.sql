-- Security lockdown — tests for migration 0208 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call, after 0208 is applied.
-- The last statement returns one row per test: test | pass | detail. Everything is rolled back at the end (ZDONE).
-- Fake data only (@example.invalid; one fake @vedam.org staff address that never receives mail).

create or replace function pg_temp.sl_user(p_email text, p_role text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, p_email, 'ZZSL ' || split_part(p_email, '@', 1)) on conflict (id) do nothing;
  if p_role is not null then insert into public.user_roles (user_id, role) values (u, p_role::public.app_role); end if;
  return u;
end $$;

-- runs p_sql as anon (p_uid null + p_anon) or as the signed-in user p_uid; returns the result or {sqlstate, message}
create or replace function pg_temp.sl_call(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated; end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.run_sl_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  locked text[] := array[
    'public.email_click_by_addr(text,text)', 'public.email_click_by_msgid(text,text)', 'public.email_delivery_by_addr(text,text,text)',
    'public.email_delivery_update(text,text,text)', 'public.email_event_click(uuid,text)', 'public.email_event_log(uuid,text,text,uuid,text,text,uuid,text)',
    'public.email_event_log(uuid,text,text,uuid,text,text,uuid,text,uuid)', 'public.email_event_open(uuid)', 'public.email_open_by_addr(text)',
    'public.email_open_by_msgid(text)', 'public.email_set_msgid(uuid,text)', 'public.is_opted_out(text,text,text)', 'public.comms_opt_out(text,text,text,text)',
    'public.wa_delivery_update(text,text,text)', 'public.rate_limit_hit(text,integer,integer)', 'public.rate_limits_gc()', 'public.signup_conflict(text,text)',
    'public.fn_signup_healthcheck(boolean)', 'public.preflight_signup_test()', 'public.fn_app_save_step(bigint,integer,jsonb)', 'public.fn_app_start(uuid,text)',
    'public.fn_app_submit(bigint)', 'public.fn_next_public_id()', 'public.automation_matches(uuid)', 'public.refresh_bootcamp_participation(uuid,uuid)',
    'public.refresh_codesprint_participation(uuid,uuid)', 'public.vedam_one_process_refresh_queue(integer)', 'public.vedam_one_recompute_dormancy()',
    'public.vedam_one_recompute_profile(uuid)', 'public.vedam_one_reconcile_all()', 'public.vedam_one_refresh_profile(uuid)', 'public.vedam_one_dormant_days(uuid)',
    'public.reg_allowed(uuid)', 'public.cs_finalize_module(uuid,uuid)', 'public.zoom_finalize_event(uuid)', 'public.has_role(uuid,app_role)'];
  admin_browser text[] := array[
    'public.sync_event_view(text,jsonb)', 'public.source_columns(text)',
    'public.campaign_report_filtered(text,text,text,timestamp with time zone,timestamp with time zone)',
    'public.campaign_summary(text,text,text,timestamp with time zone,timestamp with time zone)', 'public.email_sent_last_24h()'];
  stu uuid; adm uuid; staff uuid; r jsonb; s text; lesson uuid; victim uuid;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    stu   := pg_temp.sl_user('zzsl-student-' || substr(md5(random()::text), 1, 8) || '@example.invalid');
    adm   := pg_temp.sl_user('zzsl-admin-' || substr(md5(random()::text), 1, 8) || '@example.invalid', 'admin');
    staff := pg_temp.sl_user('zzsl-staff-' || substr(md5(random()::text), 1, 8) || '@vedam.org');
    victim := stu;

    -- A. grants: locked functions are server-only
    select string_agg(x, ', ') into s from unnest(locked) x
     where has_function_privilege('anon', x::regprocedure, 'execute') or has_function_privilege('authenticated', x::regprocedure, 'execute');
    tn := tn || text 'A1 no locked function is callable by anon or a signed-in user'; td := td || coalesce(s, 'none'); tp := tp || (s is null);
    select string_agg(x, ', ') into s from unnest(locked) x where not has_function_privilege('service_role', x::regprocedure, 'execute');
    tn := tn || text 'A2 the server (service_role) can still call every locked function'; td := td || coalesce(s, 'all ok'); tp := tp || (s is null);

    -- B. the attacks from the report now fail
    r := pg_temp.sl_call(null, format('select to_jsonb(public.email_event_log(%L::uuid, %L, ''vsat'', null::uuid, null, ''Fake'', null::uuid, ''<img src=x onerror=alert(1)>'', null::uuid))', victim, 'x@example.invalid'), true);
    tn := tn || text 'B1 C1: anon cannot plant a fake email in a student''s log'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sl_call(stu, format('select to_jsonb(public.email_event_log(%L::uuid, %L, ''vsat'', null::uuid, null, ''Fake'', null::uuid, ''<b>x</b>'', null::uuid))', victim, 'x@example.invalid'));
    tn := tn || text 'B2 C1: a signed-in student cannot either'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sl_call(null, 'select to_jsonb(public.comms_opt_out(''someone@example.invalid'', null, ''all'', ''qa''))', true);
    tn := tn || text 'B3 H1: anon cannot unsubscribe someone'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sl_call(null, 'select to_jsonb(public.signup_conflict(null, ''someone@example.invalid''))', true);
    tn := tn || text 'B4 M5: anon cannot look up whether an email is registered'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sl_call(stu, 'select to_jsonb(public.rate_limit_hit(''vsat_pay_order:x'', 1, 3600))');
    tn := tn || text 'B5 M6: a signed-in user cannot fill someone''s rate limit'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sl_call(null, 'select to_jsonb(public.email_delivery_update(''x'', ''bounced'', ''qa''))', true);
    tn := tn || text 'B6 H2: anon cannot mark emails as bounced'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sl_call(null, 'select to_jsonb(public.sync_event_view(''zzsl_probe'', ''[]''::jsonb))', true);
    tn := tn || text 'B7 H2: anon cannot create database views'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sl_call(stu, 'select to_jsonb(public.sync_event_view(''zzsl_probe'', ''[]''::jsonb))');
    tn := tn || text 'B8 H2: a signed-in student cannot create database views (FORBIDDEN)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sl_call(null, 'select to_jsonb(public.has_role(gen_random_uuid(), ''admin''))', true);
    tn := tn || text 'B9 H2: anon cannot probe who is an admin'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');

    -- C. admin pages still work, non-admins see nothing
    select string_agg(x, ', ') into s from unnest(admin_browser) x where has_function_privilege('anon', x::regprocedure, 'execute');
    tn := tn || text 'C1 admin-page functions: no anon access'; td := td || coalesce(s, 'none'); tp := tp || (s is null);
    select string_agg(x, ', ') into s from unnest(admin_browser) x where not has_function_privilege('authenticated', x::regprocedure, 'execute');
    tn := tn || text 'C2 admin-page functions: signed-in users can still call them (the check is inside)'; td := td || coalesce(s, 'all ok'); tp := tp || (s is null);
    r := pg_temp.sl_call(adm, 'select to_jsonb(public.sync_event_view(''zzsl_probe'', ''[{"key":"college"}]''::jsonb))');
    tn := tn || text 'C3 an admin can still sync an event view'; td := td || r::text;
    tp := tp || (not (r ? 'sqlstate') and to_regclass('public.evview_zzsl_probe') is not null);
    r := pg_temp.sl_call(adm, 'select to_jsonb(count(*)) from public.source_columns(''profiles'')');
    tn := tn || text 'C4 an admin still gets table columns'; td := td || r::text; tp := tp || ((r #>> '{}')::int > 0);
    r := pg_temp.sl_call(stu, 'select to_jsonb(count(*)) from public.source_columns(''profiles'')');
    tn := tn || text 'C5 a student gets no table columns'; td := td || r::text; tp := tp || ((r #>> '{}')::int = 0);
    r := pg_temp.sl_call(stu, 'select to_jsonb(count(*)) from public.campaign_report_filtered()');
    tn := tn || text 'C6 a student gets no campaign rows'; td := td || r::text; tp := tp || ((r #>> '{}')::int = 0);
    r := pg_temp.sl_call(stu, 'select public.campaign_summary()');
    tn := tn || text 'C7 a student gets an empty campaign summary'; td := td || left(r::text, 120); tp := tp || ((r->>'campaigns')::int = 0);
    r := pg_temp.sl_call(adm, 'select to_jsonb(count(*)) from public.campaign_report_filtered()');
    s := (select count(*)::text from public.campaign_report);
    tn := tn || text 'C8 an admin still gets every campaign row'; td := td || (r::text || ' of ' || s); tp := tp || ((r #>> '{}') = s);
    r := pg_temp.sl_call(stu, 'select to_jsonb(public.email_sent_last_24h())');
    tn := tn || text 'C9 a student gets 0 for emails sent in 24h'; td := td || r::text; tp := tp || ((r #>> '{}')::int = 0);
    r := pg_temp.sl_call(adm, 'select to_jsonb(public.email_sent_last_24h())');
    s := (select coalesce(sum(e.n), 0)::int::text from public.email_sends e where e.sent_at > now() - interval '24 hours');
    tn := tn || text 'C10 an admin gets the real 24h email count'; td := td || (r::text || ' = ' || s); tp := tp || ((r #>> '{}') = s);

    -- D. H3: one admin rule
    r := pg_temp.sl_call(staff, 'select to_jsonb(public.pp_is_admin())');
    tn := tn || text 'D1 a @vedam.org email without the admin role is NOT a PeerPath admin'; td := td || r::text; tp := tp || (r = 'false'::jsonb);
    r := pg_temp.sl_call(adm, 'select to_jsonb(public.pp_is_admin())');
    tn := tn || text 'D2 an admin-role user is a PeerPath admin'; td := td || r::text; tp := tp || (r = 'true'::jsonb);
    r := pg_temp.sl_call(staff, 'select to_jsonb(public.is_admin())');
    tn := tn || text 'D3 is_admin() is false for a @vedam.org email without the role'; td := td || r::text; tp := tp || (r = 'false'::jsonb);

    -- E. M3: dblink
    s := (select count(*)::text from pg_extension where extname = 'dblink') || ' extension / ' ||
         (select count(*)::text from pg_proc p where p.proname like 'dblink%') || ' functions';
    tn := tn || text 'E1 dblink is removed (nothing left that anyone could call)'; td := td || s; tp := tp || (s = '0 extension / 0 functions');

    -- F. nothing that used the locked functions broke
    s :=(select p.public_id from public.profiles p where p.id = stu);
    tn := tn || text 'F1 sign-up trigger still gives a new user a public id (fn_next_public_id)'; td := td || coalesce(s, '<none>'); tp := tp || (s is not null);
    select pf.ok::text || ' ' || coalesce(pf.detail, '') into s from public.preflight_signup_test() pf limit 1;
    tn := tn || text 'F2 preflight_signup_test() still passes (MIGRATIONS.md rule)'; td := td || coalesce(s, '<none>'); tp := tp || (s like 'true%');
    select l.id into lesson from public.cs_lessons l order by l.id limit 1;
    if lesson is null then
      tn := tn || text 'F3 a student can complete a CodeSprint lesson (triggers call locked functions as owner)'; td := td || 'skipped: no lesson on staging'; tp := tp || true;
    else
      r := pg_temp.sl_call(stu, format('select to_jsonb(public.cs_complete_lesson(%L::uuid))', lesson));
      tn := tn || text 'F3 a student can complete a CodeSprint lesson (triggers call locked functions as owner)'; td := td || left(r::text, 160);
      tp := tp || (coalesce(r->>'sqlstate', '') <> '42501');
    end if;
    r := pg_temp.sl_call(stu, 'select to_jsonb(public.is_profile_complete())');
    tn := tn || text 'F4 signed-in pages: is_profile_complete still works'; td := td || r::text; tp := tp || (not (r ? 'sqlstate'));
    r := pg_temp.sl_call(null, format('select to_jsonb(count(*)) from public.verify_certificate(%L::uuid)', gen_random_uuid()), true);
    tn := tn || text 'F5 public certificate check still works without login'; td := td || r::text; tp := tp || (not (r ? 'sqlstate'));

    -- G. the backup table is not readable from a browser
    tn := tn || text 'G1 sec_0208_backup: RLS on, no anon / authenticated access';
    s := (select relrowsecurity::text from pg_class where oid = 'public.sec_0208_backup'::regclass);
    td := td || ('rls=' || s);
    tp := tp || (s = 'true' and not has_table_privilege('anon', 'public.sec_0208_backup', 'select')
                            and not has_table_privilege('authenticated', 'public.sec_0208_backup', 'select'));

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(tn, tp, td) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, left(detail, 160) as detail from pg_temp.run_sl_tests();
