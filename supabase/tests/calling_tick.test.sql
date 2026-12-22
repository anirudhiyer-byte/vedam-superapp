-- Calling · Smart Queue background job — tests for migration 0242 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call. The last statement
-- returns one row per test: test | pass | detail. Everything is rolled back at the end (ZDONE), including the
-- calling_autofill flag, which the test turns on only inside its own transaction. elevate_webhook is never touched.
-- Fake data only (ZZCQT names / @example.invalid / 70000119xx phones). Refuses to run unless
-- app_flags.environment = 'staging'.

create or replace function pg_temp.cqt_user(p_tag text, p_role text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid(); e text := 'zzcqt-' || lower(p_tag) || '@example.invalid';
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, e, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, e, 'ZZCQT ' || p_tag) on conflict (id) do nothing;
  if p_role is not null then insert into public.user_roles (user_id, role) values (u, p_role::public.app_role); end if;
  return u;
end $$;

-- a student with a VSAT lead (lead_manager row)
create or replace function pg_temp.cqt_lead(p_tag text, p_mobile text, p_created timestamptz, p_source text default null)
returns uuid language plpgsql as $$
declare u uuid := pg_temp.cqt_user(p_tag);
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, registered_mobile, lead_source, created_at, lead_stage)
    values (u, 'ZZCQT ' || p_tag, 'zzcqt-' || lower(p_tag) || '@example.invalid', p_mobile, p_source, p_created, 'lead');
  return u;
end $$;

-- an application for that student, moved to p_stage / p_status
create or replace function pg_temp.cqt_app(p_id text, p_user uuid, p_date uuid, p_stage text, p_status text default 'active')
returns text language plpgsql as $$
begin
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id,
    class10_year, class10_percentage, class10_maths_percentage, class12_year, class12_percentage, class12_maths_percentage,
    marks_physics_12, marks_chemistry_12, marks_maths_12, exam_percentile, exam_obtained_marks, exam_max_marks, vps_score)
  values (p_id, p_user, p_id, 'ZZCQT ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune', p_date,
    2024, 90, 85, 2026, 80, 70, 70, 70, 70, 80, 40, 50, 8.43);
  update public.application_manager set exam_given = true where application_id = p_id;
  perform public.vsat__move(p_id, p_stage, p_status, 'zz test', 'system', null, null);
  return p_id;
end $$;

