-- Calling · admin Call Log + admin-only recordings — tests for migration 0277 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call. The last statement returns one row per
-- test: test | pass | detail. Everything is rolled back at the end (ZDONE). No flag or setting is touched.
-- Fake data only (ZZCLOG names / @example.invalid / 90000001xx phones). Every test call is dated March 2031, so the
-- real staging calls never show up in a date-filtered answer. Refuses to run unless app_flags.environment = 'staging'.

create or replace function pg_temp.clog_user(p_tag text, p_role text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid(); e text := 'zzclog-' || lower(p_tag) || '@example.invalid';
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, e, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, e, 'ZZCLOG ' || p_tag)
    on conflict (id) do update set full_name = excluded.full_name;
  if p_role is not null then insert into public.user_roles (user_id, role) values (u, p_role::public.app_role); end if;
  return u;
end $$;

create or replace function pg_temp.clog_call(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated; end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.clog_rpc(p_uid uuid, p_fn text, p jsonb, p_anon boolean default false)
returns jsonb language sql as $$ select pg_temp.clog_call(p_uid, format('select public.%I(%L::jsonb)', p_fn, p::text), p_anon) $$;

-- a call at a fixed time
create or replace function pg_temp.clog_add(p_lead uuid, p_caller uuid, p_at timestamptz, p_status text, p_sec int, p_file text,
                                            p_dir text default 'outbound', p_to text default null)
returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into public.calling_call_events (lead_id, caller_id, direction, to_phone, status, billedsec, recording_file, recording_url, created_at)
  values (p_lead, p_caller, p_dir, coalesce(p_to, (select phone from public.calling_leads where id = p_lead)), p_status, p_sec, p_file,
          case when p_file is not null then '/api/calling/recording/' || p_file end, p_at)
  returning id into v;
  return v;
end $$;

-- what the caller saved, at a fixed time
create or replace function pg_temp.clog_saved(p_lead uuid, p_actor uuid, p_at timestamptz, p_outcome text, p_reason text default null, p_note text default null)
returns void language sql as $$
  insert into public.calling_lead_events (lead_id, actor, kind, after, note, created_at)
  values (p_lead, p_actor, 'disposition', jsonb_strip_nulls(jsonb_build_object('outcome', p_outcome, 'reason', p_reason)), p_note, p_at)
$$;

-- one row of an answer, by call id
create or replace function pg_temp.clog_row(p_res jsonb, p_id uuid)
returns jsonb language sql as $$ select x from jsonb_array_elements(p_res->'rows') x where x->>'id' = p_id::text $$;

create or replace function pg_temp.run_calling_call_log_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; cA uuid; cB uuid; gro uuid; stf uuid; usr uuid;
  l1 uuid; l2 uuid; l3 uuid;
  c1 uuid; c2 uuid; c3 uuid; c4 uuid; c5 uuid; c6 uuid; c7 uuid; c8 uuid; c9 uuid; c10 uuid;
  r jsonb; r2 jsonb; x jsonb; cur jsonb; s text; n int; i int;
  win jsonb := '{"from":"2031-03-10","to":"2031-03-16"}'::jsonb;
  want uuid[]; got uuid[]; pages int;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    perform set_config('calling.quiet', 'on', true);   -- no realtime broadcast for the fake leads

    adm := pg_temp.clog_user('admin', 'admin');
    cA  := pg_temp.clog_user('callerA', 'caller');
    cB  := pg_temp.clog_user('callerB', 'caller');
    gro := pg_temp.clog_user('growth', 'growth');
    stf := pg_temp.clog_user('staff', 'staff');
    usr := pg_temp.clog_user('student');

    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZCLOG Asha', '919000000181', 'manual', cA) returning id into l1;
    insert into public.calling_leads (name, phone, source, assigned_to) values ('ZZCLOG Bala', '919000000182', 'manual', cB) returning id into l2;
    insert into public.calling_leads (name, phone, source, assigned_to, is_trashed) values ('ZZCLOG 100%_x', '919000000183', 'manual', cA, true) returning id into l3;

    c1 := pg_temp.clog_add(l1, cA, '2031-03-10 06:00+00', 'completed', 60, 'zzclog-1.mp3');
    c6 := pg_temp.clog_add(null, null, '2031-03-11 06:00+00', 'missed', null, null, 'inbound', '919000000199');
    c2 := pg_temp.clog_add(l1, cA, '2031-03-12 06:00+00', 'missed', null, null);
    c4 := pg_temp.clog_add(l2, cB, '2031-03-13 06:00+00', 'initiated', null, null);
    c5 := pg_temp.clog_add(l2, cB, '2031-03-13 07:00+00', 'answered', null, null);
    c3 := pg_temp.clog_add(l1, cA, '2031-03-14 06:00+00', 'completed', 30, 'zzclog-3.mp3');
    c7 := pg_temp.clog_add(l2, cB, '2031-03-15 18:29:59+00', 'completed', 100, 'zzclog-7.mp3');   -- 15 Mar 23:59:59 IST
    c8 := pg_temp.clog_add(l3, cA, '2031-03-15 18:30:00+00', 'completed', 10, null);              -- 16 Mar 00:00:00 IST
    c9 := pg_temp.clog_add(l3, cA, '2031-03-15 18:30:00+00', 'missed', null, null);               -- same instant as c8

    perform pg_temp.clog_saved(l1, cA, '2031-03-10 06:02+00', 'connected', null, 'zz n1');
    perform pg_temp.clog_saved(l1, cA, '2031-03-10 06:10+00', 'callback');                        -- later: not the first
    perform pg_temp.clog_saved(l1, cB, '2031-03-12 06:01+00', 'not_connected', null, 'zz other caller');
    perform pg_temp.clog_saved(l1, cA, '2031-03-14 06:05+00', 'not_interested', 'fees', 'zz n3');
    perform pg_temp.clog_saved(l2, cB, '2031-03-15 18:31+00', 'interested', null, 'zz n7');

    -- ── A. who may read it ──
    r := pg_temp.clog_rpc(adm, 'calling_call_log', win);
    tn := tn || text 'A an admin reads the call log'; td := td || (r - 'rows')::text; tp := tp || (r->>'ok' = 'true' and jsonb_array_length(r->'rows') = 9);
    r2 := pg_temp.clog_rpc(cA, 'calling_call_log', win);
    tn := tn || text 'A a caller is refused'; td := td || r2::text; tp := tp || (r2->>'message' = 'forbidden' and r2->>'sqlstate' = '42501');
    r2 := pg_temp.clog_rpc(gro, 'calling_call_log', win);
    tn := tn || text 'A a growth user is refused'; td := td || r2::text; tp := tp || (r2->>'message' = 'forbidden' and r2->>'sqlstate' = '42501');
    r2 := pg_temp.clog_rpc(stf, 'calling_call_log', win);
    tn := tn || text 'A a staff user is refused'; td := td || r2::text; tp := tp || (r2->>'message' = 'forbidden' and r2->>'sqlstate' = '42501');
    r2 := pg_temp.clog_rpc(usr, 'calling_call_log', win);
    tn := tn || text 'A a signed-in student is refused'; td := td || r2::text; tp := tp || (r2->>'message' = 'forbidden' and r2->>'sqlstate' = '42501');
    r2 := pg_temp.clog_rpc(null, 'calling_call_log', win, true);
    tn := tn || text 'A anon is refused'; td := td || r2::text; tp := tp || (r2->>'sqlstate' = '42501' and r2->>'ok' is null);
    select format('definer=%s path=%s anon=%s public=%s authenticated=%s', p.prosecdef::text, array_to_string(p.proconfig, ','),
                  has_function_privilege('anon', p.oid, 'execute')::text, has_function_privilege('public', p.oid, 'execute')::text,
                  has_function_privilege('authenticated', p.oid, 'execute')::text)
      into s from pg_proc p where p.oid = 'public.calling_call_log(jsonb)'::regprocedure;
    tn := tn || text 'A security definer, empty search_path, not callable by anon or public'; td := td || s;
    tp := tp || (s = 'definer=true path=search_path="" anon=false public=false authenticated=true');
    tn := tn || text 'A browsers have no table access to the calls'; td := td || has_table_privilege('authenticated', 'public.calling_call_events', 'select')::text;
    tp := tp || (not has_table_privilege('authenticated', 'public.calling_call_events', 'select') and not has_table_privilege('anon', 'public.calling_call_events', 'select'));

    -- ── B. bad requests ──
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"status":"completed"}');
    tn := tn || text 'B an unknown key is refused'; td := td || r2::text; tp := tp || (r2->>'error' = 'unknown_key' and r2->>'key' = 'status');
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', '[1]'::jsonb);
    tn := tn || text 'B a request that is not an object is refused'; td := td || r2::text; tp := tp || (r2->>'error' = 'bad_request');
    s := ''; n := 0;
    foreach x in array array['{"from":"2031-02-30"}', '{"from":"15-03-2031"}', '{"from":20310315}', '{"from":"2031-03-15T00:00"}',
                             '{"to":"2031-13-01"}', '{"to":"0000-00-00"}', '{"to":true}', '{"from":"2031-03-16","to":"2031-03-10"}']::jsonb[] loop
      r2 := pg_temp.clog_rpc(adm, 'calling_call_log', x);
      if r2->>'error' = 'invalid_value' and r2->>'key' in ('from', 'to') then n := n + 1; else s := s || x::text || ' → ' || r2::text || ' '; end if;
    end loop;
    tn := tn || text 'B bad dates are refused (not a day, wrong format, wrong type, end before start)'; td := td || (n || ' of 8 ' || s); tp := tp || (n = 8);
    s := ''; n := 0;
    foreach x in array array['{"caller":"nobody"}', '{"caller":7}', '{"answered":"maybe"}', '{"answered":true}', '{"search":42}',
                             '{"limit":0}', '{"limit":"50"}', '{"limit":1.5}', '{"limit":-3}',
                             '{"cursor":"x"}', '{"cursor":{"at":"2031-03-10T06:00:00+00:00"}}',
                             '{"cursor":{"at":"2031-03-10T06:00:00+00:00","id":"nope"}}',
                             '{"cursor":{"at":"yesterday-ish","id":"00000000-0000-0000-0000-000000000001"}}',
                             '{"cursor":{"at":"infinity","id":"00000000-0000-0000-0000-000000000001"}}',
                             '{"cursor":{"at":"2031-03-10T06:00:00+00:00","id":"00000000-0000-0000-0000-000000000001","x":1}}']::jsonb[] loop
      r2 := pg_temp.clog_rpc(adm, 'calling_call_log', x);
      if r2->>'error' = 'invalid_value' then n := n + 1; else s := s || x::text || ' → ' || r2::text || ' '; end if;
    end loop;
    tn := tn || text 'B bad caller / answered / search / limit / cursor are refused'; td := td || (n || ' of 15 ' || s); tp := tp || (n = 15);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', jsonb_build_object('search', repeat('x', 101)));
    tn := tn || text 'B a search over 100 characters is refused'; td := td || r2::text; tp := tp || (r2->>'error' = 'invalid_value' and r2->>'key' = 'search');
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"limit":1000}');
    tn := tn || text 'B the page size is capped at 100'; td := td || (r2->>'limit'); tp := tp || (r2->>'ok' = 'true' and (r2->>'limit')::int = 100);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"from":null,"caller":null,"search":""}');
    tn := tn || text 'B null and empty filters mean "no filter"'; td := td || (r2 - 'rows')::text; tp := tp || (r2->>'ok' = 'true');

    -- ── C. the list and the totals ──
    tn := tn || text 'C totals for the date range: 9 calls, 5 answered, 3 not answered, 1 no report, 200 s'; td := td || (r->'totals')::text;
    tp := tp || (r->'totals' = '{"calls":9,"answered":5,"not_answered":3,"no_report":1,"talk_sec":200}'::jsonb);
    select array_agg(e.id order by e.created_at desc, e.id desc) into want from public.calling_call_events e where e.id in (c1, c2, c3, c4, c5, c6, c7, c8, c9);
    select array_agg((v->>'id')::uuid order by o) into got from jsonb_array_elements(r->'rows') with ordinality as t(v, o);
    tn := tn || text 'C newest call first, ties by id'; td := td || (got = want)::text; tp := tp || (got = want and (r->'next') = 'null'::jsonb);
    x := pg_temp.clog_row(r, c1);
    tn := tn || text 'C a row has the student, phone, caller, status, talk seconds and recording link'; td := td || x::text;
    tp := tp || (x->>'student' = 'ZZCLOG Asha' and x->>'phone' = '919000000181' and x->>'caller' = 'ZZCLOG callerA' and x->>'caller_id' = cA::text
                 and x->>'status' = 'completed' and (x->>'talk_sec')::int = 60 and x->>'recording_url' = '/api/calling/recording/zzclog-1.mp3'
                 and (x->>'at')::timestamptz = '2031-03-10 06:00+00' and x->>'lead_id' = l1::text and x->>'direction' = 'outbound');
    x := pg_temp.clog_row(r, c6);
    tn := tn || text 'C a call with no lead and no caller is still listed'; td := td || x::text;
    tp := tp || (x->>'student' is null and x->>'caller' is null and x->>'phone' = '919000000199' and x->>'direction' = 'inbound' and x->>'result' is null);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', '{"from":"2031-03-15","to":"2031-03-15"}');
    tn := tn || text 'C a day is an IST day: 23:59:59 IST is in, 00:00:00 IST the next day is out'; td := td || (r2 - 'rows')::text;
    tp := tp || ((r2->'totals'->>'calls')::int = 1 and r2->'rows'->0->>'id' = c7::text);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', '{"from":"2031-03-16","to":"2031-03-16"}');
    tn := tn || text 'C the next IST day has the two midnight calls'; td := td || (r2->'totals')::text; tp := tp || ((r2->'totals'->>'calls')::int = 2);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || jsonb_build_object('caller', cB));
    tn := tn || text 'C caller filter'; td := td || (r2->'totals')::text;
    tp := tp || (r2->'totals' = '{"calls":3,"answered":2,"not_answered":0,"no_report":1,"talk_sec":100}'::jsonb
                 and not exists (select 1 from jsonb_array_elements(r2->'rows') v where v->>'caller_id' <> cB::text));
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"answered":"yes"}');
    tn := tn || text 'C answered = completed or answered'; td := td || (r2->'totals')::text;
    tp := tp || ((r2->'totals'->>'calls')::int = 5 and (r2->'totals'->>'not_answered')::int = 0
                 and not exists (select 1 from jsonb_array_elements(r2->'rows') v where v->>'status' not in ('completed', 'answered')));
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"answered":"no"}');
    tn := tn || text 'C not answered = missed'; td := td || (r2->'totals')::text;
    tp := tp || ((r2->'totals'->>'calls')::int = 3 and not exists (select 1 from jsonb_array_elements(r2->'rows') v where v->>'status' <> 'missed'));
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"search":"  zzclog ASHA "}');
    tn := tn || text 'C search by name (any case, trimmed)'; td := td || (r2->'totals')::text; tp := tp || ((r2->'totals'->>'calls')::int = 3);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"search":"+91 90000-00182"}');
    tn := tn || text 'C search by phone (written any way)'; td := td || (r2->'totals')::text;
    tp := tp || ((r2->'totals'->>'calls')::int = 3 and not exists (select 1 from jsonb_array_elements(r2->'rows') v where v->>'lead_id' <> l2::text));
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"search":"9000000199"}');
    tn := tn || text 'C phone search finds a call that has no lead'; td := td || (r2->'totals')::text;
    tp := tp || ((r2->'totals'->>'calls')::int = 1 and r2->'rows'->0->>'id' = c6::text);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"search":"%"}');
    tn := tn || text 'C % in a search is a plain character, not "anything"'; td := td || (r2->'totals')::text; tp := tp || ((r2->'totals'->>'calls')::int = 2);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"search":"100%_x"}');
    tn := tn || text 'C _ in a search is a plain character too'; td := td || (r2->'totals')::text; tp := tp || ((r2->'totals'->>'calls')::int = 2);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || jsonb_build_object('search', ''' or 1=1 --'));
    tn := tn || text 'C a search with SQL in it finds nothing and breaks nothing'; td := td || (r2 - 'rows')::text;
    tp := tp || (r2->>'ok' = 'true' and (r2->'totals'->>'calls')::int = 0 and jsonb_array_length(r2->'rows') = 0);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || jsonb_build_object('caller', cA, 'answered', 'yes'));
    tn := tn || text 'C filters work together'; td := td || (r2->'totals')::text;
    tp := tp || (r2->'totals' = '{"calls":3,"answered":3,"not_answered":0,"no_report":0,"talk_sec":100}'::jsonb);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', '{"from":"2032-01-01","to":"2032-01-02"}');
    tn := tn || text 'C nothing in the range: empty list, zero totals'; td := td || r2::text;
    tp := tp || (r2->>'ok' = 'true' and r2->'rows' = '[]'::jsonb and r2->'next' = 'null'::jsonb
                 and r2->'totals' = '{"calls":0,"answered":0,"not_answered":0,"no_report":0,"talk_sec":0}'::jsonb);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', '{}'::jsonb);
    tn := tn || text 'C no filter: every call, 50 a page'; td := td || (r2 - 'rows')::text;
    tp := tp || (r2->>'ok' = 'true' and (r2->>'limit')::int = 50 and jsonb_array_length(r2->'rows') <= 50
                 and (r2->'totals'->>'calls')::bigint = (select count(*) from public.calling_call_events));

    -- ── D. paging ──
    got := '{}'; cur := null; pages := 0; s := '';
    loop
      r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"limit":2}' || case when cur is null then '{}'::jsonb else jsonb_build_object('cursor', cur) end);
      pages := pages + 1;
      s := s || jsonb_array_length(r2->'rows') || case when pages = 1 then '' else (case when r2->'totals' = 'null'::jsonb then '' else '!totals' end) end || ' ';
      got := got || array(select (v->>'id')::uuid from jsonb_array_elements(r2->'rows') with ordinality as t(v, o) order by o);
      cur := r2->'next';
      exit when cur is null or cur = 'null'::jsonb or pages > 20;
    end loop;
    tn := tn || text 'D 2 a page: 5 pages, every call once, same order, no gaps or repeats'; td := td || (pages || ' pages: ' || s);
    tp := tp || (pages = 5 and got = want and btrim(s) = '2 2 2 2 1');
    got := '{}'; cur := null; pages := 0;
    loop
      r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"limit":1}' || case when cur is null then '{}'::jsonb else jsonb_build_object('cursor', cur) end);
      pages := pages + 1;
      got := got || array(select (v->>'id')::uuid from jsonb_array_elements(r2->'rows') v);
      cur := r2->'next';
      exit when cur is null or cur = 'null'::jsonb or pages > 20;
    end loop;
    tn := tn || text 'D 1 a page across two calls at the same instant: both shown once'; td := td || (pages || ' pages');
    tp := tp || (pages = 9 and got = want);
    r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"limit":4}');
    got := array(select (v->>'id')::uuid from jsonb_array_elements(r2->'rows') with ordinality as t(v, o) order by o);
    c10 := pg_temp.clog_add(l1, cA, '2031-03-16 10:00+00', 'missed', null, null);   -- a new call arrives while the admin is reading
    cur := r2->'next'; pages := 1;
    loop
      r2 := pg_temp.clog_rpc(adm, 'calling_call_log', win || '{"limit":4}' || jsonb_build_object('cursor', cur));
      pages := pages + 1;
      got := got || array(select (v->>'id')::uuid from jsonb_array_elements(r2->'rows') with ordinality as t(v, o) order by o);
      cur := r2->'next';
      exit when cur is null or cur = 'null'::jsonb or pages > 20;
    end loop;
    tn := tn || text 'D a new call while paging: the next pages still show each older call once'; td := td || (pages || ' pages, ' || cardinality(got) || ' rows');
    tp := tp || (got = want and not (c10 = any (got)));
    delete from public.calling_call_events where id = c10;

    -- ── E. the result saved after a call ──
    r := pg_temp.clog_rpc(adm, 'calling_call_log', win);
    x := pg_temp.clog_row(r, c1);
    tn := tn || text 'E the first result the same caller saved after the call (not a later one)'; td := td || x::text;
    tp := tp || (x->>'result' = 'connected' and x->>'note' = 'zz n1' and x->>'reason' is null and (x->>'result_at')::timestamptz = '2031-03-10 06:02+00');
    x := pg_temp.clog_row(r, c2);
    tn := tn || text 'E another caller''s result on the same lead is not used: Not saved'; td := td || x::text;
    tp := tp || (x->>'result' is null and x->>'note' is null and x->>'result_at' is null);
    x := pg_temp.clog_row(r, c3);
    tn := tn || text 'E result with a reason and a note'; td := td || x::text;
    tp := tp || (x->>'result' = 'not_interested' and x->>'reason' = 'fees' and x->>'note' = 'zz n3');
    tn := tn || text 'E a result saved after the lead''s next call belongs to that call, not to the earlier ones';
    td := td || format('c4=%s c5=%s c7=%s', pg_temp.clog_row(r, c4)->>'result', pg_temp.clog_row(r, c5)->>'result', pg_temp.clog_row(r, c7)->>'result');
    tp := tp || (pg_temp.clog_row(r, c4)->>'result' is null and pg_temp.clog_row(r, c5)->>'result' is null
                 and pg_temp.clog_row(r, c7)->>'result' = 'interested' and pg_temp.clog_row(r, c7)->>'note' = 'zz n7');

    -- ── F. recordings: admins only ──
    r2 := pg_temp.clog_rpc(adm, 'calling_recording_ok', '{"file":"zzclog-1.mp3"}');
    tn := tn || text 'F an admin may hear a recording'; td := td || r2::text; tp := tp || (r2 = '{"ok":true,"file":"zzclog-1.mp3"}'::jsonb);
    r2 := pg_temp.clog_rpc(cA, 'calling_recording_ok', '{"file":"zzclog-1.mp3"}');
    tn := tn || text 'F a caller is refused the recording of their own call'; td := td || r2::text; tp := tp || (r2 = '{"ok":false,"file":"zzclog-1.mp3"}'::jsonb);
    r2 := pg_temp.clog_rpc(cB, 'calling_recording_ok', '{"file":"zzclog-1.mp3"}');
    tn := tn || text 'F a caller is refused another caller''s recording'; td := td || r2::text; tp := tp || (r2 = '{"ok":false,"file":"zzclog-1.mp3"}'::jsonb);
    r2 := pg_temp.clog_rpc(gro, 'calling_recording_ok', '{"file":"zzclog-1.mp3"}');
    tn := tn || text 'F a growth user is refused a recording'; td := td || r2::text; tp := tp || (r2->>'message' = 'forbidden');
    r2 := pg_temp.clog_rpc(usr, 'calling_recording_ok', '{"file":"zzclog-1.mp3"}');
    tn := tn || text 'F a signed-in student is refused a recording'; td := td || r2::text; tp := tp || (r2->>'message' = 'forbidden');
    r2 := pg_temp.clog_rpc(null, 'calling_recording_ok', '{"file":"zzclog-1.mp3"}', true);
    tn := tn || text 'F anon is refused a recording'; td := td || r2::text; tp := tp || (r2->>'sqlstate' = '42501' and r2->>'ok' is null);
    r2 := pg_temp.clog_rpc(adm, 'calling_recording_ok', '{"file":"zzclog-nope.mp3"}');
    tn := tn || text 'F an admin and a file that does not exist: no'; td := td || r2::text; tp := tp || (r2 = '{"ok":false,"file":"zzclog-nope.mp3"}'::jsonb);
    r2 := pg_temp.clog_rpc(adm, 'calling_recording_ok', '{"file":"  "}');
    tn := tn || text 'F no file name: no'; td := td || r2::text; tp := tp || (r2 = '{"ok":false}'::jsonb);

    -- ── G. not changed ──
    r2 := pg_temp.clog_rpc(cA, 'calling_lead_calls', jsonb_build_object('lead_id', l1));
    tn := tn || text 'G a caller still sees their own lead''s call history (calling_lead_calls is not changed)'; td := td || (r2->>'ok');
    tp := tp || (r2->>'ok' = 'true' and jsonb_array_length(r2->'calls') = 3);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x2.n, x2.p, x2.d from unnest(tn, tp, td) as x2(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_calling_call_log_tests();
