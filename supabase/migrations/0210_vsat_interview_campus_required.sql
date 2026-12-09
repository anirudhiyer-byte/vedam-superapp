-- 0210 VSAT interview: the student's campus (Pune or Gurugram) is required before an interview can be submitted.
--
-- Owner's decision (9 Dec 2026): interviewers must fill the campus for every student who has none. On production 10
-- students reached the interview with an empty campus or "No preference" (the dashboard option was removed on 9 Dec).
--
--   1. vsat__iv_campus_required()  trigger on interview_assignments: the first time an interview is submitted
--      (submitted_at goes from empty to set), the student's campus must be Pune or Gurugram (vsat__campus_key not null).
--      Otherwise the submit stops with CAMPUS_REQUIRED and nothing is saved. Works the same with production's interview
--      form (0081) and staging's (0173), because both submit by setting submitted_at. Already-submitted interviews,
--      attendance changes and counselling are not affected.
--   2. vsat_set_student_campus(p)  {application_id, campus: 'pune' | 'gurugram'}: fills a MISSING campus (empty or
--      "No preference") with the exact dashboard value. Allowed for the student's assigned interviewer and for VSAT
--      managers (admin / admissions). A campus the student already chose is never overwritten (CAMPUS_ALREADY_SET).
--
-- Security: both SECURITY DEFINER with search_path ''. (1) is closed to every role (only the trigger runs it). (2) refuses
-- unknown request keys, checks access inside, revoked from public / anon, granted to authenticated.
-- Rollback: supabase/rollback/0210_vsat_interview_campus_required_down.sql
-- Tests:    supabase/tests/vsat_interview_campus_required.test.sql

-- 1. the rule, in the database
create or replace function public.vsat__iv_campus_required()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.submitted_at is not null and (tg_op = 'INSERT' or old.submitted_at is null) then
    if public.vsat__campus_key((select am.campus_applied from public.application_manager am
                                 where am.application_id = new.application_id)) is null then
      raise exception 'CAMPUS_REQUIRED' using errcode = '22023';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.vsat__iv_campus_required() from public, anon, authenticated;

drop trigger if exists trg_vsat_iv_campus_required on public.interview_assignments;
create trigger trg_vsat_iv_campus_required
  before insert or update of submitted_at on public.interview_assignments
  for each row execute function public.vsat__iv_campus_required();

-- 2. the interviewer (or a manager) fills a missing campus
create or replace function public.vsat_set_student_campus(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  app text; v_key text; v_value text; v_current text; vp public.vsat_pipeline;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'campus']);
  app := public.vsat__txt(p, 'application_id', 40, true);
  v_key := lower(coalesce(public.vsat__txt(p, 'campus', 20, true), ''));
  v_value := case v_key when 'pune' then 'Ajeenkya DY Patil University — Pune'
                        when 'gurugram' then 'Sushant University — Gurugram' end;
  if v_value is null then raise exception 'BAD_VALUE: campus' using errcode = '22023'; end if;

  select * into vp from public.vsat_pipeline where application_id = app;
  if not found then
    if public.vsat__can_manage(null) then raise exception 'NOT_IN_PIPELINE' using errcode = 'P0002'; end if;
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  select am.campus_applied into v_current from public.application_manager am where am.application_id = app for update;
  if not (public.vsat__can_manage(public.vsat__campus_key(v_current))
          or public.vsat__is_assigned('interviewer', app, vp.attempt_no)) then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  if public.vsat__campus_key(v_current) is not null then
    raise exception 'CAMPUS_ALREADY_SET' using errcode = '22023';
  end if;

  update public.application_manager set campus_applied = v_value where application_id = app;
  return jsonb_build_object('application_id', app, 'campus', v_value);
end;
$$;
revoke all on function public.vsat_set_student_campus(jsonb) from public, anon;
grant execute on function public.vsat_set_student_campus(jsonb) to authenticated, service_role;
