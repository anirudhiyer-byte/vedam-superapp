-- Calling · Smart Queue part 3 (shifts, distribution, SLA reroute, admin reassign, CSV report, live board) — tests for
-- migration 0245 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call. The last statement returns one row per
-- test: test | pass | detail. Everything is rolled back at the end (ZDONE), including the two calling flags and the
-- settings, which the test changes only inside its own transaction. elevate_webhook is never touched.
-- Fake data only (ZZCD names / @example.invalid / 70000144xx phones). Inside the transaction every other calling lead is
-- trashed so the queue holds only test leads (rolled back too). Refuses to run unless app_flags.environment = 'staging'.
-- Run it between 06:15 and 21:50 IST (the test opens calling hours 06:00–23:00 inside its transaction).

create or replace function pg_temp.cd_user(p_tag text, p_role text default null, p_phone text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid(); e text := 'zzcd-' || lower(p_tag) || '@example.invalid';
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, e, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name, phone) values (u, e, 'ZZCD ' || p_tag, p_phone)
    on conflict (id) do update set full_name = excluded.full_name, phone = excluded.phone;
  if p_role is not null then insert into public.user_roles (user_id, role) values (u, p_role::public.app_role); end if;
  return u;
end $$;

create or replace function pg_temp.cd_call(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated; end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.cd_rpc(p_uid uuid, p_fn text, p jsonb, p_anon boolean default false)
returns jsonb language sql as $$ select pg_temp.cd_call(p_uid, format('select public.%I(%L::jsonb)', p_fn, p::text), p_anon) $$;

create or replace function pg_temp.cd_id(p_p10 text)
returns uuid language sql as $$ select id from public.calling_leads where phone10 = p_p10 and not is_trashed $$;

create or replace function pg_temp.cd_q(p_id uuid)
returns public.calling_queue language sql as $$ select * from public.calling_queue where lead_id = p_id $$;

create or replace function pg_temp.cd_load(p_uid uuid)
returns int language sql as $$ select count(*)::int from public.calling_queue where owner = p_uid and level is not null $$;

create or replace function pg_temp.cd_ist(p_day int, p_time time)
returns timestamptz language sql as $$
  select (((now() at time zone 'Asia/Kolkata')::date + p_day) + p_time) at time zone 'Asia/Kolkata'
$$;

-- caller row from the live board
create or replace function pg_temp.cd_board_row(p_board jsonb, p_uid uuid)
returns jsonb language sql as $$
  select x from jsonb_array_elements(p_board->'callers') x where x->>'user_id' = p_uid::text
$$;

create or replace function pg_temp.run_calling_distribution_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; cA uuid; cB uuid; cC uuid; u0 uuid; uL uuid;
  r jsonb; r2 jsonb; r3 jsonb; s text; n int; n2 int; ob int; rt int; t0 timestamptz;
  top3 uuid[]; got uuid[]; one uuid; x uuid; y uuid; z uuid; w uuid; u uuid; t uuid; cbl uuid; dnl uuid; pl uuid; mv uuid;
  q public.calling_queue; cl public.calling_leads; v_cb timestamptz; n_open int;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    if (now() at time zone 'Asia/Kolkata')::time not between '06:15' and '21:50' then
      raise exception 'run between 06:15 and 21:50 IST';
    end if;
    t0 := now();
    update public.calling_settings set hours_start = '06:00', hours_end = '23:00', lease_min = 20, sla_min = 10,
                                      callback_grace_min = 120, max_attempts = 6, retry_gap_min = 120, fresh_quota = 5,
                                      caller_capacity = 5 where id = 1;
    update public.app_flags set value = 'off' where key in ('calling_autofill', 'calling_next_lead');

    adm := pg_temp.cd_user('admin', 'admin');
    cA  := pg_temp.cd_user('callerA', 'caller');
    cB  := pg_temp.cd_user('callerB', 'caller');
    cC  := pg_temp.cd_user('callerC', 'caller');
    u0  := pg_temp.cd_user('student');
    uL  := pg_temp.cd_user('linked', null, '7000014499');
    insert into public.lead_manager (lead_id, registered_name, registered_email, registered_mobile, lead_source, created_at, lead_stage,
                                     primary_utm_source, primary_utm_medium, primary_utm_campaign)
      values (uL, 'ZZCD linked', 'zzcd-linked@example.invalid', '7000014499', 'Website', t0 - interval '2 days', 'lead',
              'GOOGLE', 'cpc', 'ZZ Campaign');

    -- ── H0. flags off ──
    r := pg_temp.cd_rpc(cA, 'calling_shift', '{"on":true}');
    tn := tn || text 'H0 start shift with the flags off → off'; td := td || r::text; tp := tp || (r->>'error' = 'off');
    r := pg_temp.cd_rpc(cA, 'calling_shift', '{}');
    tn := tn || text 'H0 shift read with no state: off shift, nothing written'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and r->>'on_shift' = 'false' and r->>'active' = 'true'
                 and not exists (select 1 from public.calling_caller_state where user_id = cA));

    -- ── E. CSV import ──
    r := pg_temp.cd_rpc(adm, 'calling_import', jsonb_build_object('source', 'csv', 'rows',
           (select jsonb_agg(jsonb_build_object('name', 'ZZCD csv ' || i, 'phone', '70000144' || i)) from generate_series(10, 39) i)));
    tn := tn || text 'E1 import 30 new rows: inserted 30, linked 0, skipped 0'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and (r->>'inserted')::int = 30 and (r->>'linked')::int = 0 and (r->>'skipped')::int = 0
                 and (r->>'assigned')::int = 0);
    r := pg_temp.cd_rpc(adm, 'calling_import', jsonb_build_object('source', 'csv', 'assignee', cC, 'rows', jsonb_build_array(
           jsonb_build_object('name', 'ZZCD linked', 'phone', '+91 70000 14499'),
           jsonb_build_object('name', 'ZZCD dup', 'phone', '7000014410'),
           jsonb_build_object('name', 'ZZCD bad', 'phone', '12'),
           jsonb_build_object('name', 'ZZCD csv 40', 'phone', '7000014440'),
           jsonb_build_object('name', 'ZZCD csv 41', 'phone', '7000014441'))));
    tn := tn || text 'E2 import with assignee: inserted 3, linked 1 (profile phone), skipped 2 (duplicate, bad phone), assigned 3';
    td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and (r->>'inserted')::int = 3 and (r->>'linked')::int = 1 and (r->>'skipped')::int = 2
                 and (r->>'assigned')::int = 3);
    cl := (select l from public.calling_leads l where l.id = pg_temp.cd_id('7000014499'));
    tn := tn || text 'E2 the linked lead: profile set, owner C, assigned by the admin, one assign event (by import)';
    td := td || format('linked %s owner %s by %s events %s', cl.linked_profile_id = uL, cl.assigned_to = cC, cl.assigned_by = adm,
                       (select count(*) from public.calling_lead_events e where e.lead_id = cl.id and e.kind = 'assign' and e.after->>'by' = 'import'));
    tp := tp || (cl.linked_profile_id = uL and cl.assigned_to = cC and cl.assigned_by = adm and cl.assigned_at = t0
                 and (select count(*) from public.calling_lead_events e where e.lead_id = cl.id and e.kind = 'assign'
                      and e.after->>'by' = 'import' and e.actor = adm) = 1);
    r := pg_temp.cd_rpc(adm, 'calling_import', '{"rows":[],"x":1}');
    r2 := pg_temp.cd_rpc(adm, 'calling_import', '{"rows":"a"}');
    r3 := pg_temp.cd_rpc(adm, 'calling_import', jsonb_build_object('rows', '[]'::jsonb, 'assignee', u0));
    tn := tn || text 'E3 import: unknown key / rows not a list / assignee not a caller refused';
    td := td || (r::text || ' / ' || r2::text || ' / ' || r3::text);
    tp := tp || (r->>'error' = 'unknown_key' and r2->>'error' = 'invalid_value' and r2->>'key' = 'rows' and r3->>'error' = 'not_a_caller');
    r := pg_temp.cd_rpc(cA, 'calling_import', '{"rows":[]}');
    tn := tn || text 'E3 a caller cannot import'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');

    -- ── L. admin list: live source ──
    r := pg_temp.cd_rpc(adm, 'calling_admin_list', '{"search":"7000014499"}');
    r2 := pg_temp.cd_rpc(adm, 'calling_admin_list', '{"search":"7000014410"}');
    tn := tn || text 'L1 admin list: live source read from lead_manager for a linked lead, none for an unlinked one';
    td := td || (coalesce(r->'rows'->0->>'live_source', '∅') || ' / ' || coalesce(r2->'rows'->0->>'live_source', '∅'));
    tp := tp || ((r->>'total')::int = 1 and r->'rows'->0->'live_source'->>'lead_source' = 'Website'
                 and r->'rows'->0->'live_source'->>'utm_source' = 'GOOGLE' and r->'rows'->0->>'source' = 'csv'
                 and (r2->>'total')::int = 1 and r2->'rows'->0->'live_source' = 'null'::jsonb);
    r := pg_temp.cd_rpc(adm, 'calling_admin_list', '{"limit":10,"offset":0,"trashed":false,"status":"","search":"zz","foo":1}');
    tn := tn || text 'L2 admin list: unknown key refused'; td := td || r::text; tp := tp || (r->>'error' = 'unknown_key' and r->>'key' = 'foo');

    select count(*) into ob from public.elevate_outbox;

    -- flags on, fill the queue, keep only test leads live (inside this transaction)
    update public.app_flags set value = 'on' where key in ('calling_autofill', 'calling_next_lead');
    r := public.calling__tick();
    update public.calling_leads set is_trashed = true where not is_trashed and phone10 not like '70000144%';
    r := public.calling__tick();
    tn := tn || text 'D0 nobody on shift: the job distributes nothing, 30 leads wait in the pool';
    select count(*) into n from public.calling_queue q2 join public.calling_leads l on l.id = q2.lead_id
     where l.phone10 like '70000144%' and q2.owner is null and q2.level is not null;
    td := td || (r::text || format(' · pool %s', n));
    tp := tp || (r->>'ok' = 'true' and (r->>'distributed')::int = 0 and n = 30 and r ? 'sla_rerouted' and r ? 'shifts_ended');

    -- ── S. security ──
    r := pg_temp.cd_rpc(null, 'calling_shift', '{}', true);
    r2 := pg_temp.cd_rpc(u0, 'calling_shift', '{}');
    r3 := pg_temp.cd_rpc(adm, 'calling_shift', '{}');
    tn := tn || text 'S anon / non-caller / admin (not a caller) cannot use shifts';
    td := td || (r::text || ' / ' || r2::text || ' / ' || r3::text);
    tp := tp || (r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501' and r3->>'sqlstate' = '42501');
    r := pg_temp.cd_rpc(null, 'calling_live_board', '{}', true);
    r2 := pg_temp.cd_rpc(cA, 'calling_live_board', '{}');
    tn := tn || text 'S anon / caller cannot read the live board'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501');
    r := pg_temp.cd_rpc(cA, 'calling_reassign', jsonb_build_object('from', cB, 'to', cA));
    r2 := pg_temp.cd_rpc(null, 'calling_reassign', jsonb_build_object('from', cB, 'to', cA), true);
    tn := tn || text 'S caller / anon cannot reassign'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501');
    r := pg_temp.cd_rpc(cA, 'calling_caller_set', jsonb_build_object('user_id', cA, 'capacity', 2000));
    r2 := pg_temp.cd_rpc(null, 'calling_caller_set', jsonb_build_object('user_id', cA, 'active', true), true);
    tn := tn || text 'S caller / anon cannot change caller settings'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501');
    r := pg_temp.cd_call(cA, 'select public.calling__distribute(now())');
    r2 := pg_temp.cd_call(cA, format('select to_jsonb(public.calling__release_lease(%L::uuid, %L, false))', cB, 'x'));
    r3 := pg_temp.cd_call(cA, 'select public.calling__live_source(gen_random_uuid())');
    tn := tn || text 'S distribution / lease release / live source helpers are server only';
    td := td || (r::text || ' / ' || r2::text || ' / ' || r3::text);
    tp := tp || (r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501' and r3->>'sqlstate' = '42501');
    r := pg_temp.cd_call(cA, 'select to_jsonb(count(*)) from public.calling_caller_state');
    tn := tn || text 'S callers cannot read calling_caller_state (RLS on, no grant)'; td := td || r::text;
    tp := tp || (r->>'sqlstate' = '42501' and (select relrowsecurity from pg_class where oid = 'public.calling_caller_state'::regclass));
    r := pg_temp.cd_rpc(cA, 'calling_shift', '{"x":1}');
    r2 := pg_temp.cd_rpc(adm, 'calling_live_board', '{"x":1}');
    r3 := pg_temp.cd_rpc(adm, 'calling_reassign', jsonb_build_object('from', cB, 'to', cA, 'x', 1));
    tn := tn || text 'S unknown keys refused: shift / live board / reassign';
    td := td || (r::text || ' / ' || r2::text || ' / ' || r3::text);
    tp := tp || (r->>'error' = 'unknown_key' and r2->>'error' = 'unknown_key' and r3->>'error' = 'unknown_key');
    tn := tn || text 'S new / changed functions: definer + empty search_path; helpers not callable by clients; RPCs not by anon';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public'
       and p.proname in ('calling__release_lease', 'calling__live_source', 'calling__distribute', 'calling__tick',
                         'calling_shift', 'calling_caller_set', 'calling_reassign', 'calling_live_board',
                         'calling_import', 'calling_admin_list')
       and (not p.prosecdef
            or p.proconfig is distinct from array['search_path=""']
            or has_function_privilege('anon', p.oid, 'execute')
            or (p.proname like 'calling\_\_%' and has_function_privilege('authenticated', p.oid, 'execute'))
            or (p.proname not like 'calling\_\_%' and not has_function_privilege('authenticated', p.oid, 'execute')));
    td := td || coalesce(s, 'ok'); tp := tp || (s is null);

    -- ── H. shifts + caller settings ──
    r := pg_temp.cd_rpc(cA, 'calling_shift', '{"on":true}');
    tn := tn || text 'H1 start shift: on shift from now'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and r->>'on_shift' = 'true' and (r->>'shift_started_at')::timestamptz = t0);
    r := pg_temp.cd_rpc(cA, 'calling_shift', '{"on":"yes"}');
    tn := tn || text 'H1 bad value refused'; td := td || r::text; tp := tp || (r->>'error' = 'invalid_value' and r->>'key' = 'on');
    r := pg_temp.cd_rpc(adm, 'calling_caller_set', jsonb_build_object('user_id', cB, 'active', false));
    r2 := pg_temp.cd_rpc(cB, 'calling_shift', '{"on":true}');
    tn := tn || text 'H2 a paused caller cannot start a shift'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'ok' = 'true' and r->>'active' = 'false' and r2->>'error' = 'inactive'
                 and not (select on_shift from public.calling_caller_state where user_id = cB));
    r := pg_temp.cd_rpc(adm, 'calling_caller_set', jsonb_build_object('user_id', cA, 'capacity', 3));
    tn := tn || text 'H3 admin sets a capacity'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and (r->>'capacity')::int = 3 and r->>'on_shift' = 'true');
    r := pg_temp.cd_rpc(adm, 'calling_caller_set', jsonb_build_object('user_id', u0, 'active', true));
    r2 := pg_temp.cd_rpc(adm, 'calling_caller_set', jsonb_build_object('user_id', cA, 'capacity', 0));
    r3 := pg_temp.cd_rpc(adm, 'calling_caller_set', jsonb_build_object('user_id', cA, 'capacity', '5'));
    tn := tn || text 'H3 caller settings: not a caller / capacity 0 / capacity as text refused';
    td := td || (r::text || ' / ' || r2::text || ' / ' || r3::text);
    tp := tp || (r->>'error' = 'not_a_caller' and r2->>'error' = 'invalid_value' and r3->>'error' = 'invalid_value');
    r := pg_temp.cd_rpc(adm, 'calling_caller_set', jsonb_build_object('user_id', cA));
    r2 := pg_temp.cd_rpc(adm, 'calling_caller_set', jsonb_build_object('user_id', cA, 'on_shift', true));
    tn := tn || text 'H3 caller settings: nothing to do / unknown key refused'; td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'error' = 'nothing_to_do' and r2->>'error' = 'unknown_key');
    update public.calling_settings set hours_start = '06:00', hours_end = '06:10' where id = 1;   -- closed now (run after 06:15)
    r := pg_temp.cd_rpc(cC, 'calling_shift', '{"on":true}');
    tn := tn || text 'H4 outside calling hours a shift cannot start'; td := td || r::text;
    tp := tp || (r->>'error' = 'outside_hours' and (r->>'opens_at')::timestamptz = pg_temp.cd_ist(1, '06:00'));
    update public.calling_settings set hours_start = '06:00', hours_end = '23:00' where id = 1;

    -- ── D. distribution ──
    select array_agg(zz.lead_id order by zz.lead_id) into top3
      from (select q2.lead_id from public.calling_queue q2
             where q2.owner is null and q2.lease_owner is null and q2.level is not null and q2.callback_at is null
               and q2.closed_by is null and (q2.next_at is null or q2.next_at <= t0)
             order by q2.level, q2.rank desc limit 3) zz;
    r := public.calling__tick();
    select array_agg(e.lead_id order by e.lead_id) into got from public.calling_lead_events e
     where e.kind = 'assign' and e.after->>'by' = 'distribution';
    tn := tn || text 'D1 only the on-shift caller gets leads, up to capacity (3), best pool leads first';
    td := td || (r::text || format(' · A %s B %s C %s', pg_temp.cd_load(cA), pg_temp.cd_load(cB), pg_temp.cd_load(cC)));
    tp := tp || (r->>'ok' = 'true' and (r->>'distributed')::int = 3 and pg_temp.cd_load(cA) = 3 and pg_temp.cd_load(cB) = 0
                 and pg_temp.cd_load(cC) = 3 and got = top3);
    tn := tn || text 'D1 distributed leads: owner A, assigned now by the system, event per lead, last_assigned_at set';
    td := td || format('%s', (select count(*) from public.calling_leads l where l.id = any (got) and l.assigned_to = cA
                                and l.assigned_by is null and l.assigned_at = t0));
    tp := tp || ((select count(*) from public.calling_leads l where l.id = any (got) and l.assigned_to = cA
                    and l.assigned_by is null and l.assigned_at = t0) = 3
                 and (select count(*) from public.calling_queue q2 where q2.lead_id = any (got) and q2.owner = cA and q2.sla_at is null) = 3
                 and (select last_assigned_at from public.calling_caller_state where user_id = cA) is not null);
    r := public.calling__tick();
    tn := tn || text 'D2 capacity reached: the next run gives nothing more'; td := td || r::text;
    tp := tp || ((r->>'distributed')::int = 0 and pg_temp.cd_load(cA) = 3);

    r := pg_temp.cd_rpc(cC, 'calling_shift', '{"on":true}');
    r2 := pg_temp.cd_rpc(adm, 'calling_caller_set', jsonb_build_object('user_id', cA, 'capacity', 5));
    r3 := public.calling__tick();
    tn := tn || text 'D3 two callers (default capacity 5): filled to capacity, never over; paused B gets nothing';
    td := td || (r3::text || format(' · A %s B %s C %s', pg_temp.cd_load(cA), pg_temp.cd_load(cB), pg_temp.cd_load(cC)));
    tp := tp || (r->>'ok' = 'true' and r2->>'ok' = 'true' and (r3->>'distributed')::int = 4
                 and pg_temp.cd_load(cA) = 5 and pg_temp.cd_load(cC) = 5 and pg_temp.cd_load(cB) = 0);

    -- tie-break: equal load, one free lead → the caller who got a lead longest ago
    update public.calling_caller_state set last_assigned_at = t0 - interval '1 hour' where user_id = cA;
    update public.calling_caller_state set last_assigned_at = t0 - interval '2 hours' where user_id = cC;
    update public.calling_caller_state set capacity = 6 where user_id in (cA, cC);
    select q2.lead_id into one from public.calling_queue q2
     where q2.owner is null and q2.level is not null order by q2.level, q2.rank desc limit 1;
    update public.calling_queue set next_at = t0 + interval '1 day'
     where owner is null and level is not null and lead_id <> one;
    r := public.calling__tick();
    tn := tn || text 'D4 equal load: the lead goes to the caller who got one longest ago';
    td := td || (r::text || format(' · owner C %s', (pg_temp.cd_q(one)).owner = cC));
    tp := tp || ((r->>'distributed')::int = 1 and (pg_temp.cd_q(one)).owner = cC and pg_temp.cd_load(cA) = 5);
    update public.calling_queue set next_at = null where owner is null and level is not null and next_at = t0 + interval '1 day';

    update public.app_flags set value = 'off' where key = 'calling_next_lead';
    r := public.calling__tick();
    tn := tn || text 'D5 Next Lead flag off: no distribution even with free capacity'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and (r->>'distributed')::int = 0 and pg_temp.cd_load(cA) = 5);
    update public.app_flags set value = 'on' where key = 'calling_next_lead';
    update public.app_flags set value = 'off' where key = 'calling_autofill';
    r := public.calling__tick();
    tn := tn || text 'D5 queue flag off: the job does nothing'; td := td || r::text;
    tp := tp || (r->>'skipped' = 'flag_off' and pg_temp.cd_load(cA) = 5);
    update public.app_flags set value = 'on' where key = 'calling_autofill';
    update public.calling_caller_state set capacity = 5 where user_id = cA;

    -- ── T. SLA ── (A: 5/5 full, C: 6/6 full, B paused)
    select array_agg(l.id order by l.id) into got from public.calling_leads l join public.calling_queue q2 on q2.lead_id = l.id
     where l.assigned_to = cC and q2.level = 3 and l.phone10 between '7000014410' and '7000014441';
    x := got[1]; y := got[2]; z := got[3]; w := got[4];
    update public.calling_caller_state set capacity = 6 where user_id = cA;        -- A has one free place
    update public.calling_leads set assigned_at = t0 - interval '30 minutes' where id in (x, y, z, w);
    update public.calling_leads set last_called_at = t0 - interval '5 minutes' where id = y;
    insert into public.calling_lead_events (lead_id, actor, kind, after) values (z, null, 'disposition', '{"outcome":"connected"}');
    update public.calling_queue set lease_owner = cC, lease_until = t0 + interval '10 minutes' where lead_id = w;
    r := public.calling__distribute(t0);
    q := pg_temp.cd_q(x);
    tn := tn || text 'T1 L3 lead not called within 10 min → rerouted to the free caller, admin alert, once only marker';
    td := td || (r::text || format(' · x owner A %s sla_at %s', q.owner = cA, q.sla_at = t0));
    tp := tp || ((r->>'sla_rerouted')::int = 1 and (r->>'sla_alerts')::int = 0 and q.owner = cA and q.sla_at = t0
                 and (select assigned_to from public.calling_leads where id = x) = cA
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = x and e.kind = 'sla_reroute' and e.alert
                             and e.after->>'why' = 'sla' and (e.after->>'owner')::uuid = cA and (e.before->>'owner')::uuid = cC
                             and e.note like 'not called within 10 min by ZZCD callerC; moved to ZZCD callerA'));
    tn := tn || text 'T2 not rerouted: a lead already called, one with an outcome saved, one held right now';
    td := td || format('y %s z %s w %s', (pg_temp.cd_q(y)).owner = cC, (pg_temp.cd_q(z)).owner = cC, (pg_temp.cd_q(w)).owner = cC);
    tp := tp || ((pg_temp.cd_q(y)).owner = cC and (pg_temp.cd_q(z)).owner = cC and (pg_temp.cd_q(w)).owner = cC
                 and (pg_temp.cd_q(y)).sla_at is null and (pg_temp.cd_q(z)).sla_at is null and (pg_temp.cd_q(w)).sla_at is null);
    tn := tn || text 'T3 the reroute respects capacity (A now 6 of 6)'; td := td || format('A %s', pg_temp.cd_load(cA));
    tp := tp || (pg_temp.cd_load(cA) = 6);
    update public.calling_leads set assigned_at = t0 - interval '30 minutes' where id = x;
    r := public.calling__distribute(t0);
    tn := tn || text 'T4 a lead is rerouted only once'; td := td || r::text;
    tp := tp || ((r->>'sla_rerouted')::int = 0 and (r->>'sla_alerts')::int = 0 and (pg_temp.cd_q(x)).owner = cA);
    -- no free caller: one alert, the lead stays
    select l.id into u from public.calling_leads l join public.calling_queue q2 on q2.lead_id = l.id
     where l.assigned_to = cC and q2.level = 3 and l.id not in (x, y, z, w) and l.phone10 between '7000014410' and '7000014441'
     order by l.id limit 1;
    update public.calling_leads set assigned_at = t0 - interval '30 minutes' where id = u;
    r := public.calling__distribute(t0);
    r2 := public.calling__distribute(t0);
    tn := tn || text 'T5 no other caller free: the lead stays, one alert (not repeated)';
    td := td || (r::text || ' / ' || r2::text);
    tp := tp || ((r->>'sla_alerts')::int = 1 and (r->>'sla_rerouted')::int = 0 and (r2->>'sla_alerts')::int = 0
                 and (pg_temp.cd_q(u)).owner = cC and (pg_temp.cd_q(u)).sla_at = t0
                 and (select count(*) from public.calling_lead_events e where e.lead_id = u and e.kind = 'sla_reroute' and e.alert
                      and e.after->>'why' = 'sla_no_target') = 1);
    -- assigned before today's opening: the clock starts at opening
    select l.id into t from public.calling_leads l join public.calling_queue q2 on q2.lead_id = l.id
     where l.assigned_to = cA and q2.level = 3 and l.id <> x and l.phone10 between '7000014410' and '7000014441'
     order by l.id limit 1;
    update public.calling_settings set hours_start = ((t0 at time zone 'Asia/Kolkata') - interval '5 minutes')::time where id = 1;
    update public.calling_leads set assigned_at = t0 - interval '2 hours' where id = t;
    r := public.calling__distribute(t0);
    tn := tn || text 'T6 assigned before today''s opening: SLA counts from opening (5 min ago → not yet)';
    td := td || r::text;
    tp := tp || (t is not null and (r->>'sla_rerouted')::int = 0 and (r->>'sla_alerts')::int = 0 and (pg_temp.cd_q(t)).sla_at is null);
    update public.calling_settings set hours_start = '06:00' where id = 1;
    r := pg_temp.cd_rpc(adm, 'calling_alerts', '{}');
    tn := tn || text 'T7 admin alerts list shows both SLA alerts';
    select count(*) into n from jsonb_array_elements(r->'rows') a where a->>'why' in ('sla', 'sla_no_target') and (a->>'lead_id')::uuid in (x, u);
    td := td || format('%s', n); tp := tp || (n = 2);
    update public.calling_queue set lease_owner = null, lease_until = null where lead_id = w;

    -- ── R. admin reassign ── (A owns 6 open leads)
    r := pg_temp.cd_rpc(cA, 'calling_next_lead', '{}');
    cbl := (r->'lead'->>'id')::uuid;
    v_cb := date_trunc('minute', t0) + interval '61 minutes';
    r := pg_temp.cd_rpc(cA, 'calling_dispose', jsonb_build_object('lead_id', cbl, 'outcome', 'callback', 'callback_at', v_cb));
    r2 := pg_temp.cd_rpc(cA, 'calling_next_lead', '{}');
    dnl := (r2->'lead'->>'id')::uuid;
    r2 := pg_temp.cd_rpc(cA, 'calling_dispose', jsonb_build_object('lead_id', dnl, 'outcome', 'dnd'));
    select count(*) into n_open from public.calling_leads l join public.calling_queue q2 on q2.lead_id = l.id
     where l.assigned_to = cA and not l.is_trashed and q2.closed_by is null;
    tn := tn || text 'R0 setup: A has a callback and a closed (DND) lead';
    td := td || (r::text || ' / ' || r2::text || format(' · open %s', n_open));
    tp := tp || (r->>'ok' = 'true' and r2->>'ok' = 'true' and cbl is not null and dnl is not null and n_open = 5);
    r := pg_temp.cd_rpc(adm, 'calling_reassign', jsonb_build_object('from', cA, 'to', cB));
    tn := tn || text 'R1 move all of A to B with a pending callback: warning with counts, nothing moved';
    td := td || r::text;
    tp := tp || (r->>'error' = 'confirm_callbacks' and (r->>'leads')::int = 5 and (r->>'callbacks')::int = 1
                 and (pg_temp.cd_q(cbl)).owner = cA and pg_temp.cd_load(cB) = 0);
    select count(*) into rt from realtime.messages where topic = 'calling_leads';
    select count(*) into n from public.calling_lead_events where kind = 'reassign' and actor = adm;
    r := pg_temp.cd_rpc(adm, 'calling_reassign', jsonb_build_object('from', cA, 'to', cB, 'confirm', true));
    q := pg_temp.cd_q(cbl);
    tn := tn || text 'R2 confirmed: all 5 open leads moved, the callback lock moved to B, the closed lead stays';
    td := td || (r::text || format(' · cb owner B %s by B %s at %s L%s · dnd owner A %s', q.owner = cB, q.callback_by = cB,
                                   q.callback_at = v_cb, q.level, (select assigned_to from public.calling_leads where id = dnl) = cA));
    tp := tp || (r->>'ok' = 'true' and (r->>'moved')::int = 5 and (r->>'callbacks_moved')::int = 1
                 and q.owner = cB and q.callback_by = cB and q.callback_at = v_cb and q.level = 0
                 and (select assigned_to from public.calling_leads where id = dnl) = cA
                 and (select count(*) from public.calling_leads l join public.calling_queue q2 on q2.lead_id = l.id
                       where l.assigned_to = cA and q2.closed_by is null) = 0
                 and pg_temp.cd_load(cB) = 5);
    select count(*) into n2 from public.calling_lead_events where kind = 'reassign' and actor = adm;
    tn := tn || text 'R2 audited: one reassign event per lead (admin, from A), callback note; one realtime broadcast';
    td := td || format('events +%s · broadcasts +%s · note %s', n2 - n,
                       (select count(*) from realtime.messages where topic = 'calling_leads') - rt,
                       (select e.note from public.calling_lead_events e where e.lead_id = cbl and e.kind = 'reassign' and e.actor = adm));
    tp := tp || (n2 - n = 5
                 and (select count(*) from realtime.messages where topic = 'calling_leads') - rt = 1
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = cbl and e.kind = 'reassign' and e.actor = adm
                             and (e.before->>'owner')::uuid = cA and (e.after->>'owner')::uuid = cB and e.after->>'why' = 'admin'
                             and e.after->>'callback_moved' = 'true'
                             and e.note like 'callback at % IST moved from ZZCD callerA to ZZCD callerB'));
    tn := tn || text 'R2 the SLA marker is cleared on moved leads';
    td := td || format('x owner B %s sla_at %s · B rows with sla_at %s', (pg_temp.cd_q(x)).owner = cB, (pg_temp.cd_q(x)).sla_at,
                       (select count(*) from public.calling_queue q2 where q2.owner = cB and q2.sla_at is not null));
    tp := tp || ((select count(*) from public.calling_queue q2 where q2.owner = cB and q2.sla_at is not null) = 0
                 and ((pg_temp.cd_q(x)).owner = cB or x = dnl));
    select l.id into mv from public.calling_leads l where l.assigned_to = cB and l.id <> cbl order by l.id limit 1;
    r := pg_temp.cd_rpc(adm, 'calling_reassign', jsonb_build_object('ids', jsonb_build_array(mv, dnl, mv), 'to', cA));
    tn := tn || text 'R3 chosen leads: moved 1, one already A''s skipped'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and (r->>'moved')::int = 1 and (r->>'skipped')::int = 1 and (pg_temp.cd_q(mv)).owner = cA);
    r := pg_temp.cd_rpc(adm, 'calling_reassign', jsonb_build_object('ids', jsonb_build_array(mv), 'from', cA, 'to', cB));
    r2 := pg_temp.cd_rpc(adm, 'calling_reassign', jsonb_build_object('from', cA, 'to', u0));
    r3 := pg_temp.cd_rpc(adm, 'calling_reassign', jsonb_build_object('from', cA, 'to', cA));
    tn := tn || text 'R4 reassign: ids and from together / target not a caller / same caller refused';
    td := td || (r::text || ' / ' || r2::text || ' / ' || r3::text);
    tp := tp || (r->>'error' = 'ids_or_from' and r2->>'error' = 'not_a_caller' and r3->>'error' = 'same_caller');
    r := pg_temp.cd_rpc(adm, 'calling_reassign', jsonb_build_object('ids', jsonb_build_array('x'), 'to', cA));
    r2 := pg_temp.cd_rpc(adm, 'calling_reassign', jsonb_build_object('ids', '[]'::jsonb, 'to', cA));
    r3 := pg_temp.cd_rpc(adm, 'calling_reassign', jsonb_build_object('ids', jsonb_build_array(mv), 'to', cA, 'confirm', 'yes'));
    tn := tn || text 'R4 reassign: bad id / empty list / bad confirm refused';
    td := td || (r::text || ' / ' || r2::text || ' / ' || r3::text);
    tp := tp || (r->>'error' = 'invalid_value' and r2->>'error' = 'invalid_value' and r3->>'error' = 'invalid_value');

    -- ── B. live board ──
    update public.calling_caller_state set shift_started_at = t0 - interval '20 minutes' where user_id in (cA, cC);
    r := pg_temp.cd_rpc(adm, 'calling_live_board', '{}');
    r2 := pg_temp.cd_board_row(r, cA); r3 := pg_temp.cd_board_row(r, cB);
    tn := tn || text 'B1 live board per caller: load, callbacks today, calls today, connected, shift';
    td := td || (r2::text || ' / ' || r3::text);
    tp := tp || (r->>'ok' = 'true' and (r2->>'load')::int = pg_temp.cd_load(cA) and (r3->>'load')::int = pg_temp.cd_load(cB)
                 and (pg_temp.cd_board_row(r, cC)->>'load')::int = pg_temp.cd_load(cC)
                 and (r3->>'callbacks_today')::int = 1 and (r2->>'calls_today')::int = 2 and (r2->>'connected_today')::int = 1
                 and r2->>'on_shift' = 'true' and r3->>'on_shift' = 'false' and r3->>'active' = 'false'
                 and (r2->>'capacity')::int = 6 and r2->>'capacity_custom' = 'true');
    tn := tn || text 'B2 idle: on shift 20 min with no outcome = idle; an outcome just now = not idle';
    td := td || format('A idle %s · C idle %s', r2->>'idle', pg_temp.cd_board_row(r, cC)->>'idle');
    tp := tp || (r2->>'idle' = 'false' and pg_temp.cd_board_row(r, cC)->>'idle' = 'true');
    tn := tn || text 'B3 totals: callbacks due today, SLA today, calls today, connect rate, pool';
    td := td || (r->'totals')::text;
    tp := tp || ((r->'totals'->>'callbacks_due_today')::int >= 1 and (r->'totals'->>'sla_today')::int >= 2
                 and (r->'totals'->>'calls_today')::int >= 2 and r->'totals'->>'connect_rate' is not null
                 and (r->'totals'->>'pool_ready')::int >= 0 and r->'flags'->>'next_lead' = 'true' and r->>'hours_open' = 'true');

    -- ── X. shift end ──
    r := pg_temp.cd_rpc(cA, 'calling_next_lead', '{}');
    pl := (r->'lead'->>'id')::uuid;
    r := pg_temp.cd_rpc(cA, 'calling_shift', '{"on":false}');
    q := pg_temp.cd_q(pl);
    tn := tn || text 'X1 end shift: off shift, the held lead released but still mine';
    td := td || (r::text || format(' · lead %s owner A %s lease %s', pl, q.owner = cA, q.lease_owner));
    tp := tp || (r->>'ok' = 'true' and r->>'on_shift' = 'false' and (r->>'released')::int = 1 and pl is not null
                 and q.owner = cA and q.lease_owner is null
                 and exists (select 1 from public.calling_lead_events e where e.lead_id = pl and e.kind = 'lease_expired'
                             and e.actor = cA and e.after->>'why' = 'shift_end'));
    update public.calling_queue set lease_owner = cC, lease_until = t0 + interval '10 minutes' where lead_id = w;
    r := pg_temp.cd_rpc(adm, 'calling_caller_set', jsonb_build_object('user_id', cC, 'active', false));
    tn := tn || text 'X2 admin pauses a caller: shift ended, held lead released, leads kept';
    td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and r->>'active' = 'false' and r->>'on_shift' = 'false' and (r->>'released')::int = 1
                 and (pg_temp.cd_q(w)).owner = cC and (pg_temp.cd_q(w)).lease_owner is null);
    r := pg_temp.cd_rpc(adm, 'calling_caller_set', jsonb_build_object('user_id', cC, 'active', true, 'capacity', null));
    tn := tn || text 'X3 admin un-pauses and resets the capacity to the default'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and r->>'active' = 'true' and r->'capacity' = 'null'::jsonb);

    -- ── Z. the job ends shifts on its own ──
    r := pg_temp.cd_rpc(cA, 'calling_shift', '{"on":true}');
    r2 := pg_temp.cd_rpc(cC, 'calling_shift', '{"on":true}');
    r3 := public.calling__distribute(pg_temp.cd_ist(0, '23:30'));
    tn := tn || text 'Z1 after calling hours the job ends every shift and assigns nothing';
    td := td || (r::text || ' / ' || r2::text || ' / ' || r3::text);
    tp := tp || (r->>'on_shift' = 'true' and r2->>'on_shift' = 'true' and (r3->>'shifts_ended')::int >= 2
                 and (r3->>'distributed')::int = 0 and (r3->>'sla_rerouted')::int = 0
                 and not exists (select 1 from public.calling_caller_state where on_shift));
    r := pg_temp.cd_rpc(cA, 'calling_shift', '{"on":true}');
    delete from public.user_roles where user_id = cA and role::text = 'caller';
    r2 := public.calling__distribute(t0);
    tn := tn || text 'Z2 a caller who lost the caller role is taken off shift by the job';
    td := td || (r::text || ' / ' || r2::text);
    tp := tp || (r->>'on_shift' = 'true' and (r2->>'shifts_ended')::int = 1
                 and not (select on_shift from public.calling_caller_state where user_id = cA));

    r := public.calling__tick();
    tn := tn || text 'Z3 the job runs clean at the end'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and r->'errors' = '[]'::jsonb);
    tn := tn || text 'Z4 nothing went to the Elevate outbox';
    select count(*) into n from public.elevate_outbox; td := td || format('%s → %s', ob, n); tp := tp || (n = ob);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x2.n, x2.p, x2.d from unnest(tn, tp, td) as x2(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_calling_distribution_tests();
