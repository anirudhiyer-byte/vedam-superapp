-- Calling · Smart Queue part 2 (Next Lead, dispositions, callback lock) — tests for migration 0243 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call. The last statement returns one row
-- per test: test | pass | detail. Everything is rolled back at the end (ZDONE), including the two calling flags and
-- the settings, which the test changes only inside its own transaction. elevate_webhook is never touched.
-- Fake data only (ZZCNL names / @example.invalid / 70000123xx phones). Inside the transaction every other calling
-- lead is trashed so the queue holds only test leads (rolled back too). Refuses to run unless
-- app_flags.environment = 'staging'. Run it between 06:05 and 21:50 IST (callbacks must fall inside calling hours).

create or replace function pg_temp.cnl_user(p_tag text, p_role text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid(); e text := 'zzcnl-' || lower(p_tag) || '@example.invalid';
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, e, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, e, 'ZZCNL ' || p_tag) on conflict (id) do update set full_name = excluded.full_name;
  if p_role is not null then insert into public.user_roles (user_id, role) values (u, p_role::public.app_role); end if;
  return u;
end $$;

create or replace function pg_temp.cnl_lead(p_tag text, p_mobile text, p_created timestamptz)
returns uuid language plpgsql as $$
declare u uuid := pg_temp.cnl_user(p_tag);
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, registered_mobile, lead_source, created_at, lead_stage,
                                   primary_utm_source, primary_utm_medium, primary_utm_campaign)
    values (u, 'ZZCNL ' || p_tag, 'zzcnl-' || lower(p_tag) || '@example.invalid', p_mobile, 'Website', p_created, 'lead',
            'GOOGLE', 'cpc', 'ZZ Campaign');
  return u;
end $$;

create or replace function pg_temp.cnl_app(p_id text, p_user uuid, p_date uuid, p_stage text, p_status text default 'active')
returns text language plpgsql as $$
begin
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id,
    class10_year, class10_percentage, class10_maths_percentage, class12_year, class12_percentage, class12_maths_percentage,
    marks_physics_12, marks_chemistry_12, marks_maths_12, exam_percentile, exam_obtained_marks, exam_max_marks, vps_score)
  values (p_id, p_user, p_id, 'ZZCNL ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune', p_date,
    2024, 90, 85, 2026, 80, 70, 70, 70, 70, 80, 40, 50, 8.43);
  update public.application_manager set exam_given = true where application_id = p_id;
  perform public.vsat__move(p_id, p_stage, p_status, 'zz test', 'system', null, null);
  return p_id;
end $$;

