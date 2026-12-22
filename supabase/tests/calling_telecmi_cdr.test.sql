-- Calling CRM · TeleCMI CDR webhook names — tests for migration 0246 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call. The last statement
-- returns one row per test: test | pass | detail. Everything is rolled back at the end (ZDONE).
-- Fake data only (ZZCDR names / zzcdr emails / 90000000 8x phones). Refuses to run unless
-- app_flags.environment = 'staging'.
--
-- Payloads are shaped like TeleCMI's own CHUB India samples ("Outgoing Answered / Missed Webhooks",
-- "Live events → Outgoing Answered"): type, cmiuuid, user, to (a JSON number), status, answeredsec, time
-- (a JSON number), direction, record, filename.
--   C  an answered CDR adopts the logged attempt: completed, talk seconds, recording, caller, one row
--   M  a missed CDR (no seconds) is 'missed'; an answered CDR with 0 seconds is 'answered'
--   K  a repeat / late record never undoes 'completed' and never adds a row
--   E  a live event (type = 'event') is acknowledged and not stored
--   O  the old report-API names (cmiuid, agent, billedsec, duration) still work; cmiuuid wins over cmiuid
--   X  unknown user, inbound direction, seconds sent as a string
--   G  grants: ingest stays service-role only, definer, empty search_path
-- The 0147 (calling_telecmi.test.sql) and 0233 (calling_telecmi_hardening.test.sql) tests must still pass unchanged.

create or replace function pg_temp.cu(p_tag text, p_email text, p_role text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, p_email, 'ZZCDR ' || p_tag) on conflict (id) do nothing;
  if p_role is not null then insert into public.user_roles (user_id, role) values (u, p_role::public.app_role); end if;
  return u;
end $$;

-- run one statement as a signed-in user; an exception comes back as { sqlstate, message }
create or replace function pg_temp.ccall(p_uid uuid, p_sql text)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.crpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- the webhook's call (service role / db owner); an exception comes back as { sqlstate, message }
create or replace function pg_temp.cing(p jsonb)
returns jsonb language plpgsql as $$
begin
  return public.calling_telecmi_ingest(p);
