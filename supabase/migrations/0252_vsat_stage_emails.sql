-- 0252 · VSAT stage-wise student emails: the admissions team's wording (doc "Vedam Admissions – Student Messages by Stage",
-- 16 Dec 2026), followed word for word. Subjects are not in the doc: existing steps keep theirs.
--
--   Existing steps, new body:
--     interview_invite     doc 3 "PI Invite"            Link / Date / Time / Mode: Online + what to expect
--     pi_cleared           doc 4 "PI Cleared"           "PI Status: Selected" (no longer asks for Online / Offline: owner's choice)
--     counselling_invite   doc 6 "Counselling Invite"   Date / Time / Meeting Link (sent for online sessions only, 0186)
--     offer_released       doc 8 "Offer Letter – Pune"  now the Pune email (title says so)
--     offer_reminder_1/2   the button they name is now ‘Pay Seat Blocking Fee’ (the dashboard button, as in the offer letter)
--   New steps (OFF and in test mode, email only, like every step when it is added):
--     offer_released_gurugram   doc 7 "Offer Letter – Gurugram" (its own campus links); the offer job picks the step by campus
--     vsat_cleared              doc 1 "VSAT Selection"     scorecard + selected
--     vsat_not_cleared          doc 2 "VSAT Not Cleared"   scorecard + not selected
--     pi_not_cleared            doc 5 "PI Not Cleared"
--   The three new stage emails go through the stage-email queue that already sends "PI cleared" (0173):
--     vsat_stage_notices.stage   may now also be vsat_cleared / vsat_not_cleared / pi_not_cleared
--     vsat__on_stage_notice      (0173 body) queues one email per student, attempt and stage for the four stages
--     vsat_stage_notices_claim   (0184 body) + 'score': the stored VSAT Performance Score (the one the dashboard shows)
--
-- In the doc the button is ‘Book your Seat’; the owner chose one name everywhere: ‘Pay Seat Blocking Fee’.
-- "INR 50,000", "7 days" and the dashboard link stay placeholders ({{amount}}, {{offer_days}}, {{dashboard_link}}) as before,
-- so the email always matches the offer that was released.
-- The wording each changed step had before is kept in vsat_comm_steps_backup_0252 (even text edited in the Emails panel),
-- so the rollback puts back exactly what was there.
--
-- Rollback: supabase/rollback/0252_vsat_stage_emails_down.sql
-- Tests:    supabase/tests/vsat_stage_emails.test.sql

-- ── 1. keep what is there now ────────────────────────────────────────────────────────────────────────────────────────
create table if not exists public.vsat_comm_steps_backup_0252 (
  step_key      text primary key,
  title         text not null,
  email_subject text not null,
  email_body    text not null,
  saved_at      timestamptz not null default now()
);
alter table public.vsat_comm_steps_backup_0252 enable row level security;
revoke all on table public.vsat_comm_steps_backup_0252 from public, anon, authenticated;

insert into public.vsat_comm_steps_backup_0252 (step_key, title, email_subject, email_body)
select s.step_key, s.title, s.email_subject, s.email_body
  from public.vsat_comm_steps s
 where s.step_key in ('interview_invite', 'pi_cleared', 'counselling_invite', 'offer_released', 'offer_reminder_1', 'offer_reminder_2')
on conflict (step_key) do nothing;

-- ── 2. the new step names ────────────────────────────────────────────────────────────────────────────────────────────
alter table public.vsat_comm_steps drop constraint if exists vsat_comm_steps_step_key_check;
alter table public.vsat_comm_steps add constraint vsat_comm_steps_step_key_check check (step_key in (
  'first_half', 'application_started', 'payment_reminder_24h', 'payment_confirmed',
  'interview_invite', 'interview_rescheduled', 'interview_cancelled',
  'interviewer_invite', 'interviewer_rescheduled', 'interviewer_cancelled',
  'offer_released',
  'counselling_invite', 'counselling_rescheduled', 'counselling_cancelled',
  'counsellor_invite', 'counsellor_rescheduled', 'counsellor_cancelled',
  'offer_reminder', 'offer_lapsed',
  'pi_cleared',
  'offer_reminder_1', 'offer_reminder_2',
  'vsat_cleared', 'vsat_not_cleared', 'pi_not_cleared', 'offer_released_gurugram'));

-- ── 3. existing steps: the new wording ───────────────────────────────────────────────────────────────────────────────
update public.vsat_comm_steps set updated_at = now(), updated_by = 'migration 0252', email_body =
$h$<p>Hey {{name}},</p><p>We are thrilled to inform you that you have successfully cleared the Vedam Scholastic Aptitude Test (VSAT)! Your hard work and dedication have paid off, and you are now eligible for the next stage of the selection process – the Personal Interview (PI) Round.</p><p><b>Personal Interview (PI) Round Details:</b></p><ul><li><b>Link:</b> <a href="{{join_link}}">{{join_link}}</a></li><li><b>Date:</b> {{date}}</li><li><b>Time:</b> {{time}}</li><li><b>Mode:</b> Online</li></ul><p><b>Note:</b></p><ul><li>Laptop/Desktop with functioning Microphone, Camera and stable Internet connection is mandatory to attend the PI.</li><li>Keep your Class 10th and 12th marksheets readily available for reference.</li><li>Keep a pen and paper handy for any rough work.</li><li><b>Prepare for the Interview</b> – The PI round is a crucial part of the selection process where we assess your skills, knowledge, and suitability for the program.</li></ul><p><b>What to Expect in the PI Round:</b></p><ul><li><b>Communication Ability:</b> Clear articulation, creative thinking, and resilience.</li><li><b>Problem Solving &amp; Logical Thinking:</b> Numerical patterns, logical puzzles, and problem-solving.</li><li><b>Passion for Tech &amp; Innovation:</b> Interest in technology, personal projects, and AI discussions.</li><li><b>Achievements &amp; Extracurriculars:</b> Co-curricular and extracurricular achievements, leadership roles.</li><li><b>Why Vedam School of Technology?</b> Your motivation for choosing Vedam School of Technology and alignment with the VST's mission.</li></ul><p><b>IMPORTANT NOTE:</b> Please confirm your attendance for the PI by acknowledging this email.</p><p>If you have any questions or need assistance, feel free to reach out to us.</p><p>Once again, congratulations on your achievement! We look forward to seeing you in the Personal Interview Round.</p>$h$
 where step_key = 'interview_invite';

update public.vsat_comm_steps set updated_at = now(), updated_by = 'migration 0252', email_body =
$h$<p>Hey {{name}},</p><p>Please find below your PI selection status:</p><p><b>PI Status: Selected</b></p><p>Congratulations! You have been selected in the Personal Interview (PI) round for Vedam School of Technology.</p><p>Your performance in the interview has qualified you for the next stage of the admission process. Our admissions team will share further details regarding the counselling and admission process separately.</p><p>We look forward to welcoming you to Vedam School of Technology!</p>$h$
 where step_key = 'pi_cleared';

update public.vsat_comm_steps set updated_at = now(), updated_by = 'migration 0252', email_body =
$h$<p>Dear {{name}},</p><p>Congratulations on successfully clearing your personal interview round at the Vedam School of Technology! We are thrilled to invite you and your parents to an exclusive formal counselling session (online) with our esteemed panelists.</p><p>During this session, we will guide you on the exciting opportunities that await you at Vedam School of Technology, discuss your future prospects, and provide details about any scholarships you may have secured.</p><p><b>Meeting Details:</b></p><ul><li><b>Date:</b> {{date}}</li><li><b>Time:</b> {{time}}</li><li><b>Meeting Link:</b> <a href="{{join_link}}">{{join_link}}</a></li></ul><p>Please note that it is mandatory to attend the session along with your parents/guardians.</p><p>Please confirm your attendance for the counselling session by acknowledging this email.</p><p>If you have any questions or need assistance, feel free to reach out to us.</p><p>We look forward to your participation and can’t wait to welcome you into the world of innovation and excellence at Vedam!</p><p>Why are Vedam School of Technology campuses so special? - <a href="https://tinyurl.com/2t855wva">https://tinyurl.com/2t855wva</a></p>$h$
 where step_key = 'counselling_invite';

update public.vsat_comm_steps set updated_at = now(), updated_by = 'migration 0252', title = 'Offer released → student (Pune)', email_body =
$h$<p>Dear {{student_name}},</p><p>Congratulations on successfully completing your counseling session at Vedam School of Technology! We are thrilled to offer you admission to our institution, where innovation and excellence come to life.</p><p>The overall course fee consists of three components: the <b>Seat Blocking Fee</b> and the <b>Upskilling Fee</b>, charged by Vedam, and the <b>Tuition Fee</b>, charged by the University. Each component is governed by its respective policies.</p><p><b>Next Steps –</b></p><ul><li><b>Confirm Your Admission</b> – Please review, sign, and return the Acceptance letter at the earliest to confirm your spot.</li><li><b>Make Your Payment</b> – A payment of INR {{amount}} is required to secure your seat. We encourage you to complete this step at the earliest via your student dashboard- <a href="{{dashboard_link}}">{{dashboard_link}}</a><ul><li>Log on to your student dashboard and you will see a ‘Pay Seat Blocking Fee’ button.</li><li>Click on the button and you will be redirected to the payment page- where you can make the payment through UPI, Credit card, Debit card and online bank transfer.</li></ul></li><li>As part of the documentation verification process of the university you will be required to submit all the relevant documents- the details of which will be shared with you soon.</li></ul><p><b>Note:</b> This Acceptance letter, along with the accompanying scholarship benefits, remains valid for <b>{{offer_days}} days</b> from the date the letter is received. This opportunity is time-sensitive, failure to respond within the stipulated period will result in the forfeiture of both the scholarship and your admission to the school.</p><p><b>Re-Counseling Option:</b></p><p>If you have any new doubts or would like further clarification before confirming your admission, you have the option to request a re-counseling session. Please note that this option is available only within the <b>{{offer_days}}-day</b> validity window of this offer letter.</p><p>The seats are filling up quickly, and we wouldn’t want you to miss out on this incredible opportunity to be part of Vedam’s dynamic learning environment!</p><p>If you have any questions or need assistance, feel free to reach out.</p><ul><li>Campus Brochure - <a href="https://bit.ly/4dzLkCG">https://bit.ly/4dzLkCG</a></li><li>Inside Vedam’s Placement-Focused Learning System - <a href="https://shorturl.at/pLJIn">https://shorturl.at/pLJIn</a></li></ul><p>We look forward to welcoming you to the Vedam family!</p>$h$
 where step_key = 'offer_released';

-- the two reminders name the same dashboard button
update public.vsat_comm_steps
   set email_body = replace(email_body, '‘Enroll · pay’', '‘Pay Seat Blocking Fee’'), updated_at = now(), updated_by = 'migration 0252'
 where step_key in ('offer_reminder_1', 'offer_reminder_2') and email_body like '%‘Enroll · pay’%';

-- ── 4. the new steps ─────────────────────────────────────────────────────────────────────────────────────────────────
-- Places in the list: the two VSAT results after "Payment successful" (4), PI not cleared after PI cleared (17), the
-- Gurugram offer after the Pune offer (20). Steps that share a place are listed by step_key (the Emails panel sorts them).
insert into public.vsat_comm_steps (step_key, title, enabled, test_mode, email_enabled, email_subject, email_body, wa_enabled, sort, updated_by)
values
  ('vsat_cleared', 'VSAT cleared → student (scorecard)', false, true, true, 'Your VSAT scorecard and result',
   $h$<p>Hey {{name}},</p><p>Please find below your VSAT 2026 score:</p><p><b>VSAT Performance Score: {{score}}/10.0</b></p><p>NOTE: This is your VSAT scorecard. Your selection status is shared below.</p><p>Congratulations! You have been selected for Vedam School of Technology.</p><p>Your performance in the VSAT examination has qualified you for the next stage of the admission process. Our admissions team will share further details regarding the admission process separately.</p><p>We look forward to welcoming you to Vedam School of Technology!</p>$h$,
   false, 4, 'migration 0252'),
  ('vsat_not_cleared', 'VSAT not cleared → student (scorecard)', false, true, true, 'Your VSAT scorecard and result',
   $h$<p>Hey {{name}},</p><p>Please find below your VSAT 2026 score:</p><p><b>VSAT Performance Score: {{score}}/10.0</b></p><p>NOTE: This is your VSAT scorecard. Your selection status is shared below.</p><p><b>Regarding Your VSAT Result</b></p><p>We regret to inform you that you have not been selected for Vedam School of Technology in this round.</p><p>VSAT Performance Scores are calculated on a relative basis. Hence, candidates are evaluated against the performance of other students who appeared in the same round.</p><p>We appreciate your interest in Vedam School of Technology and thank you for participating in the examination. We wish you all the best for your future!</p>$h$,
   false, 4, 'migration 0252'),
  ('pi_not_cleared', 'PI not cleared → student', false, true, true, 'Your Vedam Personal Interview result',
   $h$<p>Hey {{name}},</p><p>Please find below your PI selection status:</p><p><b>PI Status: Not Selected</b></p><p>Thank you for appearing for the Personal Interview (PI) round at Vedam School of Technology.</p><p>After careful evaluation of your interview performance, we regret to inform you that you have not been selected for the next stage of the admission process.</p><p>We appreciate your interest in Vedam School of Technology and wish you all the best for your future endeavours.</p>$h$,
   false, 17, 'migration 0252'),
  ('offer_released_gurugram', 'Offer released → student (Gurugram)', false, true, true,
   coalesce((select s.email_subject from public.vsat_comm_steps s where s.step_key = 'offer_released'), 'Your admission offer from Vedam: {{scholarship}}% scholarship'),
   $h$<p>Dear {{student_name}},</p><p>Congratulations on successfully completing your counseling session at Vedam School of Technology! We are thrilled to offer you admission to our institution, where innovation and excellence come to life.</p><p>The overall course fee consists of three components: the <b>Seat Blocking Fee</b> and the <b>Upskilling Fee</b>, charged by Vedam, and the <b>Tuition Fee</b>, charged by the University. Each component is governed by its respective policies.</p><p><b>Next Steps –</b></p><ul><li><b>Confirm Your Admission</b> – Please review, sign, and return the Acceptance letter at the earliest to confirm your spot.</li><li><b>Make Your Payment</b> – A payment of INR {{amount}} is required to secure your seat. We encourage you to complete this step at the earliest via your student dashboard- <a href="{{dashboard_link}}">{{dashboard_link}}</a><ul><li>Log on to your student dashboard and you will see a ‘Pay Seat Blocking Fee’ button.</li><li>Click on the button and you will be redirected to the payment page- where you can make the payment through UPI, Credit card, Debit card and online bank transfer.</li></ul></li><li>As part of the documentation verification process of the university you will be required to submit all the relevant documents- the details of which will be shared with you soon.</li></ul><p><b>Note:</b> This Acceptance letter, along with the accompanying scholarship benefits, remains valid for <b>{{offer_days}} days</b> from the date the letter is received. This opportunity is time-sensitive, failure to respond within the stipulated period will result in the forfeiture of both the scholarship and your admission to the school.</p><p><b>Re-Counseling Option:</b></p><p>If you have any new doubts or would like further clarification before confirming your admission, you have the option to request a re-counseling session. Please note that this option is available only within the <b>{{offer_days}}-day validity</b> window of this offer letter.</p><p>The seats are filling up quickly, and we wouldn’t want you to miss out on this incredible opportunity to be part of Vedam’s dynamic learning environment!</p><p>If you have any questions or need assistance, feel free to reach out.</p><ul><li>Gurugram Campus Walk Through - <a href="https://bit.ly/4uSipR0">https://bit.ly/4uSipR0</a></li><li>Campus Brochure - <a href="https://bit.ly/43jnJBf">https://bit.ly/43jnJBf</a></li><li>Inside Vedam’s Placement-Focused Learning System - <a href="https://shorturl.at/pLJIn">https://shorturl.at/pLJIn</a></li><li>Sushant University Vice Chancellor - Prof Dr. Rakesh Ranjan. <a href="https://youtu.be/eIJ2w6i4bC0?si=otygcRplxMkMfNJx">Click here to watch</a></li></ul><p>We look forward to welcoming you to the Vedam family!</p>$h$,
   false, 20, 'migration 0252')
on conflict (step_key) do update
  set title = excluded.title, email_subject = excluded.email_subject, email_body = excluded.email_body, sort = excluded.sort,
      updated_at = now(), updated_by = excluded.updated_by;

-- ── 5. the stage-email queue: three more stages ──────────────────────────────────────────────────────────────────────
alter table public.vsat_stage_notices drop constraint if exists vsat_stage_notices_stage_check;
alter table public.vsat_stage_notices add constraint vsat_stage_notices_stage_check
  check (stage in ('pi_cleared', 'vsat_cleared', 'vsat_not_cleared', 'pi_not_cleared'));

-- one email job per student, attempt and stage, when the student gets to the stage (active); moving back and forth
-- never queues a second one
create or replace function public.vsat__on_stage_notice()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.stage in ('pi_cleared', 'vsat_cleared', 'vsat_not_cleared', 'pi_not_cleared') and new.status = 'active'
     and (old.stage is distinct from new.stage or old.status is distinct from new.status) then
    insert into public.vsat_stage_notices (application_id, attempt_no, stage, actor_id)
    values (new.application_id, new.attempt_no, new.stage, new.stage_changed_by)
    on conflict (application_id, attempt_no, stage) do nothing;
  end if;
  return null;
end $$;

revoke all on function public.vsat__on_stage_notice() from public, anon, authenticated;

-- (0184 body) + 'score': the student's stored VSAT Performance Score. A job is only handed out while the student is
-- still at that stage in the same attempt, so application_manager.vps_score is that attempt's score.
create or replace function public.vsat_stage_notices_claim(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare lim int; ids text[]; claimed uuid[];
begin
  p := coalesce(p, '{}'::jsonb);
  perform public.vsat__check_keys(p, array['limit', 'application_ids']);
  lim := coalesce(public.vsat__num(p, 'limit', 1, 100, false), 20)::int;
  if p ? 'application_ids' then ids := public.vsat__iv_ids(p, 200); end if;

  update public.vsat_stage_notices sn
     set notify_status = 'skipped', notify_detail = jsonb_build_object('why', 'not_current'), notified_at = now(), notify_claimed_at = null
   where sn.notify_status in ('pending', 'failed')
     and not exists (select 1 from public.vsat_pipeline vp
                      where vp.application_id = sn.application_id and vp.attempt_no = sn.attempt_no
                        and vp.stage = sn.stage and vp.status = 'active');

  with cand as (
    select sn.id
      from public.vsat_stage_notices sn
     where (sn.notify_status = 'pending' or (sn.notify_status = 'sending' and sn.notify_claimed_at < now() - interval '10 minutes'))
       and sn.notify_attempts < 5
       and (ids is null or sn.application_id = any(ids))
     order by sn.created_at
     limit lim
       for update of sn skip locked
  ), upd as (
    update public.vsat_stage_notices sn
       set notify_status = 'sending', notify_claimed_at = now(), notify_attempts = sn.notify_attempts + 1
      from cand
     where sn.id = cand.id
    returning sn.id
  )
  select array_agg(upd.id) into claimed from upd;

  if claimed is null then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', sn.id, 'stage', sn.stage, 'attempts', sn.notify_attempts,
             'sent_to', coalesce(sn.notify_detail->'sent_to', '[]'::jsonb),
             'student', jsonb_build_object('name', am.registered_name, 'email', am.registered_email, 'lead_id', am.lead_id,
                                           'application_no', coalesce(am.application_no::text, am.application_id),
                                           'campus', public.vsat__campus_key(am.campus_applied)),
             -- vsat_stage_emails: the VSAT Performance Score for the scorecard emails (null until it is stored)
             'score', am.vps_score,
             -- vsat_counselling_phase4: the offline counselling dates of the student's campus, from today on
             'offline_dates', (select coalesce(jsonb_agg(jsonb_build_object('date', d.on_date, 'note', d.note) order by d.on_date), '[]'::jsonb)
                                 from public.vsat_offline_counselling_dates d
                                where d.removed_at is null and d.campus = public.vsat__campus_key(am.campus_applied)
                                  and d.on_date >= (now() at time zone 'Asia/Kolkata')::date))
             order by sn.created_at)
      from public.vsat_stage_notices sn
      join public.application_manager am on am.application_id = sn.application_id
     where sn.id = any(claimed)), '[]'::jsonb);
end $$;

revoke all on function public.vsat_stage_notices_claim(jsonb) from public, anon, authenticated;
grant execute on function public.vsat_stage_notices_claim(jsonb) to service_role;
