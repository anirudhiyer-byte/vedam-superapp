-- Calling CRM · TeleCMI hardening — tests for migration 0233 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call. The last statement
-- returns one row per test: test | pass | detail. Everything is rolled back at the end (ZDONE).
-- Fake data only (ZZHARD names / zzhard emails). Refuses to run unless app_flags.environment = 'staging'.
--
-- Covers the bugs found in the 12 Dec 2026 review:
--   H  a CDR with a bad number is stored, never thrown away (duration 'abc', 12.5, -5, a 30-digit time)
--   S  the status is never 'completed' without proof; a later event with no numbers does not undo a result
--   U  one TeleCMI user id belongs to one caller only (function error + unique index)
--   L  log_attempt keeps a request id to 128 characters; a bad lead id is an answer, not an exception
--   F  a recording file name must be a plain file name, or no recording link is stored
--   T  a live lead wins over a trashed lead with the same number; a trashed-only number still matches
--   G  grants: the new helpers are private; ingest stays service-role only
-- The 0147 tests (calling_telecmi.test.sql) must still pass unchanged.

create or replace function pg_temp.hu(p_tag text, p_email text, p_role text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, p_email, 'ZZHARD ' || p_tag) on conflict (id) do nothing;
  if p_role is not null then insert into public.user_roles (user_id, role) values (u, p_role::public.app_role); end if;
  return u;
end $$;

-- run one statement as a signed-in user; an exception comes back as { sqlstate, message }
create or replace function pg_temp.hcall(p_uid uuid, p_sql text)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.hrpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- the webhook's call (service role / db owner); an exception comes back as { sqlstate, message }
create or replace function pg_temp.hing(p jsonb)
returns jsonb language plpgsql as $$
begin
  return public.calling_telecmi_ingest(p);
