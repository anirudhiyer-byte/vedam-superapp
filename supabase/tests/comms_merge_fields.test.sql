-- Personal fields in Send Communication — tests for migration 0202 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- A. Who may call it (admin only; signed in). B. Bad input is refused.
-- C. With application_id: values from that application (name tidied, VSAT, IST date, VPS, campus).
-- D. VPS: a staff override wins over the calculated one; no result → null.
-- E. application_id + an email that is not the student's → "mismatch", nothing filled.
-- F. Email only: one application (registered or login email) → filled; two → "ambiguous"; none → profile name only.
-- G. Interview time / link: the current, not-cancelled booking. H. Grants.
--
-- Nothing is left behind: all test data is created inside a block that is rolled back with a private error code at
-- the end. Fake data only (@example.invalid, ZZTEST).

create or replace function pg_temp.mk_user(p_email text, p_name text default null)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, coalesce(p_name, 'ZZTEST ' || split_part(p_email, '@', 1)))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.mk_app(p_id text, p_lead uuid, p_reg_email text, p_name text, p_date uuid, p_pct numeric, p_campus text)
returns text language plpgsql as $$
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage) values (p_lead, p_name, p_reg_email, 'applicant_paid')
  on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id,
    exam_percentile, exam_obtained_marks, exam_max_marks, vps_score)
  values (p_id, p_lead, p_id, p_name, p_reg_email, p_campus, p_date, p_pct, p_pct * 2, 200, null);
  perform public.vsat__move(p_id, 'exam_taken', 'active', 'zz test', 'system', null, null);
  return p_id;
end $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', case when p_uid is null then '' else json_build_object('sub', p_uid, 'role', 'authenticated')::text end, true);
  set local role authenticated;
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.mf(p jsonb)
returns text language sql as $$ select format('select public.comms_merge_fields(%L::jsonb)', p::text) $$;