create or replace function pg_temp.cnl_call(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated; end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.cnl_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

create or replace function pg_temp.cnl_next(p_uid uuid, p jsonb default '{}'::jsonb)
returns jsonb language sql as $$ select pg_temp.cnl_call(p_uid, pg_temp.cnl_rpc('calling_next_lead', p)) $$;

create or replace function pg_temp.cnl_dispose(p_uid uuid, p jsonb)
returns jsonb language sql as $$ select pg_temp.cnl_call(p_uid, pg_temp.cnl_rpc('calling_dispose', p)) $$;

create or replace function pg_temp.cnl_id(p_p10 text)
returns uuid language sql as $$ select id from public.calling_leads where phone10 = p_p10 and not is_trashed $$;

create or replace function pg_temp.cnl_q(p_id uuid)
returns public.calling_queue language sql as $$ select * from public.calling_queue where lead_id = p_id $$;

-- an IST wall-clock time today (or tomorrow) as timestamptz
create or replace function pg_temp.cnl_ist(p_day int, p_time time)
returns timestamptz language sql as $$
  select (((now() at time zone 'Asia/Kolkata')::date + p_day) + p_time) at time zone 'Asia/Kolkata'
$$;

create or replace function pg_temp.run_calling_next_lead_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; cA uuid; cB uuid; cC uuid; u0 uuid; d uuid; r jsonb; r2 jsonb; s text; n int; n2 int; ob int; rt int; t0 timestamptz;
  smoke_p uuid; stg_p uuid; smoke uuid; stg uuid; l10 uuid; l11 uuid; l12 uuid; l13 uuid; own2 uuid; p1 uuid; p2 uuid; v uuid;
  q public.calling_queue; cl public.calling_leads; v_cbt timestamptz; v_grace int; v_fetch bigint;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    if (now() at time zone 'Asia/Kolkata')::time not between '06:05' and '21:50' then
      raise exception 'run between 06:05 and 21:50 IST (callbacks must fall inside calling hours)';
    end if;
    t0 := now();
    update public.calling_settings set hours_start = '06:00', hours_end = '23:00', lease_min = 20, callback_grace_min = 120,
                                      max_attempts = 6, retry_gap_min = 120, fresh_quota = 5 where id = 1;
    v_grace := 120;

    adm := pg_temp.cnl_user('admin', 'admin');
    cA  := pg_temp.cnl_user('callerA', 'caller');
    cB  := pg_temp.cnl_user('callerB', 'caller');
    cC  := pg_temp.cnl_user('callerC', 'caller');
    u0  := pg_temp.cnl_user('student');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
      values ('ZZCNL batch', 'zz-cnl', current_date, now(), now() + interval '2 hours') returning id into d;

    -- VSAT leads: smoke (hot, just booked → L1) and stg (applied 50 h ago → L2)
    smoke_p := pg_temp.cnl_lead('smoke', '7000012301', t0 - interval '1 day');
    stg_p   := pg_temp.cnl_lead('stg',   '7000012302', t0 - interval '5 days');
    perform pg_temp.cnl_app('ZZCNL-A1', smoke_p, d, 'booked');
    perform pg_temp.cnl_app('ZZCNL-A2', stg_p, d, 'applied');
    update public.vsat_pipeline set stage_changed_at = t0 - interval '50 hours' where application_id = 'ZZCNL-A2';
    -- CSV leads 7000012310..19 (not registered, fresh → L3)
    r := pg_temp.cnl_call(adm, pg_temp.cnl_rpc('calling_import', jsonb_build_object('source', 'csv', 'rows',
           (select jsonb_agg(jsonb_build_object('name', 'ZZCNL csv ' || i, 'phone', '70000123' || i)) from generate_series(10, 19) i))));
    l10 := pg_temp.cnl_id('7000012310'); l11 := pg_temp.cnl_id('7000012311');
    l12 := pg_temp.cnl_id('7000012312'); l13 := pg_temp.cnl_id('7000012313');
    r := pg_temp.cnl_call(adm, pg_temp.cnl_rpc('calling_assign', jsonb_build_object('ids', jsonb_build_array(l10, l11), 'assignee', cA)));
    r := pg_temp.cnl_call(adm, pg_temp.cnl_rpc('calling_assign', jsonb_build_object('ids', jsonb_build_array(l12), 'assignee', cB)));
    r := pg_temp.cnl_call(adm, pg_temp.cnl_rpc('calling_assign', jsonb_build_object('ids', jsonb_build_array(l13), 'assignee', cC)));
    select count(*) into ob from public.elevate_outbox;

    -- ── A. flags off = today's behaviour ──
    r := pg_temp.cnl_next(cA);
    tn := tn || text 'A next lead with the flag off → off'; td := td || r::text; tp := tp || (r->>'error' = 'off');
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', l10, 'outcome', 'connected'));
    tn := tn || text 'A dispose with the flag off → off'; td := td || r::text; tp := tp || (r->>'error' = 'off');
    r := pg_temp.cnl_call(cA, 'select public.calling_next_lead_flags()');
    tn := tn || text 'A flags read by a caller: both off'; td := td || r::text;
    tp := tp || (r = '{"next_lead": false, "queue": false}'::jsonb);
    r := pg_temp.cnl_call(cA, pg_temp.cnl_rpc('calling_my_queue', '{}'::jsonb));
    r2 := pg_temp.cnl_call(cA, pg_temp.cnl_rpc('calling_log_update', jsonb_build_object('id', l10, 'remarks', 'zz old flow')));
    tn := tn || text 'A old console works: my queue (2 leads) + log update';
    td := td || ((r->>'total') || ' / ' || r2::text);
    tp := tp || ((r->>'total')::int = 2 and r2->>'ok' = 'true');
    update public.app_flags set value = 'on' where key = 'calling_next_lead';
    r := pg_temp.cnl_next(cA);
    tn := tn || text 'A next lead on but auto-fill off → queue_off'; td := td || r::text; tp := tp || (r->>'error' = 'queue_off');

    -- flags on, fill the queue, keep only test leads live (inside this transaction)
    update public.app_flags set value = 'on' where key = 'calling_autofill';
    r := public.calling__tick();
    update public.calling_leads set is_trashed = true where not is_trashed and phone10 not like '70000123%';
    smoke := pg_temp.cnl_id('7000012301'); stg := pg_temp.cnl_id('7000012302');
    tn := tn || text 'A setup: job ok, queue levels as expected';
    s := format('smoke %s/%s stg %s/%s l10 %s/%s l12 %s/%s l14 %s/%s', (pg_temp.cnl_q(smoke)).level, (pg_temp.cnl_q(smoke)).owner is null,
                (pg_temp.cnl_q(stg)).level, (pg_temp.cnl_q(stg)).owner is null, (pg_temp.cnl_q(l10)).level, (pg_temp.cnl_q(l10)).owner = cA,
                (pg_temp.cnl_q(l12)).level, (pg_temp.cnl_q(l12)).owner = cB,
                (pg_temp.cnl_q(pg_temp.cnl_id('7000012314'))).level, (pg_temp.cnl_q(pg_temp.cnl_id('7000012314'))).owner is null);
    td := td || (r::text || ' · ' || s);
    tp := tp || (r->>'ok' = 'true' and s = 'smoke 1/t stg 2/t l10 3/t l12 3/t l14 3/t');
    -- stg goes to caller A (assigned after the sync, so the trigger must carry the owner)
    r := pg_temp.cnl_call(adm, pg_temp.cnl_rpc('calling_assign', jsonb_build_object('ids', jsonb_build_array(stg), 'assignee', cA)));
    tn := tn || text 'A owner follows an admin assignment (trigger)'; td := td || coalesce((pg_temp.cnl_q(stg)).owner::text, '∅');
    tp := tp || ((pg_temp.cnl_q(stg)).owner = cA);

    -- ── B. security ──
    r := pg_temp.cnl_call(null, 'select public.calling_next_lead(''{}''::jsonb)', true);
    tn := tn || text 'B anon cannot take a lead'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.cnl_next(u0);
    tn := tn || text 'B a non-caller cannot take a lead'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.cnl_next(adm);
    tn := tn || text 'B an admin (not a caller) cannot take a lead'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.cnl_call(null, pg_temp.cnl_rpc('calling_dispose', jsonb_build_object('lead_id', l10, 'outcome', 'dnd')), true);
    r2 := pg_temp.cnl_dispose(u0, jsonb_build_object('lead_id', l10, 'outcome', 'dnd'));
    tn := tn || text 'B anon / non-caller cannot dispose'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501');
    r := pg_temp.cnl_call(null, 'select public.calling_my_callbacks()', true);
    r2 := pg_temp.cnl_call(u0, 'select public.calling_next_lead_flags()');
    tn := tn || text 'B anon my callbacks / non-caller flags refused'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501');
    r := pg_temp.cnl_next(cA, '{"x":1}');
    r2 := pg_temp.cnl_next(cA, '{"peek":"yes"}');
    tn := tn || text 'B next lead: unknown key / bad peek rejected'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'error' = 'unknown_key' and r->>'key' = 'x' and r2->>'error' = 'invalid_value');
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', l10, 'outcome', 'connected', 'call_status', 'connected'));
    r2 := pg_temp.cnl_dispose(cA, '[]'::jsonb);
    tn := tn || text 'B dispose: unknown key / not an object rejected'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'error' = 'unknown_key' and r->>'key' = 'call_status' and r2->>'error' = 'bad_request');
    r := pg_temp.cnl_call(cA, pg_temp.cnl_rpc('calling_alerts', '{}'::jsonb));
    tn := tn || text 'B a caller cannot read admin alerts'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.cnl_call(adm, pg_temp.cnl_rpc('calling_alerts', '{"limit":500}'));
    r2 := pg_temp.cnl_call(adm, pg_temp.cnl_rpc('calling_alerts', '{"x":1}'));
    tn := tn || text 'B alerts: bad limit / unknown key rejected'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'error' = 'invalid_value' and r2->>'error' = 'unknown_key');
    r := pg_temp.cnl_call(cA, 'select to_jsonb(count(*)) from public.calling_caller_state');
    tn := tn || text 'B callers cannot read calling_caller_state'; td := td || r::text;
    tp := tp || (r->>'sqlstate' = '42501' and (select relrowsecurity from pg_class where oid = 'public.calling_caller_state'::regclass));
    r := pg_temp.cnl_call(cA, 'select public.calling__lead_card(gen_random_uuid())');
    tn := tn || text 'B the lead card helper is server only'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    tn := tn || text 'B new functions: definer + empty search_path; helpers not callable by clients; RPCs not by anon';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public'
       and p.proname in ('calling__flag_on', 'calling__hours', 'calling__user_name', 'calling__lead_card', 'calling__queue_owner_sync',
                         'calling__slot', 'calling_next_lead_flags', 'calling_next_lead', 'calling_dispose', 'calling_my_callbacks',
                         'calling_alerts', 'calling__tick')
       and ((p.proname <> 'calling__slot' and not p.prosecdef)
            or p.proconfig is distinct from array['search_path=""']
            or has_function_privilege('anon', p.oid, 'execute')
            or (p.proname like 'calling\_\_%' and has_function_privilege('authenticated', p.oid, 'execute'))
            or (p.proname not like 'calling\_\_%' and not has_function_privilege('authenticated', p.oid, 'execute')));
    td := td || coalesce(s, 'ok'); tp := tp || (s is null);
    r := pg_temp.cnl_next(cA, '{"peek":true}');
    tn := tn || text 'B peek with no lead held: nothing taken'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and r->'lead' = 'null'::jsonb
                 and not exists (select 1 from public.calling_caller_state where user_id = cA)
                 and not exists (select 1 from public.calling_queue where lease_owner = cA));

    -- ── C. caller flow ──
    select count(*) into rt from realtime.messages where topic = 'calling_leads';
    r := pg_temp.cnl_next(cA);
    q := pg_temp.cnl_q(smoke); cl := (select x from public.calling_leads x where x.id = smoke);
    tn := tn || text 'C1 a pool L1 lead comes before my own L2/L3; claiming makes me the owner';
    td := td || left(r::text, 300);
    tp := tp || (r->>'ok' = 'true' and (r->'lead'->>'id')::uuid = smoke and r->>'pending' = 'false'
                 and cl.assigned_to = cA and cl.assigned_by = cA and q.owner = cA and q.lease_owner = cA
                 and q.lease_until = t0 + interval '20 minutes'
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = smoke and e.kind = 'claim'
                             and e.actor = cA and e.after->>'from' = 'pool'));
    tn := tn || text 'C1 the card: stage, reason, script, live source';
    td := td || coalesce((r->'lead'->>'stage') || ' / ' || (r->'lead'->'source')::text, '∅');
    tp := tp || (r->'lead'->>'stage' = 'booked' and r->'lead'->>'kind' = 'hot' and (r->'lead'->>'reason') is not null
                 and r->'lead'->'source'->>'utm_source' = 'GOOGLE' and r->'lead'->'source'->>'lead_source' = 'Website');
    tn := tn || text 'C1 a claim sends no realtime broadcast'; select count(*) into n from realtime.messages where topic = 'calling_leads';
    td := td || format('%s → %s', rt, n); tp := tp || (n = rt);

    r := pg_temp.cnl_next(cA);
    tn := tn || text 'C2 one lead at a time: Next Lead returns the same lead until disposed';
    td := td || left(r::text, 120);
    tp := tp || (r->>'pending' = 'true' and (r->'lead'->>'id')::uuid = smoke
                 and (select count(*) from public.calling_queue where lease_owner = cA) = 1);
    tn := tn || text 'C2 the database allows one lease per caller';
    begin
      update public.calling_queue set lease_owner = cA, lease_until = now() + interval '1 hour' where lead_id = l10;
      td := td || text 'second lease accepted'; tp := tp || false;
    exception when unique_violation then td := td || text 'unique_violation'; tp := tp || true;
    end;

    v_cbt := t0 + interval '1 hour';
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', smoke, 'outcome', 'callback', 'callback_at', v_cbt, 'note', 'zz call after 5'));
    q := pg_temp.cnl_q(smoke); cl := (select x from public.calling_leads x where x.id = smoke);
    tn := tn || text 'C3 callback: L0, locked to me, lease released, lead fields written';
    td := td || (r::text || format(' · L%s cb=%s by=%s n=%s', q.level, q.callback_at = v_cbt, q.callback_by = cA, q.callback_count));
    tp := tp || (r->>'ok' = 'true' and q.level = 0 and q.callback_at = v_cbt and q.callback_by = cA and q.callback_count = 1
                 and q.lease_owner is null and cl.call_status = 'connected' and cl.disposition = 'callback'
                 and cl.next_followup_at = v_cbt and cl.remarks = 'zz call after 5'
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = smoke and e.kind = 'disposition' and e.note = 'zz call after 5')
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = smoke and e.kind = 'callback_set'));
    r := pg_temp.cnl_call(cA, 'select public.calling_my_callbacks()');
    r2 := pg_temp.cnl_call(cB, 'select public.calling_my_callbacks()');
    tn := tn || text 'C3 My callbacks: mine shows it (not due), caller B sees none';
    td := td || (left(r::text, 150) || ' / ' || r2::text);
    tp := tp || (jsonb_array_length(r) = 1 and (r->0->>'lead_id')::uuid = smoke and r->0->>'due' = 'false' and r2 = '[]'::jsonb);

    r := pg_temp.cnl_next(cA);
    tn := tn || text 'C4 a callback not yet due is not offered; my own L2 comes next';
    td := td || left(r::text, 120); tp := tp || ((r->'lead'->>'id')::uuid = stg and (r->'lead'->>'level')::int = 2);
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', stg, 'outcome', 'not_connected'));
    q := pg_temp.cnl_q(stg);
    tn := tn || text 'C5 not connected: attempt 1, L4 retry after the gap';
    td := td || (r::text || format(' · L%s %s a=%s', q.level, q.hold, q.attempts));
    tp := tp || (q.level = 4 and q.hold = 'retry' and q.attempts = 1 and q.next_at = t0 + interval '120 minutes'
                 and (select call_status from public.calling_leads where id = stg) = 'not_connected');

    r := pg_temp.cnl_next(cA);
    v := (r->'lead'->>'id')::uuid;
    tn := tn || text 'C6 within a level my own lead comes before the pool';
    td := td || coalesce(v::text, '∅'); tp := tp || (v in (l10, l11) and r->>'pending' = 'false');
    own2 := case when v = l10 then l11 else l10 end;
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', v, 'outcome', 'connected'));
    tn := tn || text 'C6 connected: not offered again for 24 h';
    td := td || r::text; tp := tp || ((pg_temp.cnl_q(v)).next_at = t0 + interval '24 hours' and (pg_temp.cnl_q(v)).level = 3);

    -- smoke: the callback falls due → it is the first lead for its owner
    update public.calling_queue set callback_at = t0 - interval '1 minute' where lead_id = smoke;
    r := pg_temp.cnl_next(cA);
    tn := tn || text 'C7 SMOKE lead_manager → job → next lead → callback → due → owner''s L0 first';
    td := td || left(r::text, 120);
    tp := tp || ((r->'lead'->>'id')::uuid = smoke and (r->'lead'->>'level')::int = 0
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = smoke and e.kind = 'claim' and e.after->>'from' = 'callback'));

    update public.calling_queue set lease_until = t0 - interval '1 second' where lead_id = smoke;
    r := public.calling__tick();
    q := pg_temp.cnl_q(smoke);
    tn := tn || text 'C8 callback lock survives lease expiry';
    td := td || (r::text || format(' · L%s owner=%s lease=%s', q.level, q.owner = cA, q.lease_owner));
    tp := tp || (r->>'ok' = 'true' and (r->>'leases_expired')::int >= 1 and q.lease_owner is null and q.level = 0
                 and q.callback_at is not null and q.owner = cA and (select assigned_to from public.calling_leads where id = smoke) = cA
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = smoke and e.kind = 'lease_expired' and e.after->>'why' = 'expired'));

    r := pg_temp.cnl_next(cB);
    tn := tn || text 'C9 another caller never gets a lead with a callback lock (even when due)';
    td := td || left(r::text, 120); tp := tp || ((r->'lead'->>'id')::uuid = l12);
    r := pg_temp.cnl_dispose(cB, jsonb_build_object('lead_id', smoke, 'outcome', 'connected'));
    r2 := pg_temp.cnl_call(cB, pg_temp.cnl_rpc('calling_log_update', jsonb_build_object('id', smoke, 'remarks', 'zz steal')));
    tn := tn || text 'C10 a caller cannot update another caller''s lead (dispose / old update)';
    td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'error' = 'not_your_lead' and r2->>'error' = 'not_your_lead' and (pg_temp.cnl_q(smoke)).callback_at is not null);
    r := pg_temp.cnl_dispose(cB, jsonb_build_object('lead_id', l12, 'outcome', 'wrong_number'));
    q := pg_temp.cnl_q(l12);
    tn := tn || text 'C11 wrong number: closed by caller';
    td := td || (r::text || format(' · %s/%s/L%s', q.closed_by, q.closed_reason, q.level));
    tp := tp || (q.closed_by = 'caller' and q.closed_reason = 'wrong_number' and q.level is null
                 and (select call_status from public.calling_leads where id = l12) = 'disconnected');

    -- grace: the promised time passed long ago → back to the pool, top of L1, alert
    update public.calling_queue set callback_at = t0 - make_interval(mins => v_grace + 5) where lead_id = smoke;
    select count(*) into rt from realtime.messages where topic = 'calling_leads';
    r := public.calling__tick();
    q := pg_temp.cnl_q(smoke);
    tn := tn || text 'C12 callback past grace → unassigned, priority L1, note + alert';
    td := td || (r::text || format(' · L%s %s owner=%s', q.level, q.hold, q.owner));
    tp := tp || ((r->>'callbacks_handed_back')::int = 1 and q.level = 1 and q.hold = 'priority' and q.owner is null
                 and q.callback_at is null and q.next_at is null
                 and (select assigned_to from public.calling_leads where id = smoke) is null
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = smoke and e.kind = 'reassign' and e.alert
                             and e.note like 'callback promised by ZZCNL callerA at % IST' and e.after->>'why' = 'grace'));
    select count(*) into n from realtime.messages where topic = 'calling_leads';
    tn := tn || text 'C12 the hand-back sends one broadcast'; td := td || format('%s → %s', rt, n); tp := tp || (n = rt + 1);
    r := pg_temp.cnl_call(adm, pg_temp.cnl_rpc('calling_alerts', '{"limit":5}'));
    tn := tn || text 'C12 admin alerts list it'; td := td || left(r::text, 200);
    tp := tp || ((r->'rows'->0->>'lead_id')::uuid = smoke and r->'rows'->0->>'why' = 'grace');

    r := pg_temp.cnl_next(cB);
    tn := tn || text 'C13 the handed-back lead is the next caller''s first lead';
    td := td || left(r::text, 120);
    tp := tp || ((r->'lead'->>'id')::uuid = smoke and (pg_temp.cnl_q(smoke)).owner = cB
                 and exists (select 1 from jsonb_array_elements(r->'lead'->'notes') x where x->>'note' like 'callback promised by%'));

    -- callback limit: first + 3 reschedules
    for n in 1..4 loop
      r := pg_temp.cnl_dispose(cB, jsonb_build_object('lead_id', smoke, 'outcome', 'callback', 'callback_at', t0 + make_interval(mins => 60 + n)));
    end loop;
    r2 := pg_temp.cnl_dispose(cB, jsonb_build_object('lead_id', smoke, 'outcome', 'callback', 'callback_at', t0 + interval '70 minutes'));
    tn := tn || text 'C14 callback: first + 3 reschedules, the 5th is refused';
    td := td || (r::text || ' / ' || r2::text || ' n=' || (pg_temp.cnl_q(smoke)).callback_count);
    tp := tp || (r->>'ok' = 'true' and r2->>'error' = 'callback_limit' and (pg_temp.cnl_q(smoke)).callback_count = 4);
    r := pg_temp.cnl_dispose(cB, jsonb_build_object('lead_id', smoke, 'outcome', 'connected'));
    q := pg_temp.cnl_q(smoke);
    tn := tn || text 'C14 then back to the normal queue with the same owner';
    td := td || format('L%s owner=%s cb=%s n=%s', q.level, q.owner = cB, q.callback_at, q.callback_count);
    tp := tp || (q.level = 1 and q.owner = cB and q.callback_at is null and q.callback_count = 0 and q.hold is null);

    -- owner inactive: caller C's callback goes back when C loses the caller role
    r := pg_temp.cnl_next(cC);
    tn := tn || text 'C15 caller C gets their own lead'; td := td || left(r::text, 120); tp := tp || ((r->'lead'->>'id')::uuid = l13);
    v_cbt := t0 + interval '90 minutes';
    r := pg_temp.cnl_dispose(cC, jsonb_build_object('lead_id', l13, 'outcome', 'interested', 'callback_at', v_cbt));
    delete from public.user_roles where user_id = cC and role::text = 'caller';
    r := public.calling__tick();
    q := pg_temp.cnl_q(l13);
    tn := tn || text 'C15 owner no longer a caller → handed back, not offered before the promised time';
    td := td || (r::text || format(' · L%s %s next=%s', q.level, q.hold, q.next_at = v_cbt));
    tp := tp || (q.owner is null and q.hold = 'priority' and q.level = 1 and q.next_at = v_cbt
                 and (select interested from public.calling_leads where id = l13) = 'yes'
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = l13 and e.kind = 'reassign' and e.alert
                             and e.after->>'why' = 'owner_inactive'));
    r := pg_temp.cnl_next(cA);
    tn := tn || text 'C16 a pool lead with a future promised time is not offered yet';
    td := td || left(r::text, 120); tp := tp || ((r->'lead'->>'id')::uuid = own2);

    -- a stage change clears retry
    perform public.vsat__move('ZZCNL-A2', 'booked', 'active', 'zz test', 'system', null, null);
    r := public.calling__tick();
    q := pg_temp.cnl_q(stg);
    tn := tn || text 'C17 a stage change clears retry, attempts and the wait';
    td := td || format('%s L%s %s a=%s next=%s', q.stage, q.level, q.hold, q.attempts, q.next_at);
    tp := tp || (q.stage = 'booked' and q.level = 1 and q.hold is null and q.attempts = 0 and q.next_at is null and q.owner = cA);

    -- max attempts → backlog
    update public.calling_settings set max_attempts = 2 where id = 1;
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'not_connected'));
    r2 := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'not_connected'));
    q := pg_temp.cnl_q(own2);
    tn := tn || text 'C18 not connected at max attempts → backlog (L5)';
    td := td || (r2::text || format(' · L%s %s a=%s', q.level, q.hold, q.attempts));
    tp := tp || (q.level = 5 and q.hold = 'backlog' and q.attempts = 2);

    -- fresh_quota: this fetch is a quota turn → L4/L5 before my L1
    update public.calling_queue set next_at = t0 - interval '1 minute' where lead_id = own2;
    select fetches into v_fetch from public.calling_caller_state where user_id = cA;
    update public.calling_settings set fresh_quota = (v_fetch + 1)::int where id = 1;
    r := pg_temp.cnl_next(cA);
    tn := tn || text 'C19 every fresh_quota-th fetch takes L4/L5 first';
    td := td || (v_fetch::text || ' · ' || left(r::text, 120)); tp := tp || ((r->'lead'->>'id')::uuid = own2);
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'connected'));
    r := pg_temp.cnl_next(cA);
    tn := tn || text 'C19 the next fetch is normal again (my L1)'; td := td || left(r::text, 120); tp := tp || ((r->'lead'->>'id')::uuid = stg);

    -- DND: closed, and the job does not reopen it
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', stg, 'outcome', 'dnd'));
    r2 := public.calling__tick();
    q := pg_temp.cnl_q(stg);
    tn := tn || text 'C20 DND: closed by caller, call status blocked, the job keeps it closed';
    td := td || (r::text || format(' · %s/%s/L%s', q.closed_by, q.closed_reason, q.level));
    tp := tp || (q.closed_by = 'caller' and q.closed_reason = 'dnd' and q.level is null
                 and (select call_status from public.calling_leads where id = stg) = 'blocked');

    -- dispose validation (own2 is caller A's, open)
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'maybe'));
    tn := tn || text 'C21 unknown outcome rejected'; td := td || r::text; tp := tp || (r->>'error' = 'invalid_value' and r->>'key' = 'outcome');
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'not_interested'));
    r2 := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'connected', 'reason', 'fees'));
    tn := tn || text 'C21 reason: required for not interested, refused otherwise'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'key' = 'reason' and r2->>'key' = 'reason');
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'callback'));
    r2 := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'wrong_number', 'callback_at', t0 + interval '1 hour'));
    tn := tn || text 'C21 callback time: required for callback, refused for wrong number'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'key' = 'callback_at' and r2->>'key' = 'callback_at');
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'callback', 'callback_at', t0 - interval '1 minute'));
    r2 := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'callback', 'callback_at', pg_temp.cnl_ist(1, '03:00')));
    tn := tn || text 'C21 callback in the past / outside calling hours refused'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'error' = 'callback_past' and r2->>'error' = 'callback_outside_hours');
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'connected', 'note', repeat('x', 1001)));
    r2 := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', 'x', 'outcome', 'connected'));
    tn := tn || text 'C21 note too long / bad lead id refused'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'key' = 'note' and r2->>'key' = 'lead_id');
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', gen_random_uuid(), 'outcome', 'connected'));
    tn := tn || text 'C21 unknown lead → not_found'; td := td || r::text; tp := tp || (r->>'error' = 'not_found');
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'not_interested', 'reason', 'fees'));
    tn := tn || text 'C21 not interested + reason: closed, interested = no';
    td := td || (r::text || ' ' || coalesce((pg_temp.cnl_q(own2)).closed_reason, '∅'));
    tp := tp || ((pg_temp.cnl_q(own2)).closed_reason = 'not_interested:fees'
                 and (select interested from public.calling_leads where id = own2) = 'no');
    r := pg_temp.cnl_dispose(cA, jsonb_build_object('lead_id', own2, 'outcome', 'connected'));
    tn := tn || text 'C21 a closed lead cannot be disposed again'; td := td || r::text; tp := tp || (r->>'error' = 'closed');

    -- outside calling hours
    update public.calling_settings set hours_start = '22:58', hours_end = '23:00' where id = 1;
    r := pg_temp.cnl_next(cB);
    tn := tn || text 'C22 outside calling hours: a reason, not a lead';
    td := td || r::text;
    tp := tp || (r->>'error' = 'outside_hours' and (r->>'opens_at')::timestamptz = pg_temp.cnl_ist(0, '22:58'));
    update public.calling_settings set hours_start = '06:00', hours_end = '23:00' where id = 1;

    -- trash / admin reassign while a lead is held
    r := pg_temp.cnl_next(cB);
    p1 := (r->'lead'->>'id')::uuid;
    update public.calling_leads set is_trashed = true where id = p1;
    q := pg_temp.cnl_q(p1);
    tn := tn || text 'C23 trashing a held lead drops it from the queue at once';
    td := td || format('%s L%s lease=%s', p1, q.level, q.lease_owner); tp := tp || (p1 is not null and q.level is null and q.lease_owner is null);
    r := pg_temp.cnl_next(cB);
    p2 := (r->'lead'->>'id')::uuid;
    r2 := pg_temp.cnl_call(adm, pg_temp.cnl_rpc('calling_assign', jsonb_build_object('ids', jsonb_build_array(p2), 'assignee', cA)));
    q := pg_temp.cnl_q(p2);
    r := pg_temp.cnl_next(cB);
    tn := tn || text 'C24 admin reassigns a held lead: owner moves, the old holder''s lease ends';
    td := td || format('%s → owner A %s lease %s · next %s', p2, q.owner = cA, q.lease_owner, r->'lead'->>'id');
    tp := tp || (p2 is not null and p2 <> p1 and q.owner = cA and q.lease_owner is null
                 and r->>'pending' = 'false' and (r->'lead'->>'id')::uuid is distinct from p2);

    -- the job is idempotent and adds nothing for unchanged test leads
    r := public.calling__tick();
    select count(*) into n from public.calling_lead_events e join public.calling_leads l on l.id = e.lead_id where l.phone10 like '70000123%';
    r2 := public.calling__tick();
    select count(*) into n2 from public.calling_lead_events e join public.calling_leads l on l.id = e.lead_id where l.phone10 like '70000123%';
    tn := tn || text 'C25 a second job run changes nothing for test leads';
    td := td || (r2::text || format(' · events %s → %s', n, n2));
    tp := tp || (n = n2 and (r2->>'leases_expired')::int = 0 and (r2->>'callbacks_handed_back')::int = 0 and r2->'errors' = '[]'::jsonb);

    tn := tn || text 'C26 nothing went to the Elevate outbox';
    select count(*) into n from public.elevate_outbox; td := td || format('%s → %s', ob, n); tp := tp || (n = ob);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(tn, tp, td) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_calling_next_lead_tests();