exception when others then return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.run_calling_telecmi_hardening_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; cA uuid; cB uuid; r jsonb; s text; n int; b boolean;
  lead1 uuid; leadT uuid; leadL uuid; leadX uuid;
  ms text := (extract(epoch from now()) * 1000)::bigint::text;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    adm := pg_temp.hu('admin', 'zzhard-admin@example.invalid', 'admin');
    cA  := pg_temp.hu('callerA', 'zzhard-a@example.invalid', 'caller');
    cB  := pg_temp.hu('callerB', 'zzhard-b@example.invalid', 'caller');
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZHARD Lead 1', '919000000071', 'manual', cA) returning id into lead1;
    update public.app_flags set value = 'on' where key = 'telecmi_enabled';
    r := pg_temp.hcall(adm, pg_temp.hrpc('calling_set_telecmi_agent', jsonb_build_object('user_id', cA, 'telecmi_user_id', 'ZZH_A')));

    -- ── H. a bad number never loses the CDR ──
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-1', 'agent', 'ZZH_A', 'to', '919000000071', 'duration', 'abc', 'billedsec', 'xyz'));
    select format('%s|%s', coalesce(duration::text, 'null'), coalesce(billedsec::text, 'null')) into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-1';
    tn := tn || text 'H duration "abc" is stored with no seconds, not thrown away'; td := td || (r::text || ' -> ' || coalesce(s, 'no row'));
    tp := tp || (r->>'ok' = 'true' and s = 'null|null');
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-2', 'agent', 'ZZH_A', 'to', '919000000071', 'duration', 12.5, 'billedsec', 12.5));
    select format('%s|%s|%s', coalesce(duration::text, 'null'), coalesce(billedsec::text, 'null'), status) into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-2';
    tn := tn || text 'H duration 12.5 is stored as 12 whole seconds, completed'; td := td || (r::text || ' -> ' || coalesce(s, 'no row'));
    tp := tp || (r->>'ok' = 'true' and s = '12|12|completed');
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-3', 'agent', 'ZZH_A', 'to', '919000000071', 'duration', '-5', 'time', repeat('9', 30)));
    select format('%s|%s', coalesce(duration::text, 'null'), coalesce(answered_at::text, 'null')) into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-3';
    tn := tn || text 'H a negative duration and a 30-digit time are ignored, the CDR is stored'; td := td || (r::text || ' -> ' || coalesce(s, 'no row'));
    tp := tp || (r->>'ok' = 'true' and s = 'null|null');
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-4', 'agent', 'ZZH_A', 'to', '919000000071', 'duration', ' 40 ', 'billedsec', '38', 'time', ms));
    select format('%s|%s|%s|%s', duration, billedsec, status, (answered_at is not null)::text) into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-4';
    tn := tn || text 'H normal numbers (as text, with spaces) still work'; td := td || coalesce(s, 'no row'); tp := tp || (s = '40|38|completed|true');
    delete from public.calling_call_events where telecmi_cmiuid like 'ZZH-%';

    -- ── S. status needs proof ──
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-10', 'agent', 'ZZH_A', 'to', '919000000071', 'status', 'ringing'));
    select status into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-10';
    tn := tn || text 'S a live event with no seconds is not "completed"'; td := td || coalesce(s, 'no row'); tp := tp || (s = 'initiated');
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-10', 'agent', 'ZZH_A', 'to', '919000000071', 'duration', 30, 'billedsec', 27, 'time', ms));
    select format('%s|%s', count(*), max(status)) into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-10';
    tn := tn || text 'S the CDR for the same call completes that row (one row)'; td := td || s; tp := tp || (s = '1|completed');
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-10', 'agent', 'ZZH_A', 'to', '919000000071', 'status', 'hangup'));
    select format('%s|%s|%s', status, duration, billedsec) into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-10';
    tn := tn || text 'S a later event with no seconds does not undo the result'; td := td || s; tp := tp || (s = 'completed|30|27');
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-11', 'agent', 'ZZH_A', 'to', '919000000071', 'duration', 9, 'billedsec', 0));
    select status into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-11';
    tn := tn || text 'S a duration with 0 billed seconds is "missed"'; td := td || coalesce(s, 'no row'); tp := tp || (s = 'missed');
    -- an attempt logged by the route, then a live event with no seconds: adopted, still 'initiated'
    delete from public.calling_call_events where lead_id = lead1;
    r := pg_temp.hcall(cA, pg_temp.hrpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', lead1, 'request_id', 'req_h')));
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-12', 'agent', 'ZZH_A', 'to', '919000000071', 'status', 'started'));
    select format('%s|%s|%s', count(*), max(status), max(telecmi_cmiuid)) into s from public.calling_call_events where lead_id = lead1;
    tn := tn || text 'S a live event adopts the logged attempt and leaves it "initiated"'; td := td || s; tp := tp || (s = '1|initiated|ZZH-12');
    -- a second call to the same number, whose attempt is not logged yet, must not take over the first call's row
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-13', 'agent', 'ZZH_A', 'to', '919000000071', 'status', 'started'));
    select format('%s|%s', count(*), string_agg(telecmi_cmiuid, ',' order by telecmi_cmiuid)) into s from public.calling_call_events where lead_id = lead1;
    tn := tn || text 'S a second call''s event does not overwrite the first call''s id'; td := td || s; tp := tp || (s = '2|ZZH-12,ZZH-13');
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-12', 'agent', 'ZZH_A', 'to', '919000000071', 'duration', 20, 'billedsec', 18));
    select format('%s|%s', status, billedsec) into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-12';
    tn := tn || text 'S the first call''s CDR still lands on the first call''s row'; td := td || s; tp := tp || (s = 'completed|18');
    delete from public.calling_call_events where lead_id = lead1;

    -- ── U. one TeleCMI user id, one caller ──
    r := pg_temp.hcall(adm, pg_temp.hrpc('calling_set_telecmi_agent', jsonb_build_object('user_id', cB, 'telecmi_user_id', 'ZZH_A')));
    tn := tn || text 'U a second caller cannot take a TeleCMI id that is in use'; td := td || r::text; tp := tp || (r->>'error' = 'telecmi_user_in_use');
    select count(*)::int into n from public.calling_telecmi_agents where telecmi_user_id = 'ZZH_A';
    tn := tn || text 'U the id still belongs to one caller only'; td := td || n::text; tp := tp || (n = 1);
    r := pg_temp.hcall(adm, pg_temp.hrpc('calling_set_telecmi_agent', jsonb_build_object('user_id', cA, 'telecmi_user_id', 'ZZH_A', 'call_mode', 'softphone')));
    select call_mode into s from public.calling_telecmi_agents where user_id = cA;
    tn := tn || text 'U a caller can still re-save their own id (mode changed)'; td := td || (r::text || ' ' || coalesce(s, 'null')); tp := tp || (r->>'ok' = 'true' and s = 'softphone');
    r := pg_temp.hcall(adm, pg_temp.hrpc('calling_set_telecmi_agent', jsonb_build_object('user_id', cB, 'telecmi_user_id', 'ZZH_B')));
    tn := tn || text 'U a different id for the second caller is accepted'; td := td || r::text; tp := tp || (r->>'ok' = 'true');
    select exists (select 1 from pg_index i join pg_class c on c.oid = i.indexrelid
                    where i.indrelid = 'public.calling_telecmi_agents'::regclass and i.indisunique and c.relname = 'calling_telecmi_agents_tid') into b;
    tn := tn || text 'U the unique index on the TeleCMI id exists'; td := td || b::text; tp := tp || b;
    begin
      update public.calling_telecmi_agents set telecmi_user_id = 'ZZH_A' where user_id = cB;
      tn := tn || text 'U the database itself refuses a duplicate id'; td := td || text 'update accepted'; tp := tp || false;
    exception when unique_violation then
      tn := tn || text 'U the database itself refuses a duplicate id'; td := td || text '23505'; tp := tp || true;
    end;

    -- ── L. log_attempt + lead id ──
    r := pg_temp.hcall(cA, pg_temp.hrpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', lead1, 'request_id', repeat('x', 100000))));
    select max(length(request_id)) into n from public.calling_call_events where lead_id = lead1;
    tn := tn || text 'L a 100,000-character request id is kept to 128 characters'; td := td || (r::text || ' len=' || coalesce(n::text, 'null')); tp := tp || (r->>'ok' = 'true' and n = 128);
    r := pg_temp.hcall(cA, pg_temp.hrpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', lead1, 'request_id', 'req_short')));
    select count(*)::int into n from public.calling_call_events where lead_id = lead1 and request_id = 'req_short';
    tn := tn || text 'L a normal request id is stored as it is'; td := td || n::text; tp := tp || (n = 1);
    r := pg_temp.hcall(cA, pg_temp.hrpc('calling_telecmi_prepare', jsonb_build_object('lead_id', 'not-a-uuid')));
    tn := tn || text 'L prepare with a bad lead id answers lead_not_found'; td := td || r::text; tp := tp || (r->>'error' = 'lead_not_found');
    r := pg_temp.hcall(cA, pg_temp.hrpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', 'not-a-uuid')));
    tn := tn || text 'L log_attempt with a bad lead id answers lead_not_found'; td := td || r::text; tp := tp || (r->>'error' = 'lead_not_found');
    r := pg_temp.hcall(cA, pg_temp.hrpc('calling_telecmi_prepare', jsonb_build_object('lead_id', lead1)));
    tn := tn || text 'L prepare with a good lead id still works'; td := td || r::text; tp := tp || (r->>'ok' = 'true' and r->>'to' = '919000000071');
    r := pg_temp.hcall(cB, pg_temp.hrpc('calling_telecmi_log_attempt', jsonb_build_object('lead_id', lead1)));
    tn := tn || text 'L another caller still cannot log an attempt on this lead'; td := td || r::text; tp := tp || (r->>'error' = 'not_your_lead');
    delete from public.calling_call_events where lead_id = lead1;

    -- ── F. recording file name ──
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-20', 'agent', 'ZZH_A', 'to', '919000000071', 'duration', 9, 'billedsec', 9, 'record', 'true', 'filename', '../a b?.mp3'));
    select format('%s|%s', coalesce(recording_file, 'null'), coalesce(recording_url, 'null')) into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-20';
    tn := tn || text 'F a file name with a path or odd characters gives no recording link'; td := td || (r::text || ' -> ' || coalesce(s, 'no row')); tp := tp || (r->>'ok' = 'true' and s = 'null|null');
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-21', 'agent', 'ZZH_A', 'to', '919000000071', 'duration', 9, 'billedsec', 9, 'record', 'true', 'filename', '..'));
    select format('%s|%s', coalesce(recording_file, 'null'), coalesce(recording_url, 'null')) into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-21';
    tn := tn || text 'F the file name ".." gives no recording link'; td := td || coalesce(s, 'no row'); tp := tp || (s = 'null|null');
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-22', 'agent', 'ZZH_A', 'to', '919000000071', 'duration', 9, 'billedsec', 9, 'record', 'true', 'filename', 'ok-1_2.mp3'));
    select format('%s|%s', coalesce(recording_file, 'null'), coalesce(recording_url, 'null')) into s from public.calling_call_events where telecmi_cmiuid = 'ZZH-22';
    tn := tn || text 'F a plain file name still gives the recording link'; td := td || coalesce(s, 'no row'); tp := tp || (s = 'ok-1_2.mp3|/api/calling/recording/ok-1_2.mp3');
    r := pg_temp.hcall(cA, pg_temp.hrpc('calling_recording_ok', jsonb_build_object('file', 'ok-1_2.mp3')));
    tn := tn || text 'F the caller may not hear that recording (0277: admins only)'; td := td || r::text; tp := tp || (r->>'ok' = 'false');

    -- ── T. trashed and live leads with the same number ──
    insert into public.calling_leads (name, phone, source, assigned_to, is_trashed) values ('ZZHARD trashed', '919000000072', 'manual', cA, true) returning id into leadT;
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZHARD live', '+91 90000 00072', 'manual', cB) returning id into leadL;
    -- the trashed lead is the one assigned to the calling caller (A), so the old rule would pick it
    r :=pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-30', 'agent', 'ZZH_A', 'to', '919000000072', 'duration', 9, 'billedsec', 9));
    select (lead_id = leadL) into b from public.calling_call_events where telecmi_cmiuid = 'ZZH-30';
    tn := tn || text 'T a live lead wins over a trashed lead with the same number'; td := td || coalesce(b::text, 'null'); tp := tp || coalesce(b, false);
    insert into public.calling_leads (name, phone, source, assigned_to, is_trashed) values ('ZZHARD trashed only', '919000000073', 'manual', cA, true) returning id into leadX;
    r := pg_temp.hing(jsonb_build_object('cmiuid', 'ZZH-31', 'agent', 'ZZH_A', 'to', '919000000073', 'duration', 9, 'billedsec', 9));
    select (lead_id = leadX) into b from public.calling_call_events where telecmi_cmiuid = 'ZZH-31';
    tn := tn || text 'T a number that only a trashed lead has still matches it (history kept)'; td := td || coalesce(b::text, 'null'); tp := tp || coalesce(b, false);

    -- ── G. grants ──
    select string_agg(p.proname || ':' || has_function_privilege('anon', p.oid, 'execute') || ':' || has_function_privilege('authenticated', p.oid, 'execute'), ' ' order by p.proname)
      into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('calling__int', 'calling__uuid');
    tn := tn || text 'G the new helpers are private (not anon, not authenticated)'; td := td || coalesce(s, 'missing'); tp := tp || (s = 'calling__int:false:false calling__uuid:false:false');
    select format('%s|%s|%s', has_function_privilege('anon', p.oid, 'execute')::text, has_function_privilege('authenticated', p.oid, 'execute')::text, has_function_privilege('service_role', p.oid, 'execute')::text)
      into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'calling_telecmi_ingest';
    tn := tn || text 'G ingest is still service-role only'; td := td || s; tp := tp || (s = 'false|false|true');
    select string_agg(p.proname || ':' || has_function_privilege('anon', p.oid, 'execute') || ':' || has_function_privilege('authenticated', p.oid, 'execute') || ':' || p.prosecdef || ':' || coalesce(array_to_string(p.proconfig, ','), '-'), ' ' order by p.proname)
      into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('calling_set_telecmi_agent', 'calling_telecmi_log_attempt', 'calling_telecmi_prepare');
    tn := tn || text 'G the three changed RPCs: not anon, authenticated, definer, empty search_path'; td := td || s;
    tp := tp || (s = 'calling_set_telecmi_agent:false:true:true:search_path="" calling_telecmi_log_attempt:false:true:true:search_path="" calling_telecmi_prepare:false:true:true:search_path=""');
    r := pg_temp.hcall(cA, 'select public.calling_telecmi_ingest(''{}''::jsonb)');
    tn := tn || text 'G a caller still cannot run ingest'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select test, pass, detail from pg_temp.run_calling_telecmi_hardening_tests();
