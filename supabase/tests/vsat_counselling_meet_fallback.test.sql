-- VSAT counselling · Google Meet when the counsellor has no Zoom link — tests for migration 0244 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- A. no Zoom link → booked on Google Meet (meet_mode 'auto') · B. the calendar job makes a Meet; its link is saved
-- C. the email waits for the Meet, then carries it · D. the student's card gets the Meet link · E. Zoom → no-Zoom
-- counsellor moves the booking to Meet (old Zoom link dropped) · F. Meet → Zoom counsellor moves it to Zoom
-- G. offline and no-mode rules unchanged · H. the 4 emails say {{meeting_place}} · I. access unchanged.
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

create or replace function pg_temp.run_vsat_counselling_meet_fallback_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; ad uuid; cz uuid; cm uuid; d uuid; m1 text; m2 text; o1 text; x1 text;
  r jsonb; s text; ca public.counselling_assignments;
  zl text := 'https://us06web.zoom.us/j/44444444444?pwd=zzmeet';
  ml text := 'https://meet.google.com/zzt-meet-fbk';
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zztest-mf-adm@example.invalid');
    ad := pg_temp.mk_user('zztest-mf-admin@example.invalid');   -- an admin (sets Zoom links)
    insert into public.user_roles (user_id, role) values (ad, 'admin');
    cz := pg_temp.mk_user('zztest-mf-zoom@example.invalid');   -- has a Zoom link
    cm := pg_temp.mk_user('zztest-mf-meet@example.invalid');   -- no Zoom link
    insert into public.vsat_team (user_id, role, campus) values (adm, 'admissions', null), (cz, 'counsellor', null), (cm, 'counsellor', null);
    insert into public.vsat_counsellor_zoom (counsellor_id, zoom_link) values (cz, zl);
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
    values ('ZZTEST MF VSAT', 'zz-mf', current_date, now(), now() + interval '2 hours') returning id into d;
    m1 := pg_temp.mk_app('ZZT-MF-1', d, 'online');
    m2 := pg_temp.mk_app('ZZT-MF-2', d, 'online');
    o1 := pg_temp.mk_app('ZZT-MF-O', d, 'offline');
    x1 := pg_temp.mk_app('ZZT-MF-X', d, null);

    -- ── A. no Zoom link → Google Meet ──
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_assign_counsellor', jsonb_build_object('application_id', m1, 'counsellor_id', cm, 'slot_datetime', pg_temp.slot(3))));
    select * into ca from public.counselling_assignments x where x.application_id = m1;
    t_name := t_name || text 'A a counsellor with no Zoom link is booked on Google Meet (auto), the calendar job queued';
    t_det := t_det || format('%s | mode=%s link=%s sync=%s', left(coalesce(r->>'message', 'ok'), 60), ca.meet_mode, coalesce(ca.zoom_link, '-'), ca.meet_sync);
    t_pass := t_pass || coalesce(not (r ? 'sqlstate') and ca.meet_mode = 'auto' and ca.zoom_link is null and ca.meet_sync = 'pending', false);
    select string_agg(e.kind, ',') into s from public.vsat_counselling_events e where e.application_id = m1;
    t_name := t_name || text 'A one "scheduled" event is written';
    t_det := t_det || coalesce(s, '-'); t_pass := t_pass || coalesce(s = 'scheduled', false);

    -- ── C (before B). the email waits for the Meet ──
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_counselling_notices_claim', jsonb_build_object('application_ids', jsonb_build_array(m1), 'wait_for_meet', true)), 'service_role');
    t_name := t_name || text 'C while Google is making the Meet, the email waits (not claimed)';
    t_det := t_det || left(r::text, 120); t_pass := t_pass || coalesce(jsonb_array_length(r) = 0, false);

    -- ── B. the calendar job ──
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_counselling_sync_claim', jsonb_build_object('application_ids', jsonb_build_array(m1))), 'service_role');
    t_name := t_name || text 'B the calendar job gets the booking as Google Meet (auto), with no Zoom link';
    t_det := t_det || left(r::text, 200);
    t_pass := t_pass || coalesce(jsonb_array_length(r) = 1 and r->0->>'meet_mode' = 'auto' and r->0->'zoom_link' is distinct from to_jsonb(zl), false);
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_counselling_sync_release', jsonb_build_object(
           'id', r->0->>'id', 'version', (r->0->>'version')::int, 'claimed_at', r->0->>'claimed_at', 'outcome', 'ok',
           'calendar_event_id', 'vc0123456789abcdef0g0', 'meet_link', ml, 'meet_code', 'zzt-meet-fbk', 'event_gen', 0)), 'service_role');
    select * into ca from public.counselling_assignments x where x.application_id = m1;
    t_name := t_name || text 'B the Meet link and code Google made are saved on the booking';
    t_det := t_det || format('%s | sync=%s link=%s code=%s', left(coalesce(r->>'message', 'ok'), 60), ca.meet_sync, coalesce(ca.zoom_link, '-'), coalesce(ca.meet_code, '-'));
    t_pass := t_pass || coalesce(ca.meet_sync = 'ok' and ca.zoom_link = ml and ca.meet_code = 'zzt-meet-fbk', false);

    -- ── C. now the email goes, with the Meet link ──
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_counselling_notices_claim', jsonb_build_object('application_ids', jsonb_build_array(m1), 'wait_for_meet', true)), 'service_role');
    t_name := t_name || text 'C the "scheduled" email is claimed with the Meet link and meet_mode auto';
    t_det := t_det || left(r::text, 200);
    t_pass := t_pass || coalesce(jsonb_array_length(r) = 1 and r->0->>'kind' = 'scheduled' and r->0->>'meet_link' = ml and r->0->>'meet_mode' = 'auto', false);

    -- ── D. the student's card ──
    update public.counselling_assignments x set slot_datetime = now() + interval '5 minutes' where x.application_id = m1;
    r := pg_temp.call_as((select am.lead_id from public.application_manager am where am.application_id = m1), 'select public.vsat_my_counselling()');
    t_name := t_name || text 'D the student''s card has the Meet link (Join button)';
    t_det := t_det || left(r::text, 200);
    t_pass := t_pass || coalesce(not (r ? 'sqlstate') and r->>'meet_link' = ml, false);

    -- ── E. Zoom → counsellor with no Zoom link ──
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_assign_counsellor', jsonb_build_object('application_id', m2, 'counsellor_id', cz, 'slot_datetime', pg_temp.slot(4))));
    select * into ca from public.counselling_assignments x where x.application_id = m2;
    t_name := t_name || text 'E a counsellor with a Zoom link is still booked on Zoom';
    t_det := t_det || format('%s | mode=%s link=%s', left(coalesce(r->>'message', 'ok'), 60), ca.meet_mode, coalesce(ca.zoom_link, '-'));
    t_pass := t_pass || coalesce(ca.meet_mode = 'zoom' and ca.zoom_link = zl, false);
    update public.counselling_assignments x set meet_sync = 'ok', calendar_event_id = 'vczztestmfzoom0g0', meet_claimed_at = null where x.application_id = m2;
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_assign_counsellor', jsonb_build_object('application_id', m2, 'counsellor_id', cm, 'slot_datetime', pg_temp.slot(4))));
    select * into ca from public.counselling_assignments x where x.application_id = m2;
    t_name := t_name || text 'E moved to a counsellor with no Zoom link → Google Meet, the old Zoom link dropped, the calendar job queued';
    t_det := t_det || format('%s | mode=%s link=%s sync=%s', left(coalesce(r->>'message', 'ok'), 60), ca.meet_mode, coalesce(ca.zoom_link, '-'), ca.meet_sync);
    t_pass := t_pass || coalesce(not (r ? 'sqlstate') and ca.meet_mode = 'auto' and ca.zoom_link is null and ca.meet_sync = 'pending' and ca.counsellor_id = cm, false);
    select string_agg(e.kind, ',' order by e.created_at, e.version) into s from public.vsat_counselling_events e where e.application_id = m2;
    t_name := t_name || text 'E the move is a "rescheduled" event (old counsellor told, new one invited by planNotices)';
    t_det := t_det || coalesce(s, '-'); t_pass := t_pass || coalesce(s = 'scheduled,rescheduled', false);

    -- ── F. Meet → Zoom counsellor ──
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_assign_counsellor', jsonb_build_object('application_id', m2, 'counsellor_id', cz, 'slot_datetime', pg_temp.slot(4))));
    select * into ca from public.counselling_assignments x where x.application_id = m2;
    t_name := t_name || text 'F moved back to a counsellor with a Zoom link → Zoom with that link';
    t_det := t_det || format('%s | mode=%s link=%s', left(coalesce(r->>'message', 'ok'), 60), ca.meet_mode, coalesce(ca.zoom_link, '-'));
    t_pass := t_pass || coalesce(ca.meet_mode = 'zoom' and ca.zoom_link = zl, false);

    -- ── G. unchanged rules ──
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_assign_counsellor', jsonb_build_object('application_id', o1, 'counsellor_id', cm, 'slot_datetime', pg_temp.slot(5))));
    select * into ca from public.counselling_assignments x where x.application_id = o1;
    t_name := t_name || text 'G offline is still recorded only (no Meet, no calendar work)';
    t_det := t_det || format('mode=%s sync=%s', ca.meet_mode, ca.meet_sync);
    t_pass := t_pass || coalesce(ca.meet_mode = 'offline' and ca.zoom_link is null and ca.meet_sync = 'none', false);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_assign_counsellor', jsonb_build_object('application_id', x1, 'counsellor_id', cm, 'slot_datetime', pg_temp.slot(5))));
    t_name := t_name || text 'G no mode chosen is still refused (MODE_NOT_CHOSEN)';
    t_det := t_det || coalesce(r->>'message', 'not refused'); t_pass := t_pass || coalesce(r->>'message' = 'MODE_NOT_CHOSEN', false);
    r := pg_temp.call_as(ad, pg_temp.rpc('vsat_counsellor_zoom_set', jsonb_build_object('counsellor_id', cm, 'zoom_link', ml)));
    t_name := t_name || text 'G the Zoom link box still takes Zoom links only (an admin pasting a Meet link is refused)';
    t_det := t_det || coalesce(r->>'message', 'not refused'); t_pass := t_pass || coalesce(r->>'message' = 'BAD_VALUE: zoom_link', false);

    -- ── H. the emails ──
    select string_agg(x.step_key, ',' order by x.step_key) into s from public.vsat_comm_steps x
     where x.step_key in ('counselling_invite', 'counselling_rescheduled', 'counsellor_invite', 'counsellor_rescheduled')
       -- 0252 (16 Dec 2026): the student's invite has the admissions wording, which gives the Meeting Link and names no place
       and ((x.step_key <> 'counselling_invite' and x.email_body not like '%{{meeting_place}}%')
            or x.email_body like '%<b>Where:</b> Zoom%' or x.email_body like '%<b>Zoom:</b>%');
    t_name := t_name || text 'H no counselling email names Zoom as the only place; the 3 that name the place say {{meeting_place}}';
    t_det := t_det || coalesce(s, 'ok'); t_pass := t_pass || (s is null);

    -- ── I. access ──
    t_name := t_name || text 'I vsat__cs_schedule keeps its access (definer, empty search_path, not callable by browsers)';
    select string_agg(p.proname, ',') into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'vsat__cs_schedule'
       and (not p.prosecdef or p.proconfig is distinct from array['search_path=""'] or has_function_privilege('anon', p.oid, 'execute')
            or has_function_privilege('authenticated', p.oid, 'execute'));
    t_det := t_det || coalesce(s, 'ok'); t_pass := t_pass || (s is null);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_vsat_counselling_meet_fallback_tests();
