-- Calling CRM · TeleCMI click-to-call sends two CDRs (leg a + leg b) — tests for migration 0269 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call. The last statement
-- returns one row per test: test | pass | detail. Everything is rolled back at the end (ZDONE).
-- Fake data only (ZZLEG names / zzleg emails / 900000007x phones). Refuses to run unless
-- app_flags.environment = 'staging'.
--
-- Payloads are shaped like the two real CDRs of one staging call (22 Dec 2026): same request_id, own cmiuuid each,
-- leg a = the caller's own leg (dummy `to`, no filename), leg b = the student (real `to`, seconds, recording).
-- A lead with the dummy number exists here on purpose: leg a must not touch it.
--   A  a then b     B  b then a     L  leg a only     M  leg b missed     R  repeat CDRs
--   I  inbound leg a is still stored
--   N  no leg / no request_id / no direction / leg a without type = cdr: still stored, as in 0246
--   G  grants: ingest stays service-role only, definer, empty search_path
-- The 0147, 0233 and 0246 tests must still pass unchanged.

create or replace function pg_temp.cu(p_tag text, p_email text, p_role text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, p_email, 'ZZLEG ' || p_tag) on conflict (id) do nothing;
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

-- one leg of a click-to-call, shaped like TeleCMI's CDR
create or replace function pg_temp.cleg(p_leg text, p_to bigint, p_cmiuuid text, p_req text, p_status text, p_sec int, p_ms bigint)
returns jsonb language sql as $$
  select jsonb_strip_nulls(jsonb_build_object('type', 'cdr', 'leg', p_leg, 'appid', 1111113, 'to', p_to, 'cmiuuid', p_cmiuuid,
    'request_id', p_req, 'status', p_status, 'answeredsec', p_sec, 'user', 'ZZL_103', 'time', p_ms, 'direction', 'outbound',
    'record', case when p_leg = 'b' and p_sec > 0 then true end,
    'filename', case when p_leg = 'b' and p_sec > 0 then lower(p_cmiuuid) || '.mp3' end)) $$;

