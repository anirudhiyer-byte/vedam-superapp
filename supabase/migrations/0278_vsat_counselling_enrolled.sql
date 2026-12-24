-- 0278 · Counselling Evaluation: an "Enrolled" number for the new card (requested 24 Dec 2026) — STAGING FIRST
--
-- Why: the Counselling Evaluation page shows Reached counselling, Chose online / offline, Booked, Counselled and ARPU for
-- one VSAT, but not how many of those students enrolled. An Enrolled card was asked for.
--
-- What: vsat_counselling_analysis returns one more key, "enrolled" = students of this VSAT who reached counselling and whose
-- pipeline stage is 'enrolled' (the system moves a student there when the enrollment fee is paid: vsat__on_enrollment, 0144).
-- Same population ("pop"), same campus filter and same admissions campus scope as every other number. The status (active /
-- on hold) is not looked at, like the other counts. The body is otherwise unchanged from 0184; the new lines are marked 0278.
-- Production check, 24 Dec 2026 (read-only): VSAT - 1 has 3 students at stage Enrolled = 3 with the enrollment fee approved.
-- Refuses to run if the live body is neither the known 0184 body (md5 efda4400d01e0f8839afba3b293f4041, the same on staging
-- and production) nor 0278's.
--
-- Cost: one more count over "pop", which is already in memory (one VSAT's students at counselling). No new table is read.
-- Grants: unchanged (signed-in only; the function itself lets in admins and admissions).
-- Rollback: supabase/rollback/0278_vsat_counselling_enrolled_down.sql
-- Tests:    supabase/tests/vsat_counselling_enrolled.test.sql

do $guard$
declare d text := pg_get_functiondef('public.vsat_counselling_analysis(jsonb)'::regprocedure);
begin
  if position('0278' in d) = 0 and md5(d) <> 'efda4400d01e0f8839afba3b293f4041' then
    raise exception '0278: vsat_counselling_analysis has an unexpected body (md5 %); review before patching', md5(d);
  end if;
end $guard$;

create or replace function public.vsat_counselling_analysis(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $function$
declare
  uid uuid := auth.uid(); f_admin boolean; f_adm boolean; f_adm_all boolean; adm_campuses text[];
  v_date uuid; v_label text; v_campus text; r jsonb;
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['exam_date_id', 'campus']);
  f_admin := coalesce(public.is_admin(), false);
  select bool_or(true), bool_or(t.campus is null), array_agg(t.campus) filter (where t.campus is not null)
    into f_adm, f_adm_all, adm_campuses
    from public.vsat_team t where t.user_id = uid and t.role = 'admissions' and t.active;
  f_adm := coalesce(f_adm, false); f_adm_all := coalesce(f_adm_all, false);
  if not (f_admin or f_adm) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;

  begin v_date := (p->>'exam_date_id')::uuid; exception when others then raise exception 'BAD_VALUE: exam_date_id' using errcode = '22023'; end;
  select d.label into v_label from public.vsat_exam_dates d where d.id = v_date;
  if v_date is null or v_label is null then raise exception 'BAD_VALUE: exam_date_id' using errcode = '22023'; end if;
  v_campus := public.vsat__txt(p, 'campus', 20, false);
  if v_campus is not null and v_campus not in ('pune', 'gurugram') then raise exception 'BAD_VALUE: campus' using errcode = '22023'; end if;

  with pop as materialized (
    -- everyone of this VSAT who reached counselling (PI cleared and every stage after it), current attempt
    select vp.application_id, vp.stage, vp.status, am.application_no, am.registered_name nm, am.counselling_mode cmode,
           public.vsat__campus_key(am.campus_applied) campus, s.programme_fee fee,
           ca.id ca_id, ca.cancelled_at, ca.slot_datetime slot, ca.attendance att, ca.submitted_at, ca.counsellor_feedback fb,
           ca.calculated_pct calc, ca.scholarship_pct pct, ca.who
      from public.vsat_pipeline vp
      join public.application_manager am on am.application_id = vp.application_id
      left join public.vsat_campus_settings s on s.campus = public.vsat__campus_key(am.campus_applied)
      left join lateral (select c.id, c.cancelled_at, c.slot_datetime, c.attendance, c.submitted_at, c.counsellor_feedback,
                                c.calculated_pct, c.scholarship_pct, coalesce(cp.full_name, cp.email) who
                           from public.counselling_assignments c left join public.profiles cp on cp.id = c.counsellor_id
                          where c.application_id = vp.application_id and c.attempt_no = vp.attempt_no
                          order by c.created_at desc limit 1) ca on true
     where am.exam_date_id = v_date
       and vp.stage in ('pi_cleared', 'counselling_scheduled', 'counselled', 'counselling_not_appeared',
                        'offer_sent', 'enrolled', 'offer_lapsed', 'offer_cancelled')
       and (v_campus is null or public.vsat__campus_key(am.campus_applied) = v_campus)
       and (f_admin or f_adm_all or public.vsat__campus_key(am.campus_applied) is null
            or public.vsat__campus_key(am.campus_applied) = any(adm_campuses))
  ), done as materialized (
    -- counselled = the counselling form is saved (the scholarship % is decided)
    select * from pop where pop.submitted_at is not null and pop.pct is not null
  )
  select jsonb_build_object(
    'vsat', v_label, 'exam_date_id', v_date, 'campus', v_campus,
    'students', (select count(*) from pop),
    'mode', jsonb_build_object('online', (select count(*) from pop where pop.cmode = 'online'),
                               'offline', (select count(*) from pop where pop.cmode = 'offline'),
                               'not_chosen', (select count(*) from pop where pop.cmode is null)),
    'booked', (select count(*) from pop where pop.ca_id is not null and pop.cancelled_at is null and pop.slot is not null),
    'status', jsonb_build_object('done', (select count(*) from pop where pop.ca_id is not null and pop.cancelled_at is null and pop.att = 'done'),
                                 'no_show', (select count(*) from pop where pop.ca_id is not null and pop.cancelled_at is null and pop.att = 'no_show'),
                                 'rescheduled', (select count(*) from pop where pop.ca_id is not null and pop.cancelled_at is null and pop.att = 'rescheduled'),
                                 'not_marked', (select count(*) from pop where pop.ca_id is not null and pop.cancelled_at is null and pop.slot is not null
                                                                          and pop.att = 'scheduled')),
    'counselled', (select count(*) from done),
    -- 0278: enrolled = the student's stage is Enrolled (the enrollment fee is paid), of everyone who reached counselling
    'enrolled', (select count(*) from pop where pop.stage = 'enrolled'),
    'feedback', jsonb_build_object('likely', (select count(*) from done where done.fb = 'likely'),
                                   'may_or_may_not', (select count(*) from done where done.fb = 'may_or_may_not'),
                                   'unlikely', (select count(*) from done where done.fb = 'unlikely'),
                                   'not_given', (select count(*) from done where done.fb is null)),
    'scholarship', (select jsonb_build_object('avg_calculated', round(avg(done.calc), 2), 'avg_awarded', round(avg(done.pct), 2),
                                              'max', max(done.pct), 'min', min(done.pct)) from done),
    -- ARPU = average actual fee (fee − scholarship) of the counselled students, per campus and overall
    'campuses', (select coalesce(jsonb_agg(jsonb_build_object('campus', c.campus, 'fee', c.fee, 'students', c.n, 'counselled', c.k,
                                                              'avg_awarded', c.avg_pct, 'arpu', c.arpu) order by c.campus), '[]'::jsonb)
                   from (select pop.campus, max(pop.fee) fee, count(*) n,
                                count(*) filter (where pop.submitted_at is not null and pop.pct is not null) k,
                                round(avg(pop.pct) filter (where pop.submitted_at is not null), 2) avg_pct,
                                round(avg(pop.fee * (1 - pop.pct / 100)) filter (where pop.submitted_at is not null and pop.fee is not null)) arpu
                           from pop where pop.campus is not null group by pop.campus) c),
    'arpu', (select round(avg(done.fee * (1 - done.pct / 100))) from done where done.fee is not null),
    'list', (select coalesce(jsonb_agg(jsonb_build_object(
               'application_id', x.application_id, 'application_no', x.application_no, 'name', x.nm, 'campus', x.campus,
               'mode', x.cmode, 'counsellor', case when x.cancelled_at is null then x.who end,
               'slot', case when x.cancelled_at is null then x.slot end, 'attendance', case when x.cancelled_at is null then x.att end,
               'feedback', x.fb, 'calculated_pct', x.calc, 'awarded_pct', case when x.submitted_at is not null then x.pct end,
               'fee', x.fee,
               'actual_fee', case when x.submitted_at is not null and x.fee is not null and x.pct is not null
                                  then round(x.fee * (1 - x.pct / 100)) end,
               'stage', x.stage, 'status', x.status)
               order by x.submitted_at is null, x.slot nulls last, x.nm), '[]'::jsonb)
               from (select * from pop order by pop.submitted_at is null, pop.slot nulls last, pop.nm limit 1000) x)
  ) into r;
  return r;
end $function$;

revoke all on function public.vsat_counselling_analysis(jsonb) from public, anon;
grant execute on function public.vsat_counselling_analysis(jsonb) to authenticated;