create or replace function pg_temp.cqt_call(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated; end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.cqt_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- the live calling lead for a phone, and its queue row
create or replace function pg_temp.cqt_cl(p_p10 text)
returns public.calling_leads language sql as $$ select * from public.calling_leads where phone10 = p_p10 and not is_trashed $$;
create or replace function pg_temp.cqt_q(p_p10 text)
returns public.calling_queue language sql as $$
  select q.* from public.calling_queue q join public.calling_leads l on l.id = q.lead_id where l.phone10 = p_p10 and not l.is_trashed
$$;
create or replace function pg_temp.cqt_qs(p_p10 text)
returns text language sql as $$
  select coalesce(q.stage, '∅') || '/' || coalesce(q.pipeline_status, '∅') || '/L' || coalesce(q.level::text, '∅') || '/' || coalesce(q.closed_reason, '∅')
    from public.calling_queue q join public.calling_leads l on l.id = q.lead_id where l.phone10 = p_p10
   order by l.is_trashed limit 1
$$;

create or replace function pg_temp.run_calling_tick_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; cA uuid; d uuid; r jsonb; r2 jsonb; s text; s2 text; n int; n2 int; ob int; rt int; t0 timestamptz;
  hot1 uuid; hot2 uuid; hot3 uuid; fresh1 uuid; fresh2 uuid; wait1 uuid; hold1 uuid; closed1 uuid; demo1 uuid;
  nophone uuid; badphone uuid; csv1 uuid; dup1 uuid; dup2 uuid; enr1 uuid;
  cl public.calling_leads; q public.calling_queue; q2 public.calling_queue; utm0 jsonb; utm1 jsonb; upd0 text;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    t0 := now();

    adm := pg_temp.cqt_user('admin', 'admin');
    cA  := pg_temp.cqt_user('caller', 'caller');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
      values ('ZZCQT batch', 'zz-cqt', current_date, now(), now() + interval '2 hours') returning id into d;

    hot1    := pg_temp.cqt_lead('hot1',    '+91 70000 11901', t0 - interval '10 days');
    hot2    := pg_temp.cqt_lead('hot2',    '7000011902',      t0 - interval '10 days');
    hot3    := pg_temp.cqt_lead('hot3',    '7000011903',      t0 - interval '10 days');
    fresh1  := pg_temp.cqt_lead('fresh1',  '7000011904',      t0 - interval '1 hour');
    fresh2  := pg_temp.cqt_lead('fresh2',  '7000011905',      t0 - interval '3 days');
    wait1   := pg_temp.cqt_lead('wait1',   '7000011906',      t0 - interval '10 days');
    hold1   := pg_temp.cqt_lead('hold1',   '7000011907',      t0 - interval '10 days');
    closed1 := pg_temp.cqt_lead('closed1', '7000011908',      t0 - interval '10 days');
    demo1   := pg_temp.cqt_lead('demo1',   '7000011909',      t0 - interval '1 hour', 'growth_demo');
    nophone := pg_temp.cqt_lead('nophone', null,              t0 - interval '1 hour');
    badphone:= pg_temp.cqt_lead('badphone','12345',           t0 - interval '1 hour');
    csv1    := pg_temp.cqt_lead('csv1',    '7000011910',      t0 - interval '1 hour');
    dup1    := pg_temp.cqt_lead('dup1',    '7000011911',      t0 - interval '5 days');
    dup2    := pg_temp.cqt_lead('dup2',    '07000011911',     t0 - interval '1 day');
    enr1    := pg_temp.cqt_lead('enr1',    '7000011912',      t0 - interval '10 days');
    perform pg_temp.cqt_app('ZZCQT-A1', hot1, d, 'booked');
    perform pg_temp.cqt_app('ZZCQT-A2', hot2, d, 'counselling_scheduled');
    perform pg_temp.cqt_app('ZZCQT-A3', hot3, d, 'applied');
    perform pg_temp.cqt_app('ZZCQT-A6', wait1, d, 'interviewed');
    perform pg_temp.cqt_app('ZZCQT-A7', hold1, d, 'booked', 'on_hold');
    perform pg_temp.cqt_app('ZZCQT-A8', closed1, d, 'vsat_not_cleared');
    perform pg_temp.cqt_app('ZZCQT-A12', enr1, d, 'counselled');
    update public.vsat_pipeline set stage_changed_at = t0 - interval '3 hours' where application_id = 'ZZCQT-A2';
    update public.vsat_pipeline set stage_changed_at = t0 - interval '50 hours' where application_id = 'ZZCQT-A3';
    -- a CSV lead with csv1's phone, made before the job runs
    r := pg_temp.cqt_call(adm, pg_temp.cqt_rpc('calling_import', jsonb_build_object('source', 'csv',
           'rows', jsonb_build_array(jsonb_build_object('name', 'ZZCQT CSV row', 'phone', '7000011910')))));

    -- ── A. flag off = nothing happens ──
    r := public.calling__tick();
    tn := tn || text 'A flag off: the job returns at once and changes nothing';
    td := td || (r::text || ' / flag ' || coalesce((select value from public.app_flags where key = 'calling_autofill'), '∅'));
    tp := tp || (r->>'skipped' = 'flag_off'
                 and (select count(*) from public.calling_leads where phone10 like '70000119%') = 1
                 and not exists (select 1 from public.calling_queue cq join public.calling_leads l on l.id = cq.lead_id where l.phone10 like '70000119%')
                 and not exists (select 1 from public.calling_sync_seen where lead_id in (hot1, csv1, dup1)));

    -- ── B. first run ──
    update public.app_flags set value = 'on' where key = 'calling_autofill';
    select count(*) into ob from public.elevate_outbox;
    select count(*) into rt from realtime.messages where topic = 'calling_leads';
    utm0 := pg_temp.cqt_call(adm, pg_temp.cqt_rpc('calling_utm_listing', '{}'::jsonb));
    r := public.calling__tick();
    tn := tn || text 'B run 1: ok, no errors';
    td := td || r::text; tp := tp || (r->>'ok' = 'true' and r->'errors' = '[]'::jsonb and (r->>'inserted')::int >= 9 and (r->>'linked')::int >= 1);

    cl := pg_temp.cqt_cl('7000011901');
    tn := tn || text 'B synced lead: name / phone / email / source inbound / linked to the student';
    td := td || format('%s | %s | %s | %s | %s', cl.name, cl.phone, cl.email, cl.source, cl.linked_profile_id = hot1);
    tp := tp || (cl.name = 'ZZCQT hot1' and cl.phone = '+91 70000 11901' and cl.email = 'zzcqt-hot1@example.invalid'
                 and cl.source = 'inbound' and cl.linked_profile_id = hot1);
    tn := tn || text 'B synced lead: no utm, unassigned, not trashed (so no Elevate push, nobody''s queue)';
    td := td || format('utm %s/%s/%s/%s/%s assigned %s trashed %s', cl.utm_source, cl.utm_medium, cl.utm_campaign, cl.utm_content, cl.utm_term, cl.assigned_to, cl.is_trashed);
    tp := tp || (cl.utm_source is null and cl.utm_medium is null and cl.utm_campaign is null and cl.utm_content is null and cl.utm_term is null
                 and cl.assigned_to is null and not cl.is_trashed);
    tn := tn || text 'B synced lead: remembered (seen = inserted) + sync_insert audit';
    td := td || coalesce((select action from public.calling_sync_seen where lead_id = hot1), '∅');
    tp := tp || ((select action from public.calling_sync_seen where lead_id = hot1 and calling_lead_id = cl.id) = 'inserted'
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = cl.id and e.kind = 'sync_insert'
                             and e.actor is null and e.after->>'vsat_lead_id' = hot1::text and e.after->>'stage' = 'booked'));

    tn := tn || text 'B skipped: closed stage, growth_demo, no phone, bad phone (no lead, not remembered)';
    select count(*) into n from public.calling_leads where phone10 in ('7000011908', '7000011909');
    select count(*) into n2 from public.calling_sync_seen where lead_id in (closed1, demo1, nophone, badphone);
    td := td || format('leads %s, seen %s', n, n2); tp := tp || (n = 0 and n2 = 0);

    tn := tn || text 'B same phone as a CSV lead: linked, no second lead, CSV row kept as it was';
    cl := pg_temp.cqt_cl('7000011910');
    select count(*) into n from public.calling_leads where phone10 = '7000011910';
    td := td || format('rows %s, source %s, name %s, linked %s, seen %s', n, cl.source, cl.name, cl.linked_profile_id = csv1,
                       (select action from public.calling_sync_seen where lead_id = csv1));
    tp := tp || (n = 1 and cl.source = 'csv' and cl.name = 'ZZCQT CSV row' and cl.linked_profile_id = csv1
                 and (select action from public.calling_sync_seen where lead_id = csv1 and calling_lead_id = cl.id) = 'linked'
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = cl.id and e.kind = 'sync_link'));

    tn := tn || text 'B two VSAT leads, one phone: one calling lead, linked to the older';
    cl := pg_temp.cqt_cl('7000011911');
    select count(*) into n from public.calling_leads where phone10 = '7000011911';
    td := td || format('rows %s, linked to dup1 %s, dup1 seen %s, dup2 seen %s', n, cl.linked_profile_id = dup1,
                       (select action from public.calling_sync_seen where lead_id = dup1), (select action from public.calling_sync_seen where lead_id = dup2));
    tp := tp || (n = 1 and cl.linked_profile_id = dup1 and cl.name = 'ZZCQT dup1'
                 and (select action from public.calling_sync_seen where lead_id = dup1) = 'inserted'
                 and not exists (select 1 from public.calling_sync_seen where lead_id = dup2));

    tn := tn || text 'B Elevate outbox unchanged (elevate_webhook flag not touched)';
    select count(*) into n from public.elevate_outbox;
    td := td || format('%s → %s, elevate_webhook = %s', ob, n, (select value from public.app_flags where key = 'elevate_webhook'));
    tp := tp || (n = ob);
    tn := tn || text 'B one realtime broadcast for the whole run (not one per lead)';
    select count(*) into n from realtime.messages where topic = 'calling_leads';
    td := td || format('%s → %s (inserted %s)', rt, n, r->>'inserted'); tp := tp || (n = rt + 1);
    utm1 := pg_temp.cqt_call(adm, pg_temp.cqt_rpc('calling_utm_listing', '{}'::jsonb));
    tn := tn || text 'B UTM listing output unchanged';
    td := td || left(utm1::text, 200); tp := tp || (utm1 = utm0 and not (utm1 ? 'sqlstate'));

    -- ── C. levels ──
    q := pg_temp.cqt_q('7000011901');
    tn := tn || text 'C hot, stage entered now → L1, rank = entered time, entered = pipeline stage_changed_at';
    td := td || pg_temp.cqt_qs('7000011901');
    tp := tp || (q.level = 1 and q.stage = 'booked' and q.pipeline_status = 'active'
                 and q.stage_entered_at = (select stage_changed_at from public.vsat_pipeline where application_id = 'ZZCQT-A1')
                 and q.rank = extract(epoch from q.stage_entered_at));
    q := pg_temp.cqt_q('7000011902'); q2 := pg_temp.cqt_q('7000011903');
    tn := tn || text 'C hot, entered 3 h / 50 h ago → both L2; weight 40 + 50 h ranks above weight 80 + 3 h';
    td := td || format('%s %s | %s %s', pg_temp.cqt_qs('7000011902'), q.rank, pg_temp.cqt_qs('7000011903'), q2.rank);
    tp := tp || (q.level = 2 and q2.level = 2 and q2.rank > q.rank
                 and q.stage_entered_at = (select stage_changed_at from public.vsat_pipeline where application_id = 'ZZCQT-A2'));
    tn := tn || text 'C fresh (no application) arrived 1 h ago → L3';
    s := pg_temp.cqt_qs('7000011904'); td := td || s; tp := tp || (s = 'no_application/∅/L3/∅');
    tn := tn || text 'C fresh arrived 3 days ago → L5, arrived = VSAT lead created time';
    q := pg_temp.cqt_q('7000011905');
    td := td || (pg_temp.cqt_qs('7000011905') || ' ' || q.arrived_at::text);
    tp := tp || (pg_temp.cqt_qs('7000011905') = 'no_application/∅/L5/∅' and q.arrived_at = t0 - interval '3 days');
    tn := tn || text 'C waiting stage (interviewed / counselled) → L5';
    s := pg_temp.cqt_qs('7000011906') || ' ' || pg_temp.cqt_qs('7000011912');
    td := td || s; tp := tp || (s = 'interviewed/active/L5/∅ counselled/active/L5/∅');
    tn := tn || text 'C hot stage on hold → L5';
    s := pg_temp.cqt_qs('7000011907'); td := td || s; tp := tp || (s = 'booked/on_hold/L5/∅');
    tn := tn || text 'C CSV lead now linked → its student''s stage (no_application, arrived = CSV row time)';
    q := pg_temp.cqt_q('7000011910');
    td := td || pg_temp.cqt_qs('7000011910');
    tp := tp || (q.stage = 'no_application' and q.arrived_at = (pg_temp.cqt_cl('7000011910')).created_at);

    tn := tn || text 'C whole pool: every live lead has a queue row, stage = calling__vsat_stage for each';
    select count(*) into n from public.calling_leads l where not l.is_trashed and not exists (select 1 from public.calling_queue cq where cq.lead_id = l.id);
    select count(*) into n2 from public.calling_leads l join public.calling_queue cq on cq.lead_id = l.id
     where not l.is_trashed and cq.stage is distinct from public.calling__vsat_stage(l.linked_profile_id);
    td := td || format('missing %s, mismatched %s, live %s', n, n2, (select count(*) from public.calling_leads where not is_trashed));
    tp := tp || (n = 0 and n2 = 0);

    -- ── D. run again: nothing changes ──
    select md5(string_agg(id::text || updated_at::text, ',' order by id)) into upd0 from public.calling_leads;
    r := public.calling__tick();
    tn := tn || text 'D run 2: no new leads, no queue changes; only the waiting duplicate is linked';
    td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and (r->>'inserted')::int = 0 and (r->>'queue_new')::int = 0 and (r->>'queue_changed')::int = 0
                 and (select action from public.calling_sync_seen where lead_id = dup2) = 'linked'
                 and (select count(*) from public.calling_leads where phone10 = '7000011911') = 1
                 and (pg_temp.cqt_cl('7000011911')).linked_profile_id = dup1);
    r := public.calling__tick();
    tn := tn || text 'D run 3: everything zero';
    td := td || r::text;
    tp := tp || ((r->>'inserted')::int = 0 and (r->>'linked')::int = 0 and (r->>'queue_new')::int = 0
                 and (r->>'queue_changed')::int = 0 and (r->>'events')::int = 0);
    tn := tn || text 'D calling_leads rows untouched by runs 2 + 3 (updated_at same, caller sort order safe)';
    select md5(string_agg(id::text || updated_at::text, ',' order by id)) into s from public.calling_leads;
    td := td || (upd0 || ' = ' || s); tp := tp || (s = upd0);

    -- ── E. the student moves on ──
    perform public.vsat__move('ZZCQT-A6', 'pi_cleared', 'active', 'zz test', 'system', null, null);
    r := public.calling__tick();
    cl := pg_temp.cqt_cl('7000011906');
    tn := tn || text 'E interviewed → pi_cleared: L1 + stage_change audit (before / after)';
    td := td || (pg_temp.cqt_qs('7000011906') || ' ' || r::text);
    tp := tp || (pg_temp.cqt_qs('7000011906') = 'pi_cleared/active/L1/∅' and (r->>'queue_changed')::int >= 1
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = cl.id and e.kind = 'stage_change'
                             and e.before->>'stage' = 'interviewed' and e.after->>'stage' = 'pi_cleared'));

    perform public.vsat__move('ZZCQT-A1', 'vsat_not_cleared', 'active', 'zz test', 'system', null, null);
    r := public.calling__tick();
    q := pg_temp.cqt_q('7000011901'); cl := pg_temp.cqt_cl('7000011901');
    tn := tn || text 'E closed stage: no level, reason = stage, closed_by stage + closed audit';
    td := td || pg_temp.cqt_qs('7000011901');
    tp := tp || (q.level is null and q.rank is null and q.closed_reason = 'vsat_not_cleared' and q.closed_by = 'stage' and q.closed_at is not null
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = cl.id and e.kind = 'closed' and e.after->>'closed_reason' = 'vsat_not_cleared'));
    perform public.vsat__move('ZZCQT-A1', 'booked', 'active', 'zz test', 'system', null, null);
    r := public.calling__tick();
    q := pg_temp.cqt_q('7000011901');
    tn := tn || text 'E stage opens again: reopened audit, back in the queue (L1), close fields cleared';
    td := td || pg_temp.cqt_qs('7000011901');
    tp := tp || (q.level = 1 and q.closed_reason is null and q.closed_by is null and q.closed_at is null
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = cl.id and e.kind = 'reopened'));

    perform public.vsat__move('ZZCQT-A12', 'enrolled', 'active', 'zz test', 'system', null, null);
    r := public.calling__tick();
    tn := tn || text 'E enrolled → closed as self_converted';
    s := pg_temp.cqt_qs('7000011912'); td := td || (s || ' ' || r::text); tp := tp || (s = 'enrolled/active/L∅/self_converted');

    perform public.vsat__move('ZZCQT-A8', 'vsat_not_appeared', 'active', 'zz test', 'system', null, null);
    r := public.calling__tick();
    tn := tn || text 'E a skipped closed lead whose stage opens again is brought in on the next run';
    s := pg_temp.cqt_qs('7000011908'); td := td || (coalesce(s, '∅') || ' ' || r::text);
    tp := tp || (s = 'vsat_not_appeared/active/L1/∅' and (select action from public.calling_sync_seen where lead_id = closed1) = 'inserted');

    -- ── F. trash ──
    cl := pg_temp.cqt_cl('7000011904');
    r := pg_temp.cqt_call(adm, pg_temp.cqt_rpc('calling_bulk_update', jsonb_build_object('ids', jsonb_build_array(cl.id), 'patch', jsonb_build_object('is_trashed', true))));
    r := public.calling__tick();
    r2 := public.calling__tick();
    tn := tn || text 'F admin trashes a synced lead: leaves the queue (no level) and is never re-added';
    select count(*) into n from public.calling_leads where phone10 = '7000011904';
    td := td || format('%s | rows %s | run %s', pg_temp.cqt_qs('7000011904'), n, r2::text);
    tp := tp || (pg_temp.cqt_qs('7000011904') = 'no_application/∅/L∅/∅' and n = 1
                 and (select is_trashed from public.calling_leads where id = cl.id) and (r2->>'inserted')::int = 0);

    -- ── G. flag off again ──
    update public.app_flags set value = 'off' where key = 'calling_autofill';
    perform public.vsat__move('ZZCQT-A3', 'booked', 'active', 'zz test', 'system', null, null);
    r := public.calling__tick();
    tn := tn || text 'G flag off again: the job stops (stage change not picked up)';
    td := td || (r::text || ' ' || pg_temp.cqt_qs('7000011903'));
    tp := tp || (r->>'skipped' = 'flag_off' and pg_temp.cqt_qs('7000011903') = 'applied/active/L2/∅');

    -- ── H. security + schedule ──
    r := pg_temp.cqt_call(adm, 'select public.calling__tick()');
    tn := tn || text 'H an admin browser cannot run the job'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.cqt_call(null, 'select public.calling__tick()', true);
    tn := tn || text 'H anon cannot run the job'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.cqt_call(cA, 'select to_jsonb(count(*)) from public.calling__sync_candidates()');
    tn := tn || text 'H a caller cannot read the sync candidates'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    tn := tn || text 'H job functions: server only, definer, empty search_path';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('calling__tick', 'calling__sync_candidates')
       and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute')
            or not p.prosecdef or p.proconfig is distinct from array['search_path=""']);
    td := td || coalesce(s, 'ok'); tp := tp || (s is null and (select count(*) from pg_proc where proname in ('calling__tick', 'calling__sync_candidates')) = 2);
    tn := tn || text 'H pg_cron job calling-tick every 2 minutes';
    select schedule || ' | ' || command into s from cron.job where jobname = 'calling-tick';
    td := td || coalesce(s, '∅'); tp := tp || (s = '*/2 * * * * | select public.calling__tick()');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(tn, tp, td) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_calling_tick_tests();
