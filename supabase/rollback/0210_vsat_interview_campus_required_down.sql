-- Rollback of 0210_vsat_interview_campus_required.sql
-- Removes the campus rule and the fill-the-campus function. Campuses already filled through it stay as they are.
drop trigger if exists trg_vsat_iv_campus_required on public.interview_assignments;
drop function if exists public.vsat__iv_campus_required();
drop function if exists public.vsat_set_student_campus(jsonb);