create or replace function pg_temp.run_calling_telecmi_two_leg_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; cA uuid; r jsonb; ign jsonb; s text; n0 int; n int;
  l1 uuid; l2 uuid; l3 uuid; l4 uuid; l5 uuid; ldummy uuid;
  dummy bigint := 919000000079;
  ms bigint := (extract(epoch from now()) * 1000)::bigint;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    adm := pg_temp.cu('admin', 'zzleg-admin@example.invalid', 'admin');
    cA  := pg_temp.cu('callerA', 'zzleg-a@example.invalid', 'caller');
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZLEG 1', '9000000071', 'manual', cA) returning id into l1;
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZLEG 2', '9000000072', 'manual', cA) returning id into l2;
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZLEG 3', '9000000073', 'manual', cA) returning id into l3;
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZLEG 4', '9000000074', 'manual', cA) returning id into l4;
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZLEG 5', '9000000075', 'manual', cA) returning id into l5;
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZLEG dummy', '9000000079', 'manual', cA) returning id into ldummy;
    update public.app_flags set value = 'on' where key = 'telecmi_enabled';
    r := pg_temp.ccall(adm, pg_temp.crpc('calling_set_telecmi_agent', jsonb_build_object('user_id', cA, 'telecmi_user_id', 'ZZL_103')));
    select count(*)::int into n0 from public.calling_call_events;
    ign := pg_temp.cing(jsonb_build_object('type', 'event', 'leg', 'a', 'cmiuuid', 'ZZL-EV'));   -- the N6 answer

    -- ── A. leg a, then leg b ──
    r := pg_temp.ccall(cA, pg_temp.crpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', l1, 'request_id', 'zzreq1')));
    r := pg_temp.cing(pg_temp.cleg('a', dummy, 'ZZL-1A', 'zzreq1', 'answered', 48, ms));
    tn := tn || text 'A leg a is answered exactly like an ignored live event'; td := td || r::text;
    tp := tp || (r = ign and r->>'ok' = 'true' and r->>'ignored' = 'true');
    select format('%s|%s|%s', count(*), max(status), coalesce(max(telecmi_cmiuid), 'null')) into s from public.calling_call_events where lead_id = l1;
    tn := tn || text 'A after leg a the logged attempt is untouched'; td := td || s; tp := tp || (s = '1|initiated|null');
    r := pg_temp.cing(pg_temp.cleg('b', 919000000071, 'ZZL-1B', 'zzreq1', 'answered', 41, ms));
    select format('%s|%s|%s|%s|%s|%s|%s', count(*), max(status), max(billedsec), max(telecmi_cmiuid), max(request_id), max(recording_url), bool_and(caller_id = cA)::text)
      into s from public.calling_call_events where lead_id = l1;
    tn := tn || text 'A leg b fills the attempt: one completed row, 41 s, recording, caller'; td := td || s;
    tp := tp || (s = '1|completed|41|ZZL-1B|zzreq1|/api/calling/recording/zzl-1b.mp3|true');
    select count(*)::int - n0 into n from public.calling_call_events;
    tn := tn || text 'A one call = one row in the whole table'; td := td || n::text; tp := tp || (n = 1);

    -- ── B. leg b, then leg a ──
    r := pg_temp.ccall(cA, pg_temp.crpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', l2, 'request_id', 'zzreq2')));
    r := pg_temp.cing(pg_temp.cleg('b', 919000000072, 'ZZL-2B', 'zzreq2', 'answered', 30, ms));
    r := pg_temp.cing(pg_temp.cleg('a', dummy, 'ZZL-2A', 'zzreq2', 'answered', 37, ms));
    select format('%s|%s|%s|%s|%s', count(*), max(status), max(billedsec), max(telecmi_cmiuid), max(raw->>'leg')) into s from public.calling_call_events where lead_id = l2;
    tn := tn || text 'B a later leg a changes nothing on the finished call'; td := td || s; tp := tp || (s = '1|completed|30|ZZL-2B|b');
    select count(*)::int - n0 into n from public.calling_call_events;
    tn := tn || text 'B one call = one row in the whole table'; td := td || n::text; tp := tp || (n = 2);

    -- ── L. leg a only (the student leg never came) ──
    r := pg_temp.ccall(cA, pg_temp.crpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', l3, 'request_id', 'zzreq3')));
    r := pg_temp.cing(pg_temp.cleg('a', dummy, 'ZZL-3A', 'zzreq3', 'missed', null, ms));
    select format('%s|%s|%s', r->>'ignored', count(*), max(status)) into s from public.calling_call_events where lead_id = l3;
    tn := tn || text 'L leg a only (missed): ignored, the attempt stays initiated'; td := td || s; tp := tp || (s = 'true|1|initiated');
    select count(*)::int - n0 into n from public.calling_call_events;
    tn := tn || text 'L no extra row'; td := td || n::text; tp := tp || (n = 3);

    -- ── M. leg b missed ──
    r := pg_temp.ccall(cA, pg_temp.crpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', l4, 'request_id', 'zzreq4')));
    r := pg_temp.cing(pg_temp.cleg('a', dummy, 'ZZL-4A', 'zzreq4', 'answered', 20, ms));
    r := pg_temp.cing(pg_temp.cleg('b', 919000000074, 'ZZL-4B', 'zzreq4', 'missed', null, ms));
    select format('%s|%s|%s|%s', count(*), max(status), coalesce(max(billedsec)::text, 'null'), max(telecmi_cmiuid)) into s from public.calling_call_events where lead_id = l4;
    tn := tn || text 'M caller answered, student missed: one row, missed, no talk seconds'; td := td || s; tp := tp || (s = '1|missed|null|ZZL-4B');

    -- ── R. every CDR twice ──
    r := pg_temp.ccall(cA, pg_temp.crpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', l5, 'request_id', 'zzreq5')));
    r := pg_temp.cing(pg_temp.cleg('a', dummy, 'ZZL-5A', 'zzreq5', 'answered', 19, ms));
    r := pg_temp.cing(pg_temp.cleg('b', 919000000075, 'ZZL-5B', 'zzreq5', 'answered', 12, ms));
    r := pg_temp.cing(pg_temp.cleg('a', dummy, 'ZZL-5A', 'zzreq5', 'answered', 19, ms));
    r := pg_temp.cing(pg_temp.cleg('b', 919000000075, 'ZZL-5B', 'zzreq5', 'answered', 12, ms));
    select format('%s|%s|%s', count(*), max(status), max(billedsec)) into s from public.calling_call_events where lead_id = l5;
    tn := tn || text 'R both CDRs twice: still one completed row'; td := td || s; tp := tp || (s = '1|completed|12');
    select count(*)::int - n0 into n from public.calling_call_events;
    tn := tn || text 'R five calls = five rows in the whole table'; td := td || n::text; tp := tp || (n = 5);

    -- the dummy number's own lead was never touched by any leg a above
    select format('%s|%s', (select count(*) from public.calling_call_events where lead_id = ldummy), coalesce(last_called_at::text, 'null')) into s
      from public.calling_leads where id = ldummy;
    tn := tn || text 'A/B/L/M/R leg a never touched the dummy-number lead (no row, no last_called_at)'; td := td || s; tp := tp || (s = '0|null');

    -- ── I. inbound leg a is a real call ──
    r := pg_temp.cing(pg_temp.cleg('a', 919000000071, 'ZZL-6', 'zzreq6', 'answered', 15, ms) || '{"direction":"inbound"}');
    select format('%s|%s|%s|%s', coalesce(r->>'ignored', 'null'), status, billedsec, direction) into s from public.calling_call_events where telecmi_cmiuid = 'ZZL-6';
    tn := tn || text 'I an inbound leg a is still stored'; td := td || coalesce(s, 'no row'); tp := tp || (coalesce(s, '') = 'null|completed|15|inbound');

    -- ── N. anything short of the full rule is stored, as in 0246 ──
    r := pg_temp.cing(pg_temp.cleg('a', 919000000071, 'ZZL-7', 'zzreq7', 'answered', 16, ms) - 'leg');
    select format('%s|%s', status, billedsec) into s from public.calling_call_events where telecmi_cmiuid = 'ZZL-7';
    tn := tn || text 'N a CDR without leg is still stored'; td := td || coalesce(s, 'no row'); tp := tp || (coalesce(s, '') = 'completed|16');
    r := pg_temp.cing(pg_temp.cleg('a', 919000000071, 'ZZL-8', null, 'answered', 17, ms));
    r := pg_temp.cing(pg_temp.cleg('a', 919000000071, 'ZZL-9', '', 'answered', 18, ms));
    select string_agg(format('%s|%s', status, billedsec), ',' order by telecmi_cmiuid) into s from public.calling_call_events where telecmi_cmiuid in ('ZZL-8', 'ZZL-9');
    tn := tn || text 'N leg a with a missing or empty request_id is still stored'; td := td || coalesce(s, 'no row'); tp := tp || (coalesce(s, '') = 'completed|17,completed|18');
    r := pg_temp.cing(pg_temp.cleg('a', 919000000071, 'ZZL-10', 'zzreq10', 'answered', 21, ms) - 'direction');
    select format('%s|%s|%s', status, billedsec, direction) into s from public.calling_call_events where telecmi_cmiuid = 'ZZL-10';
    tn := tn || text 'N leg a without a direction is still stored'; td := td || coalesce(s, 'no row'); tp := tp || (coalesce(s, '') = 'completed|21|outbound');
    r := pg_temp.cing(pg_temp.cleg('a', 919000000071, 'ZZL-11', 'zzreq11', 'answered', 22, ms) - 'type');
    select format('%s|%s', status, billedsec) into s from public.calling_call_events where telecmi_cmiuid = 'ZZL-11';
    tn := tn || text 'N leg a without type = cdr is still stored'; td := td || coalesce(s, 'no row'); tp := tp || (coalesce(s, '') = 'completed|22');

    -- ── G. grants unchanged ──
    select format('%s|%s|%s|%s|%s', has_function_privilege('anon', p.oid, 'execute')::text, has_function_privilege('authenticated', p.oid, 'execute')::text,
                  has_function_privilege('service_role', p.oid, 'execute')::text, p.prosecdef::text, coalesce(array_to_string(p.proconfig, ','), '-'))
      into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'calling_telecmi_ingest';
    tn := tn || text 'G ingest: not anon, not authenticated, service role, definer, empty search_path'; td := td || s;
    tp := tp || (s = 'false|false|true|true|search_path=""');
    r := pg_temp.ccall(cA, 'select public.calling_telecmi_ingest(''{}''::jsonb)');
    tn := tn || text 'G a caller cannot run ingest'; td := td || r::text; tp := tp || (coalesce(r->>'sqlstate', '') = '42501');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select test, pass, detail from pg_temp.run_calling_telecmi_two_leg_tests();
