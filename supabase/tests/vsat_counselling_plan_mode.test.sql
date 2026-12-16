-- VSAT counselling planner · "Set mode first" — tests for migration 0249 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- A. a complete draft for a student with no Online / Offline mode is a problem row (MODE_NOT_CHOSEN)
-- B. after the mode is set (Online or Offline) the same row is ready · C. an unfinished draft stays "incomplete"
-- D. a booked student with no mode whose draft is changed is a problem row too (the 16 Dec production case)
-- E. Send still refuses a no-mode row on its own · F. access unchanged.
--
-- Nothing is left behind: all test data is created inside a block that is rolled back with a private error code at
-- the end. Fake data only (@example.invalid, ZZTEST names).

create or replace function pg_temp.mk_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- a student at PI cleared with the academics the scholarship needs; p_mode = the counselling mode
create or replace function pg_temp.mk_app(p_id text, p_date uuid, p_mode text)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '@example.invalid'); s text;
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage) values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid')
  on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id,
    class10_year, class10_percentage, class10_maths_percentage, class12_year, class12_percentage, class12_maths_percentage,
    marks_physics_12, marks_chemistry_12, marks_maths_12, jee_registered, entrance_percentile, jee_main_maths_percentile,
    exam_percentile, exam_obtained_marks, exam_max_marks, vps_score, counselling_mode)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune', p_date,
    2024, 90, 85, 2026, 80, 70, 70, 70, 70, false, null, null, 80, 40, 50, 8.43, p_mode);
  update public.application_manager set exam_given = true where application_id = p_id;
  foreach s in array array['vsat_cleared', 'interview_scheduled', 'interviewed', 'pi_cleared'] loop
    perform public.vsat__move(p_id, s, 'active', 'zz test', 'system', null, null);
  end loop;
  return p_id;
end $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_role text default 'authenticated')
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_role = 'service_role' then
    perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
    set local role service_role;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select to_jsonb(public.%I(%L::jsonb))', p_fn, p::text) $$;

create or replace function pg_temp.slot(p_days int)
returns text language sql as $$ select to_char(now() + make_interval(days => p_days), 'YYYY-MM-DD"T"HH24:00:00"Z"') $$;

create or replace function pg_temp.plan_row(p_uid uuid, p_app text)
returns jsonb language sql as $$
  select coalesce((pg_temp.call_as(p_uid, pg_temp.rpc('vsat_counselling_plan', jsonb_build_object('application_ids', jsonb_build_array(p_app)))))->0, 'null'::jsonb)
$$;

