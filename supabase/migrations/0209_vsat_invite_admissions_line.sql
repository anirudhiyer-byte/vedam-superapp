-- 0209 VSAT interview emails: say that the Google Calendar invite comes from admissions@vedam.org
--
-- Gmail showed the first interview invite from admissions@vedam.org as an unknown sender (8 Dec 2026 test).
-- The student "Interview scheduled" and "Interview moved" emails now say the invite is from us.
-- On staging this text was put in by hand on 8 Dec 2026, so on staging this migration changes nothing.
-- On production it runs after 0140 (which creates these two steps) as part of Release A.
--
-- Safe: a step is changed only while it still has the exact 0140 text, so a template someone has
-- edited in the app is never overwritten. Only email_body changes.
-- Rollback: supabase/rollback/0209_vsat_invite_admissions_line_down.sql

update public.vsat_comm_steps
   set email_body = '<p>Hi {{name}},</p><p>Your Vedam admissions interview is scheduled.</p><p><b>When:</b> {{date}}, {{time}}<br><b>Where:</b> Google Meet</p><p>You will also get a Google Calendar invite from <b>admissions@vedam.org</b>. It is from us, so please accept it to save the interview in your calendar. You can add admissions@vedam.org to your contacts so our emails and invites reach you.</p><p><a href="{{join_link}}">Join the interview →</a></p><p>You can also join from your <a href="{{dashboard_link}}">dashboard</a>. The Join button opens 10 minutes before the start. Please join on time from a quiet place, with your camera and microphone working.</p><p>All the best,<br>Team Vedam</p>'
 where step_key = 'interview_invite'
   and email_body = '<p>Hi {{name}},</p><p>Your Vedam admissions interview is scheduled.</p><p><b>When:</b> {{date}}, {{time}}<br><b>Where:</b> Google Meet</p><p><a href="{{join_link}}">Join the interview →</a></p><p>You can also join from your <a href="{{dashboard_link}}">dashboard</a>. The Join button opens 10 minutes before the start. Please join on time from a quiet place, with your camera and microphone working.</p><p>All the best,<br>Team Vedam</p>';

update public.vsat_comm_steps
   set email_body = '<p>Hi {{name}},</p><p>Your Vedam admissions interview has a new time.</p><p><b>New time:</b> {{date}}, {{time}}<br><b>Earlier time:</b> {{old_date}}, {{old_time}}<br><b>Where:</b> Google Meet</p><p>You will also get an updated Google Calendar invite from <b>admissions@vedam.org</b>. It is from us, so please accept it.</p><p><a href="{{join_link}}">Join the interview →</a></p><p>You can also join from your <a href="{{dashboard_link}}">dashboard</a>. The Join button opens 10 minutes before the start.</p><p>All the best,<br>Team Vedam</p>'
 where step_key = 'interview_rescheduled'
   and email_body = '<p>Hi {{name}},</p><p>Your Vedam admissions interview has a new time.</p><p><b>New time:</b> {{date}}, {{time}}<br><b>Earlier time:</b> {{old_date}}, {{old_time}}<br><b>Where:</b> Google Meet</p><p><a href="{{join_link}}">Join the interview →</a></p><p>You can also join from your <a href="{{dashboard_link}}">dashboard</a>. The Join button opens 10 minutes before the start.</p><p>All the best,<br>Team Vedam</p>';
