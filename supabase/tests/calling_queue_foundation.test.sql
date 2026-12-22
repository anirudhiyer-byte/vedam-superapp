-- Calling · Smart Queue foundation — tests for migration 0241 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call. The last statement
-- returns one row per test: test | pass | detail. Everything is rolled back at the end (ZDONE).
-- Fake data only (ZZCQF names / @example.invalid / 70000118xx phones). Refuses to run unless
-- app_flags.environment = 'staging'. Does not change any flag.

create or replace function pg_temp.cqf_user(p_tag text, p_role text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid(); e text := 'zzcqf-' || lower(p_tag) || '@example.invalid';
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, e, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, e, 'ZZCQF ' || p_tag) on conflict (id) do nothing;
  if p_role is not null then insert into public.user_roles (user_id, role) values (u, p_role::public.app_role); end if;
  return u;
end $$;

create or replace function pg_temp.cqf_call(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated; end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.cqf_rpc(p_fn text, p jsonb default null)
returns text language sql as $$
  select case when p is null then format('select public.%I()', p_fn) else format('select public.%I(%L::jsonb)', p_fn, p::text) end
$$;

create or replace function pg_temp.cqf_settings()
returns text language sql as $$
  select format('%s/%s/%s/%s/%s/%s/%s-%s/%s', lease_min, sla_min, callback_grace_min, max_attempts, retry_gap_min, fresh_quota,
                to_char(hours_start, 'HH24:MI'), to_char(hours_end, 'HH24:MI'), caller_capacity)
    from public.calling_settings where id = 1
$$;

create or replace function pg_temp.run_calling_queue_foundation_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; cA uuid; usr uuid; r jsonb; s text; s0 text; n int; n2 int;
  l1 uuid; l2 uuid; pipe text[]; t0 timestamptz := now(); lv smallint; rk double precision; rk2 double precision;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    adm := pg_temp.cqf_user('admin', 'admin');
    cA  := pg_temp.cqf_user('caller', 'caller');
    usr := pg_temp.cqf_user('plain');

    -- ── A. flags ──
    tn := tn || text 'A flags calling_autofill + calling_next_lead exist (seeded off)';
    select string_agg(key || '=' || value, ',' order by key) into s from public.app_flags where key in ('calling_autofill', 'calling_next_lead');
    td := td || coalesce(s, '∅'); tp := tp || (s = 'calling_autofill=off,calling_next_lead=off');

    -- ── B. settings ──
    s0 := pg_temp.cqf_settings();
    tn := tn || text 'B one settings row with the agreed defaults';
    td := td || s0; tp := tp || (s0 = '20/10/120/6/120/5/09:00-21:00/150' and (select count(*) from public.calling_settings) = 1);
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_settings_get'));
    tn := tn || text 'B admin get: values + both flags (read-only)';
    td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and (r->'settings'->>'lease_min')::int = 20 and r->'settings'->>'hours_start' = '09:00'
                 and r->'settings'->>'calling_autofill' = 'off' and r->'settings'->>'calling_next_lead' = 'off');
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_settings_save', '{"lease_min":"30","hours_start":"10:00","fresh_quota":7}'));
    tn := tn || text 'B admin save: partial save, other values kept, updated_by = admin';
    td := td || (r::text || ' ' || pg_temp.cqf_settings());
    tp := tp || (r->>'ok' = 'true' and pg_temp.cqf_settings() = '30/10/120/6/120/7/10:00-21:00/150'
                 and (select updated_by from public.calling_settings where id = 1) = adm);
    s0 := pg_temp.cqf_settings();
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_settings_save', '{"lease_min":25,"colour":"red"}'));
    tn := tn || text 'B unknown key refused, nothing saved';
    td := td || r::text; tp := tp || (r->>'error' = 'unknown_key' and r->>'key' = 'colour' and pg_temp.cqf_settings() = s0);
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_settings_save', '{"lease_min":"12.5"}'));
    tn := tn || text 'B not a whole number refused'; td := td || r::text; tp := tp || (r->>'error' = 'invalid_value' and pg_temp.cqf_settings() = s0);
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_settings_save', '{"lease_min":-5}'));
    tn := tn || text 'B negative number refused'; td := td || r::text; tp := tp || (r->>'error' = 'invalid_value' and pg_temp.cqf_settings() = s0);
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_settings_save', '{"hours_end":"25:00"}'));
    tn := tn || text 'B bad time refused'; td := td || r::text; tp := tp || (r->>'error' = 'invalid_value' and pg_temp.cqf_settings() = s0);
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_settings_save', '{"lease_min":0}'));
    tn := tn || text 'B out of range refused (lease 0)'; td := td || r::text; tp := tp || (r->>'error' = 'out_of_range' and pg_temp.cqf_settings() = s0);
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_settings_save', '{"hours_start":"22:00"}'));
    tn := tn || text 'B start after end refused'; td := td || r::text; tp := tp || (r->>'error' = 'out_of_range' and pg_temp.cqf_settings() = s0);
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_settings_save', '[1,2]'));
    tn := tn || text 'B not an object refused'; td := td || r::text; tp := tp || (r->>'error' = 'bad_request');
    r := pg_temp.cqf_call(cA, pg_temp.cqf_rpc('calling_settings_save', '{"lease_min":40}'));
    tn := tn || text 'B caller cannot save'; td := td || r::text; tp := tp || (r->>'message' = 'forbidden' and pg_temp.cqf_settings() = s0);
    r := pg_temp.cqf_call(usr, pg_temp.cqf_rpc('calling_settings_get'));
    tn := tn || text 'B plain user cannot read'; td := td || r::text; tp := tp || (r->>'message' = 'forbidden');
    r := pg_temp.cqf_call(null, pg_temp.cqf_rpc('calling_settings_get'), true);
    tn := tn || text 'B anon cannot read'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');

    -- ── C. stage rules ──
    select array_agg(m[1] order by m[1]) into pipe
      from pg_constraint c, regexp_matches(pg_get_constraintdef(c.oid), '''([a-z_]+)''::text', 'g') m
     where c.conrelid = 'public.vsat_pipeline'::regclass and pg_get_constraintdef(c.oid) like '%stage = ANY%';
    tn := tn || text 'C rules: every VSAT pipeline stage has a rule (+ no_application, not_registered = 22)';
    select string_agg(x, ',') into s from unnest(pipe) x where not exists (select 1 from public.calling_stage_rules r where r.stage = x);
    td := td || format('pipeline %s stages, rules %s, missing %s', cardinality(pipe), (select count(*) from public.calling_stage_rules), coalesce(s, 'none'));
    tp := tp || (cardinality(pipe) = 20 and s is null and (select count(*) from public.calling_stage_rules) = 22
                 and exists (select 1 from public.calling_stage_rules where stage = 'no_application' and kind = 'fresh')
                 and exists (select 1 from public.calling_stage_rules where stage = 'not_registered' and kind = 'fresh'));
    tn := tn || text 'C rules: kinds as approved (hot 12 / wait 3 / fresh 2 / closed 5)';
    select string_agg(kind || ':' || c, ',' order by kind) into s from (select kind, count(*) c from public.calling_stage_rules group by kind) x;
    td := td || s; tp := tp || (s = 'closed:5,fresh:2,hot:12,wait:3');
    tn := tn || text 'C rules: closed = enrolled, pi_not_cleared, vsat_not_cleared, offer_lapsed, offer_cancelled';
    select string_agg(stage, ',' order by stage) into s from public.calling_stage_rules where kind = 'closed';
    td := td || s; tp := tp || (s = 'enrolled,offer_cancelled,offer_lapsed,pi_not_cleared,vsat_not_cleared');
    tn := tn || text 'C rules: wait = exam_taken, interviewed, counselled';
    select string_agg(stage, ',' order by stage) into s from public.calling_stage_rules where kind = 'wait';
    td := td || s; tp := tp || (s = 'counselled,exam_taken,interviewed');
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_stage_rules_list'));
    tn := tn || text 'C admin list: 22 rows in order, first applied, last offer_cancelled';
    td := td || left(r::text, 200);
    tp := tp || (jsonb_array_length(r) = 22 and r->0->>'stage' = 'applied' and r->21->>'stage' = 'offer_cancelled' and r->0 ? 'script');
    r := pg_temp.cqf_call(cA, pg_temp.cqf_rpc('calling_stage_rules_list'));
    tn := tn || text 'C caller cannot list rules'; td := td || r::text; tp := tp || (r->>'message' = 'forbidden');

    -- ── D. one live lead per phone + import ──
    insert into public.calling_leads (name, phone, source) values ('ZZCQF One', '+91 70000 11801', 'manual') returning id into l1;
    tn := tn || text 'D a second live lead with the same phone is refused (23505)';
    begin
      insert into public.calling_leads (name, phone, source) values ('ZZCQF One again', '7000011801', 'manual');
      s := 'inserted';
    exception when unique_violation then s := 'unique_violation';
    end;
    td := td || s; tp := tp || (s = 'unique_violation');
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_import', jsonb_build_object('dedupe', false, 'source', 'csv',
           'rows', jsonb_build_array(jsonb_build_object('name', 'ZZCQF Imp dup', 'phone', '07000011801'),
                                     jsonb_build_object('name', 'ZZCQF Imp new', 'phone', '7000011802'),
                                     jsonb_build_object('name', 'ZZCQF Imp new twice', 'phone', '7000011802'),
                                     jsonb_build_object('name', 'ZZCQF Imp short', 'phone', '12345')))));
    tn := tn || text 'D import dedupe off: live duplicate + in-file duplicate skipped (not an error)';
    td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and (r->>'inserted')::int = 1 and (r->>'skipped')::int = 3
                 and (select count(*) from public.calling_leads where phone10 = '7000011801') = 1
                 and (select count(*) from public.calling_leads where phone10 = '7000011802') = 1);
    update public.calling_leads set is_trashed = true where id = l1;
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_import', jsonb_build_object('dedupe', false,
           'rows', jsonb_build_array(jsonb_build_object('name', 'ZZCQF After trash', 'phone', '7000011801')))));
    tn := tn || text 'D import dedupe off: a trashed lead with the phone does not block (as before)';
    td := td || r::text;
    tp := tp || ((r->>'inserted')::int = 1 and (select count(*) from public.calling_leads where phone10 = '7000011801') = 2
                 and (select count(*) from public.calling_leads where phone10 = '7000011801' and not is_trashed) = 1);
    r := pg_temp.cqf_call(adm, pg_temp.cqf_rpc('calling_import', jsonb_build_object(
           'rows', jsonb_build_array(jsonb_build_object('name', 'ZZCQF Dedupe on', 'phone', '7000011803'),
                                     jsonb_build_object('name', 'ZZCQF Dedupe on', 'phone', '7000011801')))));
    tn := tn || text 'D import dedupe on: unchanged (trashed or live match skipped)';
    td := td || r::text; tp := tp || ((r->>'inserted')::int = 1 and (r->>'skipped')::int = 1);
    r := pg_temp.cqf_call(cA, pg_temp.cqf_rpc('calling_import', '{"rows":[]}'));
    tn := tn || text 'D caller cannot import'; td := td || r::text; tp := tp || (r->>'message' = 'forbidden');

    -- ── E. queue slot (level + rank) ──
    select q.level, q.rank into lv, rk from public.calling__queue_slot('hot', false, 50, t0 - interval '30 minutes', t0 - interval '5 days', t0) q;
    tn := tn || text 'E hot, stage entered 30 min ago → L1, newest first (rank = entered time)';
    td := td || format('%s / %s', lv, rk); tp := tp || (lv = 1 and rk = extract(epoch from t0 - interval '30 minutes'));
    select q.level, q.rank into lv, rk from public.calling__queue_slot('hot', false, 50, t0 - interval '3 hours', t0 - interval '5 days', t0) q;
    tn := tn || text 'E hot, entered 3 h ago → L2, rank = weight·3600 − entered';
    td := td || format('%s / %s', lv, rk); tp := tp || (lv = 2 and rk = 50 * 3600.0 - extract(epoch from t0 - interval '3 hours'));
    select q.rank into rk2 from public.calling__queue_slot('hot', false, 40, t0 - interval '14 hours', t0, t0) q;
    tn := tn || text 'E 1 weight point = 1 hour: weight 40 waiting 14 h beats weight 50 waiting 3 h';
    td := td || format('%s > %s', rk2, rk); tp := tp || (rk2 > rk);
    select q.rank into rk2 from public.calling__queue_slot('hot', false, 40, t0 - interval '12 hours', t0, t0) q;
    tn := tn || text 'E … and weight 40 waiting 12 h stays behind weight 50 waiting 3 h';
    td := td || format('%s < %s', rk2, rk); tp := tp || (rk2 < rk);
    select q.level, q.rank into lv, rk from public.calling__queue_slot('fresh', false, 15, null, t0 - interval '47 hours', t0) q;
    tn := tn || text 'E fresh, arrived 47 h ago → L3 (newest first)';
    td := td || format('%s / %s', lv, rk); tp := tp || (lv = 3 and rk = extract(epoch from t0 - interval '47 hours'));
    select q.level into lv from public.calling__queue_slot('fresh', false, 15, null, t0 - interval '49 hours', t0) q;
    tn := tn || text 'E fresh, arrived 49 h ago → L5'; td := td || coalesce(lv::text, '∅'); tp := tp || (lv = 5);
    select q.level into lv from public.calling__queue_slot('wait', false, 20, t0 - interval '1 minute', t0, t0) q;
    tn := tn || text 'E waiting stage → L5'; td := td || coalesce(lv::text, '∅'); tp := tp || (lv = 5);
    select q.level into lv from public.calling__queue_slot('hot', true, 95, t0 - interval '1 minute', t0, t0) q;
    tn := tn || text 'E hot but on hold → L5'; td := td || coalesce(lv::text, '∅'); tp := tp || (lv = 5);
    select q.level, q.rank into lv, rk from public.calling__queue_slot('closed', false, 0, t0, t0, t0) q;
    tn := tn || text 'E closed → no level'; td := td || format('%s / %s', lv, rk); tp := tp || (lv is null and rk is null);
    select q.level into lv from public.calling__queue_slot(null, false, null, null, t0, t0) q;
    tn := tn || text 'E unknown stage → treated as waiting (L5)'; td := td || coalesce(lv::text, '∅'); tp := tp || (lv = 5);
    select q.rank into rk from public.calling__queue_slot('hot', false, 50, t0 - interval '3 hours', t0, t0) q;
    select q.rank into rk2 from public.calling__queue_slot('hot', false, 50, t0 - interval '3 hours', t0, t0 + interval '5 hours') q;
    tn := tn || text 'E rank does not change as time passes (no recompute needed)'; td := td || format('%s = %s', rk, rk2); tp := tp || (rk = rk2);

    -- ── F. realtime: one broadcast per insert as before; quiet only while calling.quiet = on ──
    select count(*) into n from realtime.messages where topic = 'calling_leads';
    insert into public.calling_leads (name, phone, source) values ('ZZCQF Rt 1', '7000011804', 'manual');
    select count(*) into n2 from realtime.messages where topic = 'calling_leads';
    tn := tn || text 'F realtime: normal insert still broadcasts once'; td := td || format('%s → %s', n, n2); tp := tp || (n2 = n + 1);
    perform set_config('calling.quiet', 'on', true);
    insert into public.calling_leads (name, phone, source) values ('ZZCQF Rt 2', '7000011805', 'manual');
    perform set_config('calling.quiet', '', true);
    select count(*) into n from realtime.messages where topic = 'calling_leads';
    tn := tn || text 'F realtime: no broadcast while calling.quiet = on'; td := td || format('%s → %s', n2, n); tp := tp || (n = n2);

    -- ── G. security ──
    tn := tn || text 'G new tables: RLS on, no policies, no browser access';
    select string_agg(c.relname, ',') into s from pg_class c
     where c.oid in ('public.calling_settings'::regclass, 'public.calling_stage_rules'::regclass, 'public.calling_queue'::regclass,
                     'public.calling_lead_events'::regclass, 'public.calling_sync_seen'::regclass)
       and (not c.relrowsecurity or exists (select 1 from pg_policy p where p.polrelid = c.oid)
            or has_table_privilege('authenticated', c.oid, 'select') or has_table_privilege('anon', c.oid, 'select')
            or has_table_privilege('authenticated', c.oid, 'insert') or has_table_privilege('authenticated', c.oid, 'update')
            or has_table_privilege('authenticated', c.oid, 'delete'));
    td := td || coalesce(s, 'ok'); tp := tp || (s is null);
    tn := tn || text 'G RPCs: signed-in only (role check inside), definer, empty search_path';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('calling_settings_get', 'calling_settings_save', 'calling_stage_rules_list', 'calling_import')
       and not (has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
                and p.prosecdef and p.proconfig = array['search_path=""']);
    td := td || coalesce(s, 'ok'); tp := tp || (s is null and (select count(*) from pg_proc where proname in ('calling_settings_get', 'calling_settings_save', 'calling_stage_rules_list', 'calling_import')) = 4);
    tn := tn || text 'G helpers: server only (no anon / authenticated), empty search_path';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('calling__settings_json', 'calling__queue_slot', 'rt__calling_assign')
       and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute')
            or p.proconfig is distinct from array['search_path=""']);
    td := td || coalesce(s, 'ok'); tp := tp || (s is null and (select count(*) from pg_proc where proname in ('calling__settings_json', 'calling__queue_slot', 'rt__calling_assign')) = 3);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(tn, tp, td) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_calling_queue_foundation_tests();