exception when others then return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.run_calling_telecmi_cdr_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; cA uuid; r jsonb; s text; n int;
  lead1 uuid; lead2 uuid;
  ms bigint := (extract(epoch from now()) * 1000)::bigint;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    adm := pg_temp.cu('admin', 'zzcdr-admin@example.invalid', 'admin');
    cA  := pg_temp.cu('callerA', 'zzcdr-a@example.invalid', 'caller');
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZCDR Lead 1', '9000000081', 'manual', cA) returning id into lead1;
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZCDR Lead 2', '9000000082', 'manual', cA) returning id into lead2;
    update public.app_flags set value = 'on' where key = 'telecmi_enabled';
    r := pg_temp.ccall(adm, pg_temp.crpc('calling_set_telecmi_agent', jsonb_build_object('user_id', cA, 'telecmi_user_id', 'ZZC_103')));

    -- ── C. answered CDR (docs sample shape) adopts the logged attempt ──
    r := pg_temp.ccall(cA, pg_temp.crpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', lead1, 'request_id', 'req_c1')));
    r := pg_temp.cing(jsonb_build_object('type', 'cdr', 'appid', 1111113, 'to', 9000000081, 'cmiuuid', 'ZZC-1', 'status', 'answered',
           'user', 'ZZC_103', 'time', ms, 'direction', 'outbound', 'answeredsec', 13, 'click_to_call', 'true',
           'record', 'true', 'filename', 'zzc1_1111113.mp3'));
    tn := tn || text 'C an answered CDR matches the lead and the caller'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and r->>'matched_lead' = 'true' and r->>'matched_caller' = 'true');
    select count(*)::int into n from public.calling_call_events where lead_id = lead1;
    tn := tn || text 'C it adopted the logged attempt (one row for the lead)'; td := td || n::text; tp := tp || (n = 1);
    select format('%s|%s|%s|%s|%s|%s|%s', status, billedsec, telecmi_cmiuid, recording_url, (caller_id = cA)::text, request_id, (answered_at is not null)::text)
      into s from public.calling_call_events where lead_id = lead1;
    tn := tn || text 'C completed, 13 talk seconds, call id, recording, caller, request id kept, time set'; td := td || coalesce(s, 'no row');
    tp := tp || (s = 'completed|13|ZZC-1|/api/calling/recording/zzc1_1111113.mp3|true|req_c1|true');
    select (last_called_at is not null)::text into s from public.calling_leads where id = lead1;
    tn := tn || text 'C the lead''s last_called_at is set'; td := td || s; tp := tp || (s = 'true');

    -- ── K. repeats and late records ──
    r := pg_temp.cing(jsonb_build_object('type', 'cdr', 'to', 9000000081, 'cmiuuid', 'ZZC-1', 'status', 'answered', 'user', 'ZZC_103',
           'time', ms, 'answeredsec', 13, 'record', 'true', 'filename', 'zzc1_1111113.mp3'));
    select format('%s|%s', count(*), max(status)) into s from public.calling_call_events where telecmi_cmiuid = 'ZZC-1';
    tn := tn || text 'K the same CDR twice is still one completed row'; td := td || s; tp := tp || (s = '1|completed');
    r := pg_temp.cing(jsonb_build_object('type', 'cdr', 'to', 9000000081, 'cmiuuid', 'ZZC-1', 'status', 'missed', 'user', 'ZZC_103', 'time', ms));
    select format('%s|%s', status, billedsec) into s from public.calling_call_events where telecmi_cmiuid = 'ZZC-1';
    tn := tn || text 'K a late "missed" record does not undo a completed call'; td := td || s; tp := tp || (s = 'completed|13');
    r := pg_temp.cing(jsonb_build_object('cmiuid', 'ZZC-1', 'agent', 'ZZC_103', 'to', '919000000081', 'duration', 9, 'billedsec', 0));
    select format('%s|%s', status, billedsec) into s from public.calling_call_events where telecmi_cmiuid = 'ZZC-1';
    tn := tn || text 'K a later 0-second record (old names) does not undo it or its seconds'; td := td || s; tp := tp || (s = 'completed|13');

    -- ── M. missed / answered-without-seconds ──
    r := pg_temp.ccall(cA, pg_temp.crpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', lead2, 'request_id', 'req_m1')));
    r := pg_temp.cing(jsonb_build_object('type', 'cdr', 'appid', 1111113, 'to', 9000000082, 'cmiuuid', 'ZZC-2', 'status', 'missed',
           'user', 'ZZC_103', 'time', ms, 'direction', 'outbound', 'click_to_call', 'true'));
    select format('%s|%s|%s|%s', count(*), max(status), max(telecmi_cmiuid), max(request_id)) into s from public.calling_call_events where lead_id = lead2;
    tn := tn || text 'M a missed CDR (no seconds) marks the logged attempt "missed"'; td := td || s; tp := tp || (s = '1|missed|ZZC-2|req_m1');
    r := pg_temp.cing(jsonb_build_object('type', 'cdr', 'to', 9000000082, 'cmiuuid', 'ZZC-5', 'status', 'answered', 'user', 'ZZC_103', 'answeredsec', 0, 'time', ms));
    select status into s from public.calling_call_events where telecmi_cmiuid = 'ZZC-5';
    tn := tn || text 'M an answered CDR with 0 seconds is "answered", not "completed"'; td := td || coalesce(s, 'no row'); tp := tp || (s = 'answered');
    r := pg_temp.cing(jsonb_build_object('to', 9000000082, 'cmiuuid', 'ZZC-6', 'status', 'missed', 'user', 'ZZC_103'));
    select status into s from public.calling_call_events where telecmi_cmiuid = 'ZZC-6';
    tn := tn || text 'M without type = cdr, a status word alone proves nothing (0233 rule kept)'; td := td || coalesce(s, 'no row'); tp := tp || (s = 'initiated');

    -- ── E. live event (call notification webhook) ──
    select count(*)::int into n from public.calling_call_events where lead_id in (lead1, lead2);
    r := pg_temp.cing(jsonb_build_object('leg', 'a', 'type', 'event', 'click_to_call', 'true', 'user', 'ZZC_103', 'cmiuuid', 'ZZC-3',
           'direction', 'outbound', 'app_id', 1111113, 'time', ms, 'request_id', 'req_c1', 'status', 'answered', 'to', 9000000081,
           'conversation_uuid', 'ZZC-3'));
    tn := tn || text 'E a live event is acknowledged and marked ignored'; td := td || r::text; tp := tp || (r->>'ok' = 'true' and r->>'ignored' = 'true');
    select format('%s|%s', (select count(*) from public.calling_call_events where telecmi_cmiuid = 'ZZC-3'),
                           (select count(*) from public.calling_call_events where lead_id in (lead1, lead2)) - n) into s;
    tn := tn || text 'E it stores nothing and changes no row count'; td := td || s; tp := tp || (s = '0|0');
    r := pg_temp.cing(jsonb_build_object('leg', 'b', 'type', 'event', 'user', 'ZZC_103', 'cmiuuid', 'ZZC-1', 'status', 'hangup', 'from', 9000000081));
    select format('%s|%s', status, billedsec) into s from public.calling_call_events where telecmi_cmiuid = 'ZZC-1';
    tn := tn || text 'E a live event with an existing call id leaves that row as it is'; td := td || s; tp := tp || (s = 'completed|13');

    -- ── O. old report-API names still work ──
    r := pg_temp.cing(jsonb_build_object('cmiuid', 'ZZC-4', 'agent', 'ZZC_103', 'to', '919000000081', 'duration', 22, 'billedsec', 20, 'time', ms::text));
    select format('%s|%s|%s|%s', status, duration, billedsec, (caller_id = cA)::text) into s from public.calling_call_events where telecmi_cmiuid = 'ZZC-4';
    tn := tn || text 'O cmiuid / agent / billedsec / duration still work'; td := td || coalesce(s, 'no row'); tp := tp || (s = 'completed|22|20|true');
    r := pg_temp.cing(jsonb_build_object('type', 'cdr', 'cmiuuid', 'ZZC-7', 'cmiuid', 'ZZC-OLD', 'user', 'ZZC_103', 'agent', 'nobody',
           'to', 9000000081, 'answeredsec', 5, 'billedsec', 99, 'status', 'answered'));
    select format('%s|%s|%s|%s', (select count(*) from public.calling_call_events where telecmi_cmiuid = 'ZZC-OLD'),
                  e.billedsec, e.telecmi_agent, (e.caller_id = cA)::text) into s from public.calling_call_events e where e.telecmi_cmiuid = 'ZZC-7';
    tn := tn || text 'O when both are sent, the webhook names win (cmiuuid, user, answeredsec)'; td := td || coalesce(s, 'no row');
    tp := tp || (s = '0|5|ZZC_103|true');

    -- ── X. edge values ──
    r := pg_temp.cing(jsonb_build_object('type', 'cdr', 'to', 9000000081, 'cmiuuid', 'ZZC-8', 'status', 'answered', 'user', 'ZZC_UNKNOWN', 'answeredsec', 7));
    tn := tn || text 'X an unknown user is stored, lead matched, caller not'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and r->>'matched_lead' = 'true' and r->>'matched_caller' = 'false');
    r := pg_temp.cing(jsonb_build_object('type', 'cdr', 'to', 9000000089, 'cmiuuid', 'ZZC-9', 'status', 'answered', 'user', 'ZZC_103',
           'answeredsec', 4, 'direction', 'inbound'));
    select direction into s from public.calling_call_events where telecmi_cmiuid = 'ZZC-9';
    tn := tn || text 'X an inbound CDR is stored as inbound'; td := td || coalesce(s, 'no row'); tp := tp || (s = 'inbound');
    r := pg_temp.cing(jsonb_build_object('type', 'cdr', 'to', '9000000089', 'cmiuuid', 'ZZC-10', 'status', 'answered', 'user', 'ZZC_103',
           'answeredsec', '11', 'direction', 'sideways'));
    select format('%s|%s|%s', status, billedsec, direction) into s from public.calling_call_events where telecmi_cmiuid = 'ZZC-10';
    tn := tn || text 'X seconds sent as text work; an unknown direction is stored as outbound'; td := td || coalesce(s, 'no row');
    tp := tp || (s = 'completed|11|outbound');
    r := pg_temp.cing(jsonb_build_object('type', 'cdr', 'to', 9000000089, 'cmiuuid', 'ZZC-11', 'status', 'answered', 'user', 'ZZC_103',
           'answeredsec', 'abc', 'filename', '../x.mp3', 'record', 'true'));
    select format('%s|%s|%s', status, coalesce(billedsec::text, 'null'), coalesce(recording_url, 'null')) into s from public.calling_call_events where telecmi_cmiuid = 'ZZC-11';
    tn := tn || text 'X bad seconds / bad file name: stored, no seconds, no recording link'; td := td || coalesce(s, 'no row');
    tp := tp || (s = 'answered|null|null');

    -- ── G. grants unchanged ──
    select format('%s|%s|%s|%s|%s', has_function_privilege('anon', p.oid, 'execute')::text, has_function_privilege('authenticated', p.oid, 'execute')::text,
                  has_function_privilege('service_role', p.oid, 'execute')::text, p.prosecdef::text, coalesce(array_to_string(p.proconfig, ','), '-'))
      into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'calling_telecmi_ingest';
    tn := tn || text 'G ingest: not anon, not authenticated, service role, definer, empty search_path'; td := td || s;
    tp := tp || (s = 'false|false|true|true|search_path=""');
    r := pg_temp.ccall(cA, 'select public.calling_telecmi_ingest(''{}''::jsonb)');
    tn := tn || text 'G a caller cannot run ingest'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.ccall(adm, 'select public.calling_telecmi_ingest(''{}''::jsonb)');
    tn := tn || text 'G an admin cannot run ingest either'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select test, pass, detail from pg_temp.run_calling_telecmi_cdr_tests();
