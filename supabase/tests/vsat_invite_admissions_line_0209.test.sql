-- Tests for migration 0209 (STAGING ONLY). Run after 0209. Everything is rolled back at the end (ZDONE).
-- Returns one row per test: test | pass | detail.

create or replace function pg_temp.run_0209_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  b text; n int;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    select s.email_body into b from public.vsat_comm_steps s where s.step_key = 'interview_invite';
    -- 0252 (16 Dec 2026): the admissions team's PI invite wording replaced this email; their text does not mention the
    -- calendar invite, so the 0209 line now lives in the reschedule email only (T2)
    tn := tn || text 'T1 invite email has the admissions wording of 16 Dec 2026 (0252), which replaced the 0209 line';
    td := td || md5(coalesce(b, '')); tp := tp || (b like '<p>Hey {{name}},</p><p>We are thrilled to inform you that you have successfully cleared the Vedam Scholastic Aptitude Test (VSAT)!%' and b like '%<b>Personal Interview (PI) Round Details:</b>%' and b not like '%admissions@vedam.org%');

    select s.email_body into b from public.vsat_comm_steps s where s.step_key = 'interview_rescheduled';
    tn := tn || text 'T2 reschedule email says the updated invite comes from admissions@vedam.org';
    td := td || md5(coalesce(b, '')); tp := tp || (b = '<p>Hi {{name}},</p><p>Your Vedam admissions interview has a new time.</p><p><b>New time:</b> {{date}}, {{time}}<br><b>Earlier time:</b> {{old_date}}, {{old_time}}<br><b>Where:</b> Google Meet</p><p>You will also get an updated Google Calendar invite from <b>admissions@vedam.org</b>. It is from us, so please accept it.</p><p><a href="{{join_link}}">Join the interview →</a></p><p>You can also join from your <a href="{{dashboard_link}}">dashboard</a>. The Join button opens 10 minutes before the start.</p><p>All the best,<br>Team Vedam</p>');

    -- 0252: the new invite wording has the link, date and time, and no dashboard line
    select count(*) into n from public.vsat_comm_steps s
     where s.step_key in ('interview_invite', 'interview_rescheduled')
       and s.email_body like '%{{join_link}}%' and s.email_body like '%{{date}}%' and s.email_body like '%{{time}}%'
       and (s.step_key = 'interview_invite' or s.email_body like '%{{dashboard_link}}%');
    tn := tn || text 'T3 both emails still have the join link, date and time fields (the reschedule email also the dashboard link)';
    td := td || (n::text || ' of 2'); tp := tp || (n = 2);

    -- an edited template must not be overwritten by 0209
    update public.vsat_comm_steps s set email_body = '<p>edited by admissions</p>' where s.step_key = 'interview_invite';
    update public.vsat_comm_steps s set email_body = '<p>Hi {{name}},</p><p>Your Vedam admissions interview is scheduled.</p><p><b>When:</b> {{date}}, {{time}}<br><b>Where:</b> Google Meet</p><p>You will also get a Google Calendar invite from <b>admissions@vedam.org</b>. It is from us, so please accept it to save the interview in your calendar. You can add admissions@vedam.org to your contacts so our emails and invites reach you.</p><p><a href="{{join_link}}">Join the interview →</a></p><p>You can also join from your <a href="{{dashboard_link}}">dashboard</a>. The Join button opens 10 minutes before the start. Please join on time from a quiet place, with your camera and microphone working.</p><p>All the best,<br>Team Vedam</p>'
     where s.step_key = 'interview_invite' and s.email_body = '<p>Hi {{name}},</p><p>Your Vedam admissions interview is scheduled.</p><p><b>When:</b> {{date}}, {{time}}<br><b>Where:</b> Google Meet</p><p><a href="{{join_link}}">Join the interview →</a></p><p>You can also join from your <a href="{{dashboard_link}}">dashboard</a>. The Join button opens 10 minutes before the start. Please join on time from a quiet place, with your camera and microphone working.</p><p>All the best,<br>Team Vedam</p>';
    select s.email_body into b from public.vsat_comm_steps s where s.step_key = 'interview_invite';
    tn := tn || text 'T4 an edited template is left as it is';
    td := td || b; tp := tp || (b = '<p>edited by admissions</p>');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(tn, tp, td) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, left(detail, 120) as detail from pg_temp.run_0209_tests();
