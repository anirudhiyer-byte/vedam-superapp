-- Load test for calling__tick (migration 0242) — STAGING ONLY. Changes nothing: everything runs in one
-- transaction that ends with an error on purpose, and the timings come back in that error message.
--
-- Builds 5,000 fake VSAT leads (ZZLOAD names, @example.invalid, 71000xxxxx phones), 2,000 of them with an
-- application (VSAT pipeline row), turns calling_autofill on inside the transaction only, then times:
--   run 1  brings all 5,000 into the calling pool + builds their queue rows
--   run 2  nothing to do (full refresh pass, no writes)
--   run 3  after 500 students change stage
-- Target: each run < 2 s. elevate_webhook is not touched. (offer_sent is left out: moving there needs a scholarship
-- row — the offer trigger refuses otherwise.)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call.

do $$
declare
  v_n int := 5000; v_apps int := 2000; d uuid; r1 jsonb; r2 jsonb; r3 jsonb; t timestamptz; w1 numeric; w2 numeric; w3 numeric;
  stages text[] := array['applied', 'application_fee_paid', 'booked', 'eligible', 'exam_taken', 'vsat_cleared', 'interview_scheduled',
                         'interviewed', 'pi_cleared', 'counselling_scheduled', 'counselled', 'counselling_not_appeared', 'vsat_not_cleared'];
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

  create temp table zz_load_users on commit drop as
    select gen_random_uuid() as id, g as i from generate_series(1, v_n) g;
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    select id, 'zzload-' || i || '@example.invalid', 'authenticated', 'authenticated', now(), '{}'::jsonb from zz_load_users;
  insert into public.profiles (id, email, full_name)
    select id, 'zzload-' || i || '@example.invalid', 'ZZLOAD ' || i from zz_load_users on conflict (id) do nothing;
  insert into public.lead_manager (lead_id, registered_name, registered_email, registered_mobile, created_at, lead_stage)
    select id, 'ZZLOAD ' || i, 'zzload-' || i || '@example.invalid', (7100000000 + i)::text, now() - (i % 200) * interval '1 hour', 'lead'
      from zz_load_users;
  insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
    values ('ZZLOAD batch', 'zz-load', current_date, now(), now() + interval '2 hours') returning id into d;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id,
    class10_year, class10_percentage, class10_maths_percentage, class12_year, class12_percentage, class12_maths_percentage,
    marks_physics_12, marks_chemistry_12, marks_maths_12, exam_percentile, exam_obtained_marks, exam_max_marks, vps_score)
    select 'ZZLOAD-' || i, id, 'ZZLOAD-' || i, 'ZZLOAD ' || i, 'zzload-' || i || '@example.invalid', 'Ajeenkya DY Patil University — Pune', d,
           2024, 90, 85, 2026, 80, 70, 70, 70, 70, 80, 40, 50, 8.43
      from zz_load_users where i <= v_apps;
  update public.vsat_pipeline vp set stage = stages[1 + (u.i % array_length(stages, 1))], stage_changed_at = now() - (u.i % 100) * interval '1 hour'
    from zz_load_users u where vp.application_id = 'ZZLOAD-' || u.i and u.i <= v_apps;

  update public.app_flags set value = 'on' where key = 'calling_autofill';
  t := clock_timestamp(); r1 := public.calling__tick(); w1 := round((extract(epoch from clock_timestamp() - t) * 1000)::numeric, 1);
  t := clock_timestamp(); r2 := public.calling__tick(); w2 := round((extract(epoch from clock_timestamp() - t) * 1000)::numeric, 1);
  update public.vsat_pipeline vp set stage = 'counselling_scheduled', stage_changed_at = now()
    from zz_load_users u where vp.application_id = 'ZZLOAD-' || u.i and u.i <= 500;
  t := clock_timestamp(); r3 := public.calling__tick(); w3 := round((extract(epoch from clock_timestamp() - t) * 1000)::numeric, 1);

  raise exception 'LOAD (rolled back) pool=% queue=% | run1 % ms %  | run2 % ms %  | run3 % ms %',
    (select count(*) from public.calling_leads where not is_trashed), (select count(*) from public.calling_queue),
    w1, r1, w2, r2, w3, r3;
end $$;