create or replace function pg_temp.run_vsat_counselling_plan_mode_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; cz uuid; d uuid; n1 text; o1 text; i1 text; b1 text; r jsonb; s text;
  zl text := 'https://us06web.zoom.us/j/55555555555?pwd=zzmode';
  slot1 timestamptz := date_trunc('hour', now()) + interval '3 days';
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zztest-pm-adm@example.invalid');
    cz := pg_temp.mk_user('zztest-pm-cou@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (adm, 'admissions', null), (cz, 'counsellor', null);
    insert into public.vsat_counsellor_zoom (counsellor_id, zoom_link) values (cz, zl);
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
    values ('ZZTEST PM VSAT', 'zz-pm', current_date, now(), now() + interval '2 hours') returning id into d;
    n1 := pg_temp.mk_app('ZZT-PM-N', d, null);       -- no mode
    o1 := pg_temp.mk_app('ZZT-PM-O', d, null);       -- no mode, set to Offline in B
    i1 := pg_temp.mk_app('ZZT-PM-I', d, null);       -- no mode, unfinished draft
    b1 := pg_temp.mk_app('ZZT-PM-B', d, 'online');   -- booked, then mode cleared

    -- ── A ──
    insert into public.vsat_counselling_drafts (application_id, attempt_no, counsellor_id, slot_datetime) values (n1, 1, cz, slot1);
    r := pg_temp.plan_row(adm, n1);
    t_name := t_name || text 'A a complete draft for a student with no mode is a problem row: MODE_NOT_CHOSEN';
    t_det := t_det || left(r::text, 200);
    t_pass := t_pass || coalesce(r->>'state' = 'problem' and r->>'problem' = 'MODE_NOT_CHOSEN', false);

    -- ── B ──
    perform pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_mode_staff', jsonb_build_object('application_ids', jsonb_build_array(n1), 'mode', 'online')));
    r := pg_temp.plan_row(adm, n1);
    t_name := t_name || text 'B once the mode is set to Online the row is ready (Send would book it)';
    t_det := t_det || left(r::text, 200);
    t_pass := t_pass || coalesce(r->>'state' = 'ready' and r->'problem' = 'null'::jsonb, false);
    insert into public.vsat_counselling_drafts (application_id, attempt_no, counsellor_id, slot_datetime) values (o1, 1, cz, slot1 + interval '1 hour');
    perform pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_mode_staff', jsonb_build_object('application_ids', jsonb_build_array(o1), 'mode', 'offline')));
    r := pg_temp.plan_row(adm, o1);
    t_name := t_name || text 'B Offline counts as a mode too: ready';
    t_det := t_det || left(r::text, 200);
    t_pass := t_pass || coalesce(r->>'state' = 'ready', false);

    -- ── C ──
    insert into public.vsat_counselling_drafts (application_id, attempt_no, counsellor_id, slot_datetime) values (i1, 1, cz, null);
    r := pg_temp.plan_row(adm, i1);
    t_name := t_name || text 'C an unfinished draft (no time) still says incomplete, not the mode problem';
    t_det := t_det || left(r::text, 200);
    t_pass := t_pass || coalesce(r->>'state' = 'incomplete', false);

    -- ── D ──
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_assign_counsellor', jsonb_build_object('application_id', b1, 'counsellor_id', cz,
           'slot_datetime', to_char(slot1 + interval '2 hours', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'))));
    update public.application_manager set counselling_mode = null where application_id = b1;   -- like the bookings made before modes existed
    insert into public.vsat_counselling_drafts (application_id, attempt_no, counsellor_id, slot_datetime) values (b1, 1, cz, slot1 + interval '4 hours');
    r := pg_temp.plan_row(adm, b1);
    t_name := t_name || text 'D a booked student with no mode whose time is changed is a problem row (not "Change not sent")';
    t_det := t_det || left(r::text, 200);
    t_pass := t_pass || coalesce(r->>'state' = 'problem' and r->>'problem' = 'MODE_NOT_CHOSEN' and r->'booked' is not null and r->'booked' <> 'null'::jsonb, false);

    -- ── E ──
    insert into public.vsat_counselling_drafts (application_id, attempt_no, counsellor_id, slot_datetime)
    values (o1, 1, cz, slot1 + interval '1 hour') on conflict do nothing;
    update public.application_manager set counselling_mode = null where application_id = o1;
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_counselling_drafts_send', jsonb_build_object('application_ids', jsonb_build_array(o1))));
    t_name := t_name || text 'E Send still refuses a no-mode student on its own (MODE_NOT_CHOSEN), nothing booked';
    t_det := t_det || left(r::text, 200);
    t_pass := t_pass || coalesce(jsonb_array_length(r->'sent') = 0 and r->'skipped'->0->>'code' = 'MODE_NOT_CHOSEN'
                                 and not exists (select 1 from public.counselling_assignments x where x.application_id = o1), false);

    -- ── F ──
    r := pg_temp.call_as(cz, pg_temp.rpc('vsat_counselling_plan', jsonb_build_object('application_ids', jsonb_build_array(n1))));
    t_name := t_name || text 'F a counsellor still cannot open the planner (FORBIDDEN)';
    t_det := t_det || coalesce(r->>'message', left(r::text, 80)); t_pass := t_pass || coalesce(r->>'message' = 'FORBIDDEN', false);
    t_name := t_name || text 'F vsat_counselling_plan: definer, empty search_path, signed-in only (not anon)';
    select string_agg(p.proname, ',') into s from pg_proc p where p.oid = 'public.vsat_counselling_plan(jsonb)'::regprocedure
       and (not p.prosecdef or p.proconfig is distinct from array['search_path=""'] or has_function_privilege('anon', p.oid, 'execute')
            or not has_function_privilege('authenticated', p.oid, 'execute'));
    t_det := t_det || coalesce(s, 'ok'); t_pass := t_pass || (s is null);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_vsat_counselling_plan_mode_tests();
