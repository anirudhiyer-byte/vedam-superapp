-- Elevate / School Connect leads — tests for migration 0194 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call. The last statement returns one
-- row per test: test | pass | detail. Everything is rolled back at the end (ZDONE). Fake data only (ZZT194 /
-- 98887xxxxx / @example.invalid). Refuses to run unless app_flags.environment = 'staging'.

-- an account the way /api/partner/lead (or the website) makes it: handle_new_user seeds the profile from meta
create or replace function pg_temp.t194_user(p_phone10 text, p_meta jsonb, p_email text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid();
begin
  insert into auth.users (id, phone, phone_confirmed_at, email, aud, role, raw_user_meta_data)
  values (u, '91' || p_phone10, now(), p_email, 'authenticated', 'authenticated', p_meta);
  return u;
end $$;

-- a push stored the way the route stores it
create or replace function pg_temp.t194_push(p_ext text, p_phone text, p_extra jsonb, p_email text default null,
                                             p_prepaid boolean default false, p_amount numeric default null)
returns uuid language sql as $$
  insert into public.partner_leads (external_id, name, email, phone, utm_source, utm_medium, utm_campaign, extra, prepaid, prepaid_amount)
  values (p_ext, 'ZZT194 ' || p_ext, p_email, p_phone, 'school connect', 'zz-school', 'zz-bdm', p_extra, p_prepaid, p_amount)
  returning id
$$;

create or replace function pg_temp.t194_call(p_uid uuid, p_sql text, p_role text)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', p_role)::text, true);
  execute format('set local role %I', p_role);
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.run_0194_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  u uuid; u2 uuid; r jsonb; s text; n int; pr public.profiles; lm public.lead_manager; ld public.leads; pid uuid;
  ex constant jsonb := '{"stream":"PCM","graduation_year":"2027","state":"Uttar Pradesh","city":"Varanasi","school_name":"ZZ School","bdm":"ZZ BDM","session_date":"2026-11-20"}';
  meta constant jsonb := '{"source":"partner_seeded","consent_given":"true","full_name":"ZZT194 Student","stream":"PCM","grad_year":"2027","utm_source":"school connect","utm_medium":"zz-school","utm_campaign":"zz-bdm"}';
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    -- ── A. the push path (route): 10-digit phone stored, "+91…" passed ──
    pid := pg_temp.t194_push('t1', '9888700001', ex);
    u := pg_temp.t194_user('9888700001', meta);
    r := public.partner_materialize(u, '+919888700001', null);
    select * into pr from public.profiles where id = u; select * into lm from public.lead_manager where lead_id = u; select * into ld from public.leads where lead_id = u;
    tn := tn || text 'A "+91" + 10 digits finds the 10-digit push (was: never)'; td := td || r::text;
    tp := tp || (r->>'materialized' = 'true' and (select status from public.partner_leads where id = pid) = 'claimed' and lm.lead_id is not null);
    tn := tn || text 'A profile gets state + city'; td := td || concat_ws('/', pr.state, pr.city); tp := tp || (pr.state = 'Uttar Pradesh' and pr.city = 'Varanasi');
    tn := tn || text 'A lead_manager gets state, city, stream, year, school, BDM, session date';
    td := td || concat_ws('/', lm.state, lm.city, lm.class_12_stream, lm.passing_year, lm.school_name, lm.source_bdm, lm.session_date);
    tp := tp || (lm.state = 'Uttar Pradesh' and lm.city = 'Varanasi' and lm.class_12_stream = 'PCM' and lm.passing_year = 2027
                 and lm.school_name = 'ZZ School' and lm.source_school = 'ZZ School' and lm.source_bdm = 'ZZ BDM' and lm.session_date = '2026-11-20');
    tn := tn || text 'A leads gets state, city, stream, year, school, BDM, session date';
    td := td || concat_ws('/', ld.state, ld.city, ld.class_12_stream, ld.passing_year, ld.school_name, ld.source_bdm, ld.session_date);
    tp := tp || (ld.state = 'Uttar Pradesh' and ld.city = 'Varanasi' and ld.class_12_stream = 'PCM' and ld.passing_year = '2027'
                 and ld.school_name = 'ZZ School' and ld.source_bdm = 'ZZ BDM' and ld.session_date = '2026-11-20');

    -- ── B. phone formats ──
    pid := pg_temp.t194_push('t2', '+91 98887 00002', ex);
    u := pg_temp.t194_user('9888700002', meta);
    r := public.partner_materialize(u, '+919888700002', null);
    tn := tn || text 'B a push sent as "+91 98887 00002" (12 digits) still matches'; td := td || r::text; tp := tp || (r->>'materialized' = 'true');
    pid := pg_temp.t194_push('t3', '9888700003', ex);
    u := pg_temp.t194_user('9888700003', meta);
    r := public.partner_materialize(u, '9888700003', null);
    tn := tn || text 'B a plain 10-digit call still matches'; td := td || r::text; tp := tp || (r->>'materialized' = 'true');
    pid := pg_temp.t194_push('t4', '9888700004', ex);
    u := pg_temp.t194_user('9888700099', meta);
    r := public.partner_materialize(u, '+919888700099', null);
    tn := tn || text 'B a different number does not match; nothing written';
    td := td || r::text;
    tp := tp || (r->>'materialized' = 'false' and (select status from public.partner_leads where id = pid) = 'pending'
                 and not exists (select 1 from public.lead_manager where lead_id = u));
    pid := pg_temp.t194_push('t5', '9888700005', ex, 'zzt194-five@example.invalid');
    u := pg_temp.t194_user('9888700055', meta, 'zzt194-five@example.invalid');
    r := public.partner_materialize(u, '+919888700055', 'zzt194-five@example.invalid');
    tn := tn || text 'B e-mail fallback still works'; td := td || r::text; tp := tp || (r->>'materialized' = 'true');

    -- ── C. stream ──
    s := concat_ws(',', public.partner__stream('pcm'), public.partner__stream(' PCMB '), public.partner__stream('Other'), public.partner__stream('Commerce'),
                        coalesce(public.partner__stream(''), 'null'), public.partner__stream_other('Other'), public.partner__stream_other('Commerce'),
                        coalesce(public.partner__stream_other('PCB'), 'null'));
    tn := tn || text 'C mapping = src/lib/partner/stream.ts'; td := td || s;
    tp := tp || (s = 'PCM,PCMB,Others,Others,null,Other,Commerce,null');
    pid := pg_temp.t194_push('t6', '9888700006', ex || '{"stream":"Commerce"}');
    u := pg_temp.t194_user('9888700006', meta || '{"stream":"Others","stream_other":"Commerce"}');   -- what the route now sends
    select * into pr from public.profiles where id = u;
    tn := tn || text 'C route meta Others/Commerce → the profile is created (was: insert failed)'; td := td || concat_ws('/', pr.id, pr.stream, pr.stream_other);
    tp := tp || (pr.id is not null and pr.stream = 'Others' and pr.stream_other = 'Commerce');
    r := public.partner_materialize(u, '+919888700006', null);
    select * into lm from public.lead_manager where lead_id = u;
    tn := tn || text 'C lead_manager keeps the original word (Commerce)'; td := td || coalesce(lm.class_12_stream, '∅'); tp := tp || (lm.class_12_stream = 'Commerce');
    pid := pg_temp.t194_push('t7', '9888700007', ex || '{"stream":"Other"}');
    u := pg_temp.t194_user('9888700007', meta - 'stream');                                            -- profile with no stream yet
    r := public.partner_materialize(u, '+919888700007', null);
    select * into pr from public.profiles where id = u;
    tn := tn || text 'C materialize maps "Other" into an empty profile stream (no check failure)'; td := td || (r::text || ' ' || concat_ws('/', pr.stream, pr.stream_other));
    tp := tp || (r->>'materialized' = 'true' and pr.stream = 'Others' and pr.stream_other = 'Other');

    -- ── D. the student's own values win ──
    pid := pg_temp.t194_push('t8', '9888700008', ex || '{"stream":"PCB"}');
    u := pg_temp.t194_user('9888700008', meta);
    update public.profiles set state = 'Maharashtra', city = 'Pune' where id = u;
    r := public.partner_materialize(u, '+919888700008', null);
    select * into pr from public.profiles where id = u; select * into lm from public.lead_manager where lead_id = u; select * into ld from public.leads where lead_id = u;
    tn := tn || text 'D typed Pune / PCM kept in profile, lead_manager and leads (push said Varanasi / PCB)';
    td := td || concat_ws('/', pr.city, pr.stream, lm.city, lm.class_12_stream, ld.city, ld.class_12_stream);
    tp := tp || (pr.city = 'Pune' and pr.stream = 'PCM' and lm.city = 'Pune' and lm.state = 'Maharashtra' and lm.class_12_stream = 'PCM'
                 and ld.city = 'Pune' and ld.class_12_stream = 'PCM');
    pid := pg_temp.t194_push('t9', '9888700009', ex || '{"graduation_year":"2040"}');
    u := pg_temp.t194_user('9888700009', meta - 'grad_year');
    r := public.partner_materialize(u, '+919888700009', null);
    tn := tn || text 'D grad year 2040 (outside 2015–2035) is skipped, nothing fails';
    td := td || r::text; tp := tp || (r->>'materialized' = 'true' and (select grad_year from public.profiles where id = u) is null);

    -- ── E. claim-on-login (/api/vsat/lead → partner_claim) with the phone the way auth stores it ──
    pid := pg_temp.t194_push('t10', '9888700010', ex);
    u := gen_random_uuid();
    insert into auth.users (id, phone, phone_confirmed_at, aud, role, raw_user_meta_data) values (u, '919888700010', now(), 'authenticated', 'authenticated', '{"full_name":"ZZT194 Ten"}');
    r := public.partner_claim(u, '919888700010', null);
    tn := tn || text 'E claim-on-login with a 12-digit phone finds the 10-digit push (was: never)'; td := td || r::text;
    tp := tp || (r->>'claimed' = 'true' and (select status from public.partner_leads where id = pid) = 'claimed'
                 and (select state from public.lead_manager where lead_id = u) = 'Uttar Pradesh');

    -- ── F. prepaid ──
    pid := pg_temp.t194_push('t11', '9888700011', ex, null, true, 1);
    u := pg_temp.t194_user('9888700011', meta);
    r := public.partner_materialize(u, '+919888700011', null);
    tn := tn || text 'F prepaid push → one partner payment row, lead stage applicant_paid'; td := td || r::text;
    tp := tp || (r->>'prepaid' = 'true' and (select count(*) from public.vsat_payments where lead_id = u and provider = 'partner') = 1
                 and (select lead_stage::text from public.lead_manager where lead_id = u) = 'applicant_paid');
    pid := pg_temp.t194_push('t11b', '9888700011', ex, null, true, 1);
    r := public.partner_materialize(u, '+919888700011', null);
    tn := tn || text 'F the same student pushed again → no second payment'; td := td || r::text;
    tp := tp || (r->>'already_paid' = 'true' and (select count(*) from public.vsat_payments where lead_id = u) = 1);

    -- ── G. normal sign-ups are unchanged ──
    u2 := pg_temp.t194_user('9888700020', '{"full_name":"ZZT194 Website","stream":"PCMB","grad_year":"2028","utm_source":"google","consent_given":"true"}');
    select * into ld from public.leads where lead_id = u2;
    tn := tn || text 'G website sign-up: profile + leads row as before; no partner fields'; td := td || concat_ws('/', ld.lead_id, ld.class_12_stream, ld.passing_year, ld.utm_source, ld.source_bdm, ld.session_date, ld.school_name);
    tp := tp || (ld.lead_id is not null and ld.class_12_stream = 'PCMB' and ld.passing_year = '2028' and ld.utm_source = 'google'
                 and ld.source_bdm is null and ld.session_date is null and ld.school_name is null);
    update public.profiles set city = 'Indore' where id = u2;
    tn := tn || text 'G profile edit still flows to leads'; td := td || coalesce((select city from public.leads where lead_id = u2), '∅');
    tp := tp || ((select city from public.leads where lead_id = u2) = 'Indore');
    r := public.partner_materialize(u2, '+919888700020', null);
    tn := tn || text 'G no push for this phone → materialize does nothing'; td := td || r::text;
    tp := tp || (r->>'materialized' = 'false' and not exists (select 1 from public.lead_manager where lead_id = u2));

    -- ── H. who can call what ──
    tn := tn || text 'H helpers + partner functions: server only, definer where needed, empty search_path';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('partner__stream', 'partner__stream_other', 'partner_materialize', 'partner_claim', 'partner_find_user')
       and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute')
            or not has_function_privilege('service_role', p.oid, 'execute') or p.proconfig is distinct from array['search_path=""']);
    td := td || coalesce(s, 'ok'); tp := tp || (s is null);
    r := pg_temp.t194_call(u, 'select public.partner_materialize(auth.uid(), ''+919888700001'', null)', 'authenticated');
    tn := tn || text 'H a signed-in student cannot call partner_materialize'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    tn := tn || text 'H backfill snapshot table: RLS on, no browser access';
    td := td || coalesce((select relrowsecurity::text from pg_class where oid = 'public.partner_0194_backfill'::regclass), '∅');
    tp := tp || ((select relrowsecurity from pg_class where oid = 'public.partner_0194_backfill'::regclass)
                 and not has_table_privilege('authenticated', 'public.partner_0194_backfill', 'select')
                 and not has_table_privilege('anon', 'public.partner_0194_backfill', 'select'));
    tn := tn || text 'H partner_leads still has no browser access';
    tp := tp || (not has_table_privilege('authenticated', 'public.partner_leads', 'select') and not has_table_privilege('anon', 'public.partner_leads', 'select'));
    td := td || text 'ok';

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(tn, tp, td) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_0194_tests();
