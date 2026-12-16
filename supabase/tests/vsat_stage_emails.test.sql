-- VSAT stage-wise student emails — tests for migration 0252 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- A. the four new steps (Gurugram offer, VSAT cleared, VSAT not cleared, PI not cleared): OFF, test mode, email only
-- B. the wording of every changed email (the admissions team's doc, 16 Dec 2026) and its placeholders
-- C. the backup of the old wording (what the rollback restores) is private
-- D. the queue: getting to VSAT cleared / VSAT not cleared / PI not cleared queues one email, once
-- E. the claim hands out a job with the student's score; a student who moved on is skipped
-- F. done: sent stays sent, a failed scorecard (no score) is retried · G. access.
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

-- a student who has taken the VSAT; p_score = the stored VSAT Performance Score (null = none yet)
create or replace function pg_temp.mk_app(p_id text, p_date uuid, p_score numeric)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage) values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid')
  on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id,
    exam_percentile, exam_obtained_marks, exam_max_marks, vps_score)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune', p_date, 80, 40, 50, p_score);
  update public.application_manager set exam_given = true where application_id = p_id;
  return p_id;
end $$;

create or replace function pg_temp.mv(p_id text, p_stage text, p_status text default 'active')
returns void language sql as $$ select public.vsat__move(p_id, p_stage, p_status, 'zz test', 'system', null, null) $$;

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

-- one queued job of a student, by stage (null = none)
create or replace function pg_temp.job(p_app text, p_stage text)
returns public.vsat_stage_notices language sql as $$
  select sn from public.vsat_stage_notices sn where sn.application_id = p_app and sn.stage = p_stage
$$;