create or replace function pg_temp.run_comms_merge_fields_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  curve jsonb := '[{"percentile":0,"vps":0},{"percentile":65,"vps":7.4},{"percentile":100,"vps":9.8}]';
  adm uuid; plain uuid; u1 uuid; u2 uuid; u3 uuid; u4 uuid; u5 uuid; d uuid; r jsonb; v jsonb; s text;
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zztest-mf-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    plain := pg_temp.mk_user('zztest-mf-plain@example.invalid');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, vps_anchors)
    values ('ZZTEST VSAT-MF', 'zz-mf-1', date '2026-12-03', timestamptz '2026-12-03 15:00:00+05:30', timestamptz '2026-12-03 17:00:00+05:30', curve)
    returning id into d;
    u1 := pg_temp.mk_user('zzt-mf-1@example.invalid');
    perform pg_temp.mk_app('ZZT-MF-1', u1, 'ZZT-MF-1@Example.invalid ', '  riya   SHARMA ', d, 65, 'Ajeenkya DY Patil University — Pune');
    u2 := pg_temp.mk_user('zzt-mf-2-login@example.invalid');
    perform pg_temp.mk_app('ZZT-MF-2', u2, 'zzt-mf-2-other@example.invalid', 'dev patel', d, 100, null);
    u3 := pg_temp.mk_user('zzt-mf-3@example.invalid');
    perform pg_temp.mk_app('ZZT-MF-3A', u3, 'zzt-mf-dup@example.invalid', 'Dup One', d, null, null);
    u4 := pg_temp.mk_user('zzt-mf-4@example.invalid');
    perform pg_temp.mk_app('ZZT-MF-3B', u4, 'zzt-mf-dup@example.invalid', 'Dup Two', d, null, null);
    u5 := pg_temp.mk_user('zzt-mf-noapp@example.invalid', 'meera   iyer');

    -- ════ A. who may call it ════
    r := pg_temp.call_as(null, pg_temp.mf('{"recipients":[{"email":"zzt-mf-1@example.invalid"}]}'));
    t_name := t_name || text 'A not signed in → NOT_SIGNED_IN'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'NOT_SIGNED_IN');
    r := pg_temp.call_as(plain, pg_temp.mf('{"recipients":[{"email":"zzt-mf-1@example.invalid"}]}'));
    t_name := t_name || text 'A a signed-in non-admin → FORBIDDEN'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');

    -- ════ B. bad input ════
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[{"email":"a@example.invalid","name":"Hacker"}]}'));
    t_name := t_name || text 'B an extra key on a recipient (e.g. a typed name) is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: name');
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[],"x":1}'));
    t_name := t_name || text 'B an extra top-level key is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: x');
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[]}'));
    t_name := t_name || text 'B no recipients → BAD_VALUE'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: recipients');
    r := pg_temp.call_as(adm, pg_temp.mf(jsonb_build_object('recipients', (select jsonb_agg(jsonb_build_object('email', 'u' || g || '@example.invalid')) from generate_series(1, 41) g))));
    t_name := t_name || text 'B 41 recipients → BAD_VALUE (max 40)'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: recipients');
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[{"email":"not-an-email"}]}'));
    t_name := t_name || text 'B an email without @ → BAD_VALUE'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: email');

    -- ════ C. with application_id ════
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[{"email":"zzt-mf-1@example.invalid","application_id":"ZZT-MF-1"}]}'));
    v := r->0->'values';
    t_name := t_name || text 'C app id + its email: name tidied (Riya Sharma), first name, id, VSAT, IST date, VPS 7.40 (pct 65), campus; no interview';
    t_det := t_det || r::text;
    t_pass := t_pass || (r->0->>'match' = 'application' and v->>'name' = 'Riya Sharma' and v->>'first_name' = 'Riya'
                         and v->>'application_id' = 'ZZT-MF-1' and v->>'vsat_name' = 'ZZTEST VSAT-MF'
                         and v->>'exam_date' = 'Thu, 3 Dec 2026, 3:00 pm' and v->>'vps' = '7.40'
                         and v->>'campus' = 'Ajeenkya DY Patil University — Pune'
                         and v->'interview_time' = 'null'::jsonb and v->'interview_link' = 'null'::jsonb
                         and r->0->>'email' = 'zzt-mf-1@example.invalid');
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[{"email":"ZZT-MF-2-LOGIN@example.invalid","application_id":"ZZT-MF-2"}]}'));
    t_name := t_name || text 'C the login email (not the registered one) also matches; pct 100 → VPS 9.80; no campus → null';
    t_det := t_det || r::text;
    t_pass := t_pass || (r->0->>'match' = 'application' and r->0->'values'->>'vps' = '9.80' and r->0->'values'->>'name' = 'Dev Patel'
                         and r->0->'values'->'campus' = 'null'::jsonb);

    -- ════ D. VPS ════
    insert into public.vsat_overrides (application_id, field, value, reason, set_by) values ('ZZT-MF-1', 'vps', '8.5'::jsonb, 'zz override', adm);
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[{"email":"zzt-mf-1@example.invalid","application_id":"ZZT-MF-1"}]}'));
    t_name := t_name || text 'D a staff VPS override wins (8.50)'; t_det := t_det || (r->0->'values'->>'vps');
    t_pass := t_pass || (r->0->'values'->>'vps' = '8.50');
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[{"email":"zzt-mf-3@example.invalid","application_id":"ZZT-MF-3A"}]}'));
    t_name := t_name || text 'D no exam result → VPS null (the app then skips that student)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->0->>'match' = 'application' and r->0->'values'->'vps' = 'null'::jsonb);

    -- ════ E. mismatch ════
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[{"email":"zzt-mf-2-login@example.invalid","application_id":"ZZT-MF-1"}]}'));
    t_name := t_name || text 'E someone else''s application id with this email → mismatch, nothing filled'; t_det := t_det || r::text;
    t_pass := t_pass || (r->0->>'match' = 'mismatch' and r->0->'application_id' = 'null'::jsonb
                         and not exists (select 1 from jsonb_each(r->0->'values') e where e.value <> 'null'::jsonb));

    -- ════ F. email only ════
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[{"email":"zzt-mf-1@example.invalid"},{"email":"zzt-mf-dup@example.invalid"},{"email":"zzt-mf-noapp@example.invalid"},{"email":"zzt-mf-nobody@example.invalid"}]}'));
    t_name := t_name || text 'F email only: one app → filled; two apps → ambiguous (nothing); no app → profile name only; unknown → nothing';
    t_det := t_det || r::text;
    t_pass := t_pass || (jsonb_array_length(r) = 4
                         and r->0->>'match' = 'application' and r->0->>'application_id' = 'ZZT-MF-1'
                         and r->1->>'match' = 'ambiguous' and r->1->'values'->'name' = 'null'::jsonb
                         and r->2->>'match' = 'none' and r->2->'values'->>'name' = 'Meera Iyer' and r->2->'values'->>'first_name' = 'Meera'
                         and r->2->'values'->'vps' = 'null'::jsonb
                         and r->3->>'match' = 'none' and r->3->'values'->'name' = 'null'::jsonb);

    -- ════ G. interview ════
    insert into public.interview_assignments (application_id, attempt_no, interviewer_id, slot_datetime, meet_link, cancelled_at) values
      ('ZZT-MF-1', 1, adm, timestamptz '2026-12-08 11:00:00+05:30', 'https://meet.google.com/zzt-mfa-one', null),
      ('ZZT-MF-2', 1, adm, timestamptz '2026-12-09 11:00:00+05:30', 'https://meet.google.com/zzt-mfa-gone', now());
    r := pg_temp.call_as(adm, pg_temp.mf('{"recipients":[{"email":"zzt-mf-1@example.invalid","application_id":"ZZT-MF-1"},{"email":"zzt-mf-2-login@example.invalid","application_id":"ZZT-MF-2"}]}'));
    t_name := t_name || text 'G the booking: Tue, 8 Dec 2026, 11:00 am + its link; a cancelled booking gives nothing';
    t_det := t_det || ((r->0->'values')::text || ' / ' || (r->1->'values')::text);
    t_pass := t_pass || (r->0->'values'->>'interview_time' = 'Tue, 8 Dec 2026, 11:00 am'
                         and r->0->'values'->>'interview_link' = 'https://meet.google.com/zzt-mfa-one'
                         and r->1->'values'->'interview_time' = 'null'::jsonb and r->1->'values'->'interview_link' = 'null'::jsonb);

    -- ════ H. grants ════
    select string_agg(format('%s auth=%s anon=%s pub=%s definer=%s cfg=%s', p.proname,
             has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('anon', p.oid, 'execute'),
             has_function_privilege('public', p.oid, 'execute'), p.prosecdef, p.proconfig), '; ') into s
      from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace where ns.nspname = 'public' and p.proname = 'comms_merge_fields';
    t_name := t_name || text 'H authenticated only (not anon / public), security definer, empty search_path, read-only (stable)';
    t_det := t_det || coalesce(s, 'missing');
    t_pass := t_pass || exists (select 1 from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
                                where ns.nspname = 'public' and p.proname = 'comms_merge_fields'
                                  and has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
                                  and p.prosecdef and p.proconfig = array['search_path=""'] and p.provolatile = 's');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x2.n, x2.p, x2.d from unnest(t_name, t_pass, t_det) as x2(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_comms_merge_fields_tests();
