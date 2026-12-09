-- Tests for migration 0210 (STAGING ONLY): the campus is required before an interview is submitted, and the
-- interviewer / a manager can fill a missing campus.
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
-- Nothing is left behind: all test data is created inside a block that is rolled back with a private error code.
-- Fake data only (@example.invalid, ZZTEST names).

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

-- a student at "VSAT cleared" with the given campus (null = empty)
create or replace function pg_temp.mk_app(p_id text, p_campus text)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '-' || left(md5(random()::text), 6) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
  values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid') on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', p_campus);
  perform public.vsat__move(p_id, 'vsat_cleared', 'active', 'zz test', 'system', null, null);
  return p_id;
end $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_role text default 'authenticated')
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_role = 'anon' then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    set local role anon;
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

create or replace function pg_temp.book(p_adm uuid, p_int uuid, p_app text, p_slot interval)
returns jsonb language sql as $$
  select pg_temp.call_as(p_adm, pg_temp.rpc('vsat_assign_interview', jsonb_build_object('application_id', p_app, 'interviewer_id', p_int,
           'slot_datetime', now() + p_slot, 'duration_min', 30, 'auto_meet', true)))
$$;

-- the full interview form (staging's 0173 form), submitted by p_by
create or replace function pg_temp.submit(p_by uuid, p_app text)
returns jsonb language sql as $$
  select pg_temp.call_as(p_by, pg_temp.rpc('vsat_submit_interview', jsonb_build_object('application_id', p_app,
           'communication', 4, 'logic', 4, 'passion', 4, 'achievements', 4, 'why_program', 4,
           'cheating_seen', false, 'remarks', jsonb_build_object('communication', 'zz comm', 'logic', 'zz logic'),
           'coding_talent', false, 'cert_asked', true, 'drop_year', false, 'previous_jee', 'N/A', 'jee_pct', 91.5,
           'other_exams', 'N/A', 'class10_pct', 88, 'class11_pct', 80, 'class12_pct', 85, 'financial_capability', 'medium',
           'financial_reason', 'zz salaried', 'why_accept', 'zz why')))
$$;

create or replace function pg_temp.set_campus(p_by uuid, p_app text, p_campus text)
returns jsonb language sql as $$
  select pg_temp.call_as(p_by, pg_temp.rpc('vsat_set_student_campus', jsonb_build_object('application_id', p_app, 'campus', p_campus)))
$$;

create or replace function pg_temp.campus(p_app text)
returns text language sql as $$ select coalesce(am.campus_applied, '(empty)') from public.application_manager am where am.application_id = p_app $$;

create or replace function pg_temp.submitted(p_app text)
returns boolean language sql as $$
  select coalesce(bool_or(a.submitted_at is not null), false) from public.interview_assignments a where a.application_id = p_app
$$;

create or replace function pg_temp.run_vsat_interview_campus_required_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; int1 uuid; int2 uuid; stu uuid; r jsonb; s text; n int;
  a_empty text; a_nopref text; a_old text; a_fill text; a_admin text; a_done text;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;
    adm := pg_temp.mk_user('zz-cr-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    int1 := pg_temp.mk_user('zz-cr-int1-' || left(md5(random()::text), 6) || '@example.invalid');
    int2 := pg_temp.mk_user('zz-cr-int2-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (int1, 'interviewer', null), (int2, 'interviewer', null);

    a_empty  := pg_temp.mk_app('ZZT-CR-EMPTY', null);
    a_nopref := pg_temp.mk_app('ZZT-CR-NOPREF', 'No preference');
    a_old    := pg_temp.mk_app('ZZT-CR-OLD', 'Gurugram (Sushant University)');
    a_fill   := pg_temp.mk_app('ZZT-CR-FILL', '');
    a_admin  := pg_temp.mk_app('ZZT-CR-ADMIN', 'No preference');
    a_done   := pg_temp.mk_app('ZZT-CR-DONE', 'Ajeenkya DY Patil University — Pune');
    stu := (select am.lead_id from public.application_manager am where am.application_id = a_fill);
    select count(*) into n from (select pg_temp.book(adm, int1, x.app, interval '2 days' + x.i * interval '1 hour') b
                                   from unnest(array[a_empty, a_nopref, a_old, a_fill, a_admin, a_done]) with ordinality x(app, i)) q where q.b ? 'sqlstate';
    t_name := t_name || text 'S setup: 6 interviews booked to interviewer 1'; t_det := t_det || (n::text || ' booking errors'); t_pass := t_pass || (n = 0);

    -- A. the rule
    r := pg_temp.submit(int1, a_empty);
    t_name := t_name || text 'A1 empty campus: the submit stops with CAMPUS_REQUIRED';
    t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'CAMPUS_REQUIRED');
    t_name := t_name || text 'A2 ...and nothing is saved'; t_det := t_det || pg_temp.submitted(a_empty)::text; t_pass := t_pass || (not pg_temp.submitted(a_empty));
    r := pg_temp.submit(int1, a_nopref);
    t_name := t_name || text 'A3 "No preference" counts as no campus'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'CAMPUS_REQUIRED');
    r := pg_temp.submit(int1, a_old);
    t_name := t_name || text 'A4 an older campus text ("Gurugram (Sushant University)") is accepted'; t_det := t_det || left(r::text, 140);
    t_pass := t_pass || (not r ? 'sqlstate' and pg_temp.submitted(a_old));
    r := pg_temp.submit(adm, a_empty);
    t_name := t_name || text 'A5 the rule applies to an admin too'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'CAMPUS_REQUIRED');

    -- B. filling the campus
    r := pg_temp.set_campus(int2, a_fill, 'pune');
    t_name := t_name || text 'B1 an interviewer not assigned to the student cannot fill it'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.set_campus(stu, a_fill, 'pune');
    t_name := t_name || text 'B2 the student cannot use it'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_set_student_campus', jsonb_build_object('application_id', a_fill, 'campus', 'pune')), 'anon');
    t_name := t_name || text 'B3 not callable without login'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.set_campus(int1, a_fill, 'delhi');
    t_name := t_name || text 'B4 only pune or gurugram'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r->>'message' like 'BAD_VALUE%');
    r := pg_temp.call_as(int1, pg_temp.rpc('vsat_set_student_campus', jsonb_build_object('application_id', a_fill, 'campus', 'pune', 'note', 'x')));
    t_name := t_name || text 'B5 unknown request keys are refused'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (r ? 'sqlstate');
    t_name := t_name || text 'B6 ...and after all those refusals the campus is still empty'; s := pg_temp.campus(a_fill); t_det := t_det || s; t_pass := t_pass || (s = '');
    r := pg_temp.set_campus(int1, a_fill, 'Pune');
    t_name := t_name || text 'B7 the assigned interviewer fills it: the dashboard''s exact Pune value'; s := pg_temp.campus(a_fill); t_det := t_det || (left(r::text, 80) || ' | ' || s);
    t_pass := t_pass || (not r ? 'sqlstate' and s = 'Ajeenkya DY Patil University — Pune');
    r := pg_temp.submit(int1, a_fill);
    t_name := t_name || text 'B8 then the submit goes through'; t_det := t_det || left(r::text, 140); t_pass := t_pass || (not r ? 'sqlstate' and pg_temp.submitted(a_fill));
    r := pg_temp.set_campus(int1, a_fill, 'gurugram');
    t_name := t_name || text 'B9 a campus already set is never overwritten'; s := pg_temp.campus(a_fill); t_det := t_det || (left(r::text, 80) || ' | ' || s);
    t_pass := t_pass || (r->>'message' = 'CAMPUS_ALREADY_SET' and s = 'Ajeenkya DY Patil University — Pune');
    r := pg_temp.set_campus(int1, a_old, 'pune');
    t_name := t_name || text 'B10 ...including a student''s own older value'; s := pg_temp.campus(a_old); t_det := t_det || (left(r::text, 80) || ' | ' || s);
    t_pass := t_pass || (r->>'message' = 'CAMPUS_ALREADY_SET' and s = 'Gurugram (Sushant University)');
    r := pg_temp.set_campus(adm, a_admin, 'gurugram');
    t_name := t_name || text 'B11 an admin fills a "No preference" campus'; s := pg_temp.campus(a_admin); t_det := t_det || s;
    t_pass := t_pass || (not r ? 'sqlstate' and s = 'Sushant University — Gurugram');

    -- C. what the rule leaves alone
    r := pg_temp.submit(int1, a_done);
    update public.application_manager set campus_applied = null where application_id = a_done;
    begin
      update public.interview_assignments set attendance = 'done' where application_id = a_done;
      update public.interview_assignments set submitted_at = submitted_at where application_id = a_done;
      s := 'ok';
    exception when others then s := sqlerrm; end;
    t_name := t_name || text 'C1 an interview already submitted can still be updated after the campus is emptied'; t_det := t_det || (left(r::text, 60) || ' | ' || s);
    t_pass := t_pass || (not r ? 'sqlstate' and s = 'ok');

    -- D. security shape
    select string_agg(p.proname || ':' || has_function_privilege('anon', p.oid, 'execute')::text || '/' || has_function_privilege('authenticated', p.oid, 'execute')::text
                      || '/' || p.prosecdef::text || '/' || coalesce(array_to_string(p.proconfig, ','), '-'), ' ; ' order by p.proname) into s
      from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('vsat__iv_campus_required', 'vsat_set_student_campus');
    t_name := t_name || text 'D1 trigger function closed to browsers; fill function: no anon, signed-in yes; both definer + empty search_path';
    t_det := t_det || s;
    t_pass := t_pass || (s = 'vsat__iv_campus_required:false/false/true/search_path="" ; vsat_set_student_campus:false/true/true/search_path=""');
    select count(*) into n from pg_trigger where tgname = 'trg_vsat_iv_campus_required' and tgrelid = 'public.interview_assignments'::regclass and tgenabled = 'O';
    t_name := t_name || text 'D2 the trigger is on interview_assignments and enabled'; t_det := t_det || n::text; t_pass := t_pass || (n = 1);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, left(detail, 160) as detail from pg_temp.run_vsat_interview_campus_required_tests();