create or replace function pg_temp.run_vsat_stage_emails_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; d uuid; a1 text; a2 text; a3 text; a4 text; a5 text; a6 text; r jsonb; r2 jsonb; s text; n int; e jsonb;
  v_meeting text[] := array['name', 'student_name', 'interviewer_name', 'application_no', 'date', 'time', 'old_date', 'old_time', 'meet_link', 'join_link', 'meeting_place', 'dashboard_link', 'panel_link'];
  v_offer text[] := array['name', 'student_name', 'application_no', 'campus', 'scholarship', 'amount', 'deadline_date', 'deadline_time', 'dashboard_link', 'offer_days'];
  v_stage text[] := array['name', 'application_no', 'dashboard_link', 'offline_dates', 'score'];
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    -- ════ A. the new steps ════
    t_name := t_name || text 'A the four new steps exist: OFF, in test mode, email only, with a subject and body, next to their stage';
    select string_agg(step_key || '=' || enabled || '/' || test_mode || '/' || email_enabled || '/' || wa_enabled || '/' || (email_subject <> '' and email_body <> '') || '/' || sort,
                      ',' order by step_key) into s
      from public.vsat_comm_steps where step_key in ('offer_released_gurugram', 'vsat_cleared', 'vsat_not_cleared', 'pi_not_cleared');
    t_det := t_det || coalesce(s, '∅');
    t_pass := t_pass || coalesce(s = 'offer_released_gurugram=false/true/true/false/true/20,pi_not_cleared=false/true/true/false/true/17,vsat_cleared=false/true/true/false/true/4,vsat_not_cleared=false/true/true/false/true/4', false);

    t_name := t_name || text 'A a step name nobody knows is still refused';
    begin
      insert into public.vsat_comm_steps (step_key, title) values ('zz_unknown_step', 'zz');
      s := 'accepted';
    exception when check_violation then s := 'refused';
    end;
    t_det := t_det || s; t_pass := t_pass || (s = 'refused');

    t_name := t_name || text 'A the Pune offer step says so in its title; both offer emails share the subject';
    select string_agg(title || ' | ' || email_subject, ' ~ ' order by step_key) into s from public.vsat_comm_steps where step_key in ('offer_released', 'offer_released_gurugram');
    t_det := t_det || coalesce(s, '∅');
    t_pass := t_pass || coalesce((select count(distinct email_subject) = 1 and bool_and(email_subject <> '') from public.vsat_comm_steps where step_key in ('offer_released', 'offer_released_gurugram'))
                                 and (select title from public.vsat_comm_steps where step_key = 'offer_released') = 'Offer released → student (Pune)'
                                 and (select title from public.vsat_comm_steps where step_key = 'offer_released_gurugram') = 'Offer released → student (Gurugram)', false);

    -- ════ B. the wording ════
    select email_body into s from public.vsat_comm_steps where step_key = 'interview_invite';
    t_name := t_name || text 'B PI invite: cleared VSAT, Link / Date / Time / Mode: Online, what to expect, confirm attendance';
    t_det := t_det || md5(coalesce(s, ''));
    t_pass := t_pass || coalesce(s like '<p>Hey {{name}},</p><p>We are thrilled to inform you that you have successfully cleared the Vedam Scholastic Aptitude Test (VSAT)!%'
      and s like '%<b>Link:</b> <a href="{{join_link}}">{{join_link}}</a>%' and s like '%<b>Date:</b> {{date}}%' and s like '%<b>Time:</b> {{time}}%' and s like '%<b>Mode:</b> Online%'
      and s like '%<b>What to Expect in the PI Round:</b>%' and s like '%Please confirm your attendance for the PI by acknowledging this email.%'
      and s like '%We look forward to seeing you in the Personal Interview Round.</p>', false);

    select email_body into s from public.vsat_comm_steps where step_key = 'pi_cleared';
    t_name := t_name || text 'B PI cleared: "PI Status: Selected"; it no longer asks for Online / Offline (owner''s choice, 16 Dec 2026)';
    t_det := t_det || left(coalesce(s, 'none'), 90);
    t_pass := t_pass || coalesce(s like '<p>Hey {{name}},</p><p>Please find below your PI selection status:</p><p><b>PI Status: Selected</b></p>%'
      and s like '%will share further details regarding the counselling and admission process separately.%'
      and s not like '%Online or Offline%' and s not like '%{{offline_dates}}%', false);

    select email_body into s from public.vsat_comm_steps where step_key = 'counselling_invite';
    t_name := t_name || text 'B counselling invite: online session with parents, Date / Time / Meeting Link, the campuses link';
    t_det := t_det || left(coalesce(s, 'none'), 90);
    t_pass := t_pass || coalesce(s like '<p>Dear {{name}},</p><p>Congratulations on successfully clearing your personal interview round at the Vedam School of Technology!%'
      and s like '%exclusive formal counselling session (online) with our esteemed panelists.%'
      and s like '%<b>Date:</b> {{date}}%' and s like '%<b>Time:</b> {{time}}%' and s like '%<b>Meeting Link:</b> <a href="{{join_link}}">{{join_link}}</a>%'
      and s like '%mandatory to attend the session along with your parents/guardians.%' and s like '%https://tinyurl.com/2t855wva%', false);

    t_name := t_name || text 'B offer emails: three fee parts, pay button ‘Pay Seat Blocking Fee’, {{amount}} and {{offer_days}}, each campus has its own links';
    select string_agg(step_key, ',' order by step_key) into s from public.vsat_comm_steps
     where step_key in ('offer_released', 'offer_released_gurugram')
       and (email_body not like '<p>Dear {{student_name}},</p><p>Congratulations on successfully completing your counseling session at Vedam School of Technology!%'
         or email_body not like '%the <b>Seat Blocking Fee</b> and the <b>Upskilling Fee</b>, charged by Vedam, and the <b>Tuition Fee</b>, charged by the University.%'
         or email_body not like '%you will see a ‘Pay Seat Blocking Fee’ button.%' or email_body like '%Book your Seat%' or email_body like '%Enroll · pay%'
         or email_body not like '%A payment of INR {{amount}} is required%' or email_body not like '%<b>{{offer_days}} days</b>%' or email_body not like '%<b>{{offer_days}}-day%'
         or email_body not like '%<a href="{{dashboard_link}}">{{dashboard_link}}</a>%' or email_body not like '%https://shorturl.at/pLJIn%'
         or email_body not like '%We look forward to welcoming you to the Vedam family!</p>'
         or (step_key = 'offer_released' and (email_body not like '%https://bit.ly/4dzLkCG%' or email_body like '%4uSipR0%' or email_body like '%43jnJBf%' or email_body like '%youtu.be%'))
         or (step_key = 'offer_released_gurugram' and (email_body not like '%Gurugram Campus Walk Through - <a href="https://bit.ly/4uSipR0">%' or email_body not like '%https://bit.ly/43jnJBf%'
               or email_body not like '%<a href="https://youtu.be/eIJ2w6i4bC0?si=otygcRplxMkMfNJx">Click here to watch</a>%' or email_body like '%4dzLkCG%')));
    t_det := t_det || coalesce('wrong: ' || s, 'ok'); t_pass := t_pass || (s is null);

    t_name := t_name || text 'B the two offer reminders name the same button, no longer ‘Enroll · pay’';
    select string_agg(step_key, ',' order by step_key) into s from public.vsat_comm_steps
     where step_key in ('offer_reminder_1', 'offer_reminder_2') and (email_body like '%Enroll · pay%' or email_body not like '%‘Pay Seat Blocking Fee’%');
    t_det := t_det || coalesce('wrong: ' || s, 'ok'); t_pass := t_pass || (s is null);

    t_name := t_name || text 'B scorecards: the score out of 10.0, then selected / not selected; PI not cleared: "PI Status: Not Selected"';
    select string_agg(step_key, ',' order by step_key) into s from public.vsat_comm_steps
     where (step_key in ('vsat_cleared', 'vsat_not_cleared')
            and email_body not like '<p>Hey {{name}},</p><p>Please find below your VSAT 2026 score:</p><p><b>VSAT Performance Score: {{score}}/10.0</b></p><p>NOTE: This is your VSAT scorecard. Your selection status is shared below.</p>%')
        or (step_key = 'vsat_cleared' and email_body not like '%<p>Congratulations! You have been selected for Vedam School of Technology.</p>%')
        or (step_key = 'vsat_not_cleared' and (email_body not like '%<p><b>Regarding Your VSAT Result</b></p><p>We regret to inform you that you have not been selected for Vedam School of Technology in this round.</p>%'
                                                or email_body not like '%calculated on a relative basis.%' or email_body like '%Congratulations%'))
        or (step_key = 'pi_not_cleared' and (email_body not like '<p>Hey {{name}},</p><p>Please find below your PI selection status:</p><p><b>PI Status: Not Selected</b></p>%'
                                              or email_body not like '%wish you all the best for your future endeavours.</p>' or email_body like '%Congratulations%'));
    t_det := t_det || coalesce('wrong: ' || s, 'ok'); t_pass := t_pass || (s is null);

    t_name := t_name || text 'B every placeholder in the changed emails is one its job fills (a typo would print an empty gap)';
    select string_agg(distinct x.step_key || ':' || x.ph, ',') into s
      from (select st.step_key, m[1] as ph
              from public.vsat_comm_steps st, regexp_matches(st.email_subject || ' ' || st.email_body, '\{\{([^}]*)\}\}', 'g') m
             where st.step_key in ('interview_invite', 'counselling_invite', 'offer_released', 'offer_released_gurugram', 'offer_reminder_1', 'offer_reminder_2',
                                   'pi_cleared', 'pi_not_cleared', 'vsat_cleared', 'vsat_not_cleared')) x
     where (x.step_key in ('interview_invite', 'counselling_invite') and x.ph <> all(v_meeting))
        or (x.step_key like 'offer_%' and x.ph <> all(v_offer))
        or (x.step_key in ('pi_cleared', 'pi_not_cleared', 'vsat_cleared', 'vsat_not_cleared') and x.ph <> all(v_stage));
    t_det := t_det || coalesce('unknown: ' || s, 'ok'); t_pass := t_pass || (s is null);

    t_name := t_name || text 'B the emails the doc does not cover are untouched (moved / cancelled, the counsellor''s and interviewer''s, lapsed)';
    select count(*) into n from public.vsat_comm_steps where updated_by in ('migration 0252')
       and step_key not in ('interview_invite', 'pi_cleared', 'counselling_invite', 'offer_released', 'offer_reminder_1', 'offer_reminder_2',
                            'offer_released_gurugram', 'vsat_cleared', 'vsat_not_cleared', 'pi_not_cleared');
    t_det := t_det || (n::text || ' others touched'); t_pass := t_pass || (n = 0);

    -- ════ C. the backup ════
    t_name := t_name || text 'C the old wording of the six changed steps is kept for the rollback';
    select string_agg(step_key, ',' order by step_key) into s from public.vsat_comm_steps_backup_0252 where email_body <> '' and title <> '';
    t_det := t_det || coalesce(s, '∅');
    t_pass := t_pass || coalesce(s = 'counselling_invite,interview_invite,offer_released,offer_reminder_1,offer_reminder_2,pi_cleared', false);
    t_name := t_name || text 'C the backup is not the new wording (it was saved before the change)';
    select count(*) into n from public.vsat_comm_steps_backup_0252 b join public.vsat_comm_steps st using (step_key) where b.email_body = st.email_body;
    t_det := t_det || (n::text || ' equal'); t_pass := t_pass || (n = 0);
    t_name := t_name || text 'C the backup table: row security on, no policies, nothing for browsers';
    select format('rls=%s policies=%s anon=%s auth=%s', c.relrowsecurity, (select count(*) from pg_policy p where p.polrelid = c.oid),
                  has_table_privilege('anon', c.oid, 'select'), has_table_privilege('authenticated', c.oid, 'select, insert, update, delete'))
      into s from pg_class c where c.oid = 'public.vsat_comm_steps_backup_0252'::regclass;
    t_det := t_det || s; t_pass := t_pass || (s = 'rls=t policies=0 anon=f auth=f');  -- format() prints booleans as t / f

    -- ════ D. the queue ════
    adm := pg_temp.mk_user('zztest-se-adm@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (adm, 'admissions', null);
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
    values ('ZZTEST SE VSAT', 'zz-se', current_date, now(), now() + interval '2 hours') returning id into d;
    a1 := pg_temp.mk_app('ZZT-SE-1', d, 6.6);    -- VSAT cleared
    a2 := pg_temp.mk_app('ZZT-SE-2', d, 2.05);   -- VSAT not cleared
    a3 := pg_temp.mk_app('ZZT-SE-3', d, 8.7);    -- VSAT cleared, then PI not cleared
    a4 := pg_temp.mk_app('ZZT-SE-4', d, 7);      -- on hold first
    a5 := pg_temp.mk_app('ZZT-SE-5', d, 5);      -- a stage with no email
    a6 := pg_temp.mk_app('ZZT-SE-6', d, null::numeric);   -- VSAT cleared, no score stored

    perform pg_temp.mv(a1, 'exam_taken'); perform pg_temp.mv(a1, 'vsat_cleared');
    t_name := t_name || text 'D getting to VSAT cleared (active) queues one scorecard email';
    select count(*) into n from public.vsat_stage_notices sn where sn.application_id = a1 and sn.stage = 'vsat_cleared' and sn.notify_status = 'pending';
    t_det := t_det || n::text; t_pass := t_pass || (n = 1);
    perform pg_temp.mv(a1, 'interview_scheduled'); perform pg_temp.mv(a1, 'vsat_cleared');
    t_name := t_name || text 'D moving away and back does not queue a second one';
    select count(*) into n from public.vsat_stage_notices sn where sn.application_id = a1;
    t_det := t_det || n::text; t_pass := t_pass || (n = 1);

    perform pg_temp.mv(a2, 'exam_taken'); perform pg_temp.mv(a2, 'vsat_not_cleared');
    t_name := t_name || text 'D getting to VSAT not cleared queues its own email (and no "cleared" one)';
    select string_agg(sn.stage || '/' || sn.notify_status, ',' order by sn.stage) into s from public.vsat_stage_notices sn where sn.application_id = a2;
    t_det := t_det || coalesce(s, 'none'); t_pass := t_pass || coalesce(s = 'vsat_not_cleared/pending', false);

    perform pg_temp.mv(a3, 'vsat_cleared'); perform pg_temp.mv(a3, 'interview_scheduled'); perform pg_temp.mv(a3, 'interviewed'); perform pg_temp.mv(a3, 'pi_not_cleared');
    t_name := t_name || text 'D PI not cleared queues its email; the student''s earlier VSAT cleared job is its own row';
    select string_agg(sn.stage, ',' order by sn.stage) into s from public.vsat_stage_notices sn where sn.application_id = a3;
    t_det := t_det || coalesce(s, 'none'); t_pass := t_pass || coalesce(s = 'pi_not_cleared,vsat_cleared', false);

    perform pg_temp.mv(a4, 'vsat_cleared', 'on_hold');
    select count(*) into n from public.vsat_stage_notices sn where sn.application_id = a4;
    perform pg_temp.mv(a4, 'vsat_cleared', 'active');
    t_name := t_name || text 'D on hold queues nothing; made active it does';
    t_det := t_det || format('hold=%s active=%s', n, (select count(*) from public.vsat_stage_notices sn where sn.application_id = a4));
    t_pass := t_pass || (n = 0 and (select count(*) from public.vsat_stage_notices sn where sn.application_id = a4) = 1);

    perform pg_temp.mv(a5, 'exam_taken'); perform pg_temp.mv(a5, 'vsat_not_appeared');
    t_name := t_name || text 'D stages with no email (exam taken, VSAT not appeared) queue nothing';
    select count(*) into n from public.vsat_stage_notices sn where sn.application_id = a5;
    t_det := t_det || n::text; t_pass := t_pass || (n = 0);

    t_name := t_name || text 'D the queue takes the four email stages only';
    begin
      insert into public.vsat_stage_notices (application_id, attempt_no, stage) values (a5, 1, 'counselled');
      s := 'accepted';
    exception when check_violation then s := 'refused';
    end;
    t_det := t_det || s; t_pass := t_pass || (s = 'refused');

    -- ════ E. the claim ════
    perform pg_temp.mv(a6, 'vsat_cleared');
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_stage_notices_claim', jsonb_build_object('application_ids', jsonb_build_array(a1, a2, a3, a6))), 'service_role');
    t_name := t_name || text 'E claim: each current job once, with its stage, the student''s email and the stored score';
    select string_agg((x->'student'->>'application_no') || ':' || (x->>'stage') || ':' || coalesce(x->>'score', 'null') || ':' || (x->'student'->>'email'), ',' order by x->'student'->>'application_no')
      into s from jsonb_array_elements(case when jsonb_typeof(r) = 'array' then r else '[]'::jsonb end) x;
    t_det := t_det || coalesce(s, left(r::text, 200));
    t_pass := t_pass || coalesce(s = 'ZZT-SE-1:vsat_cleared:6.6:zzt-se-1@example.invalid,ZZT-SE-2:vsat_not_cleared:2.05:zzt-se-2@example.invalid,'
                                   || 'ZZT-SE-3:pi_not_cleared:8.7:zzt-se-3@example.invalid,ZZT-SE-6:vsat_cleared:null:zzt-se-6@example.invalid', false);
    t_name := t_name || text 'E a job of a student with no stored score carries score = null (the app then does not send the scorecard)';
    select x into e from jsonb_array_elements(case when jsonb_typeof(r) = 'array' then r else '[]'::jsonb end) x where x->'student'->>'application_no' = 'ZZT-SE-6';
    t_det := t_det || coalesce((e->'score')::text, 'no job'); t_pass := t_pass || coalesce(e ? 'score' and e->'score' = 'null'::jsonb, false);
    t_name := t_name || text 'E the job still carries what the PI-cleared email used (offline dates, campus)';
    select x into e from jsonb_array_elements(case when jsonb_typeof(r) = 'array' then r else '[]'::jsonb end) x where x->'student'->>'application_no' = 'ZZT-SE-1';
    t_det := t_det || left(coalesce(e::text, 'no job'), 160);
    t_pass := t_pass || coalesce(jsonb_typeof(e->'offline_dates') = 'array' and e->'student'->>'campus' = 'pune' and (e->>'attempts')::int = 1, false);
    t_name := t_name || text 'E the VSAT cleared job of the student who moved on to PI not cleared is skipped (no outdated email)';
    select notify_status || '/' || coalesce(notify_detail->>'why', '') into s from public.vsat_stage_notices where application_id = a3 and stage = 'vsat_cleared';
    t_det := t_det || coalesce(s, 'none'); t_pass := t_pass || coalesce(s = 'skipped/not_current', false);

    -- ════ F. done ════
    r2 := pg_temp.call_as(null, pg_temp.rpc('vsat_stage_notice_done', jsonb_build_object('id', (pg_temp.job(a1, 'vsat_cleared')).id, 'status', 'sent',
            'detail', jsonb_build_object('sent_to', jsonb_build_array('student'), 'test', true))), 'service_role');
    r2 := pg_temp.call_as(null, pg_temp.rpc('vsat_stage_notice_done', jsonb_build_object('id', (pg_temp.job(a6, 'vsat_cleared')).id, 'status', 'failed',
            'detail', jsonb_build_object('sent_to', '[]'::jsonb, 'test', true, 'why', 'no_score'))), 'service_role');
    t_name := t_name || text 'F sent stays sent; a scorecard that failed for no score goes back to the queue with its reason';
    s := (pg_temp.job(a1, 'vsat_cleared')).notify_status || ',' || (pg_temp.job(a6, 'vsat_cleared')).notify_status || '/' || coalesce((pg_temp.job(a6, 'vsat_cleared')).notify_detail->>'why', '');
    t_det := t_det || s; t_pass := t_pass || (s = 'sent,pending/no_score');
    update public.application_manager set vps_score = 9.1 where application_id = a6;
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_stage_notices_claim', jsonb_build_object('application_ids', jsonb_build_array(a1, a6))), 'service_role');
    t_name := t_name || text 'F the retry carries the score once it is stored; the sent one is never handed out again';
    t_det := t_det || left(r::text, 160);
    t_pass := t_pass || coalesce(jsonb_array_length(r) = 1 and r->0->'student'->>'application_no' = 'ZZT-SE-6' and (r->0->>'score')::numeric = 9.1 and (r->0->>'attempts')::int = 2, false);

    -- ════ G. access ════
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_stage_notices_claim', '{}'::jsonb));
    t_name := t_name || text 'G staff browsers cannot claim email jobs';
    t_det := t_det || coalesce(r->>'sqlstate', left(r::text, 80)); t_pass := t_pass || coalesce(r->>'sqlstate' = '42501', false);
    r := pg_temp.call_as(adm, 'select to_jsonb(count(*)) from public.vsat_comm_steps_backup_0252');
    t_name := t_name || text 'G staff browsers cannot read the backup table';
    t_det := t_det || coalesce(r->>'sqlstate', left(r::text, 80)); t_pass := t_pass || coalesce(r->>'sqlstate' = '42501', false);
    r := pg_temp.call_as(adm, format('select to_jsonb(count(*)) from public.vsat_stage_notices where application_id = %L', a1));
    t_name := t_name || text 'G staff browsers cannot read the queue';
    t_det := t_det || coalesce(r->>'sqlstate', left(r::text, 80)); t_pass := t_pass || coalesce(r->>'sqlstate' = '42501', false);
    t_name := t_name || text 'G the two changed functions: definer, empty search_path, server only (not anon, not signed-in users)';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('vsat_stage_notices_claim', 'vsat__on_stage_notice')
       and (not p.prosecdef or p.proconfig is distinct from array['search_path=""'] or has_function_privilege('anon', p.oid, 'execute')
            or has_function_privilege('authenticated', p.oid, 'execute') or not has_function_privilege('service_role', p.oid, 'execute'));
    t_det := t_det || coalesce(s, 'ok'); t_pass := t_pass || (s is null);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_vsat_stage_emails_tests();
