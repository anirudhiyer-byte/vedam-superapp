-- Release A · PRE-CHECK (read only) — run on PRODUCTION right before the migrations (runbook step 2)
--
-- One row per check: chk | status | detail. status = ok · STOP (do not start: find the cause first) · DECIDE (a person
-- decides, then go on) · info. Reads only; the one thing it creates is a temporary function that disappears when the
-- session ends. It reads no student names or contacts; P6 lists staff emails because decision D5 needs them.
-- Tested on staging, 10 Dec 2026 (staging has every migration, so P1 / P2 show STOP there by design).

create or replace function pg_temp.release_a_precheck()
returns table (chk text, status text, detail text) language plpgsql as $chk$
declare
  rel text[] := array[
    '0140_vsat_interview_scheduling', '0143_vsat_interview_inline_schedule', '0144_vsat_offer_release',
    '0145_vsat_counselling_scheduling', '0156_vsat_offer_letter', '0157_vsat_offer_reminders',
    '0158_vsat_grid_counsellor', '0165_vsat_grid_meet_link', '0166_vsat_manual_stages', '0167_vsat_meet_only',
    '0168_vsat_student_sees_booking', '0169_vsat_attendance_any_stage', '0172_vsat_exam_evaluation',
    '0173_vsat_interview_evaluation', '0177_vsat_explicit_negative_stages', '0179_vsat_counselling_mode',
    '0180_vsat_offer_days_override', '0184_vsat_counselling_phase4', '0186_vsat_counselling_offline',
    '0188_vsat_buckets', '0189_vsat_offer_phase6', '0190_vsat_offer_days_7', '0191_vsat_profile_analysis',
    '0192_vsat_scholarship_columns', '0193_vsat_counselling_notes', '0195_vsat_sheet_vps',
    '0209_vsat_invite_admissions_line', '0208_security_lockdown_critical_high', '0217_vsat_counselling_override_pct',
    '0219_vsat_grid_sheet_percentile_again', '0220_vsat_profile_vsat_scale_again'];
  need text[] := array[
    '0203_vsat_sheet_vps_prod', '0204_vsat_grid_sheet_percentile', '0212_vsat_student_exam_detail',
    '0215_vsat_counselling_override_jee_zero', '0187_vsat_pune_band3_fix', '0218_vsat_profile_vsat_scale'];
  -- functions Release A patches in place (0195 pins the first two), with production's fingerprint on 10 Dec 2026
  fp_want text[][] := array[
    ['public.vsat__vps_calculated(numeric, numeric, uuid)', '3d2ebfd53506f4d4fda278ea62a6412e', '0195 patches it (0203 body)'],
    ['public.vsat_select_for_pi(jsonb)',                    '23c41963f1a89744c1d671420f9ecd14', '0195 patches it (0203 body)'],
    ['public.vsat__grid(jsonb, integer, boolean, boolean)', '3ee3977925d244ca6a30ef3a2b519b1a', 'after 0204 (7 Dec)'],
    ['public.vsat__scholarship_inputs(text)',               '69a6f30d3d1157ddbaf1c0ee2d6d73a6', 'after 0215 (10 Dec)'],
    ['public.vsat_submit_counselling(jsonb)',               'c2bec6b520317705b1944e389af797d8', 'after 0227 (11 Dec; was 2defe888… after 0215)'],
    ['public.vsat_profile_start(text)',                     'd3ba685dee08cbc38c1287cf93f890b5', 'after 0218 (10 Dec)']];
  steps text[] := array[
    'interview_invite', 'interview_rescheduled', 'interview_cancelled', 'interviewer_invite',
    'interviewer_rescheduled', 'interviewer_cancelled', 'counselling_invite', 'counselling_rescheduled',
    'counselling_cancelled', 'counsellor_invite', 'counsellor_rescheduled', 'counsellor_cancelled', 'pi_cleared',
    'offer_released', 'offer_reminder_1', 'offer_reminder_2', 'offer_lapsed'];
  s text; s2 text; n int; n2 int; i int; ok boolean;
begin
  -- P1 · nothing of Release A has run yet
  begin
    select string_agg(m.name, ', ' order by m.name), count(*) into s, n from supabase_migrations.schema_migrations m where m.name = any(rel);
    chk := 'P1 none of the ' || array_length(rel, 1) || ' Release A migrations is in the history'; status := case when n = 0 then 'ok' else 'STOP' end;
    detail := coalesce('already there: ' || s, 'none found'); return next;
  exception when others then chk := 'P1 Release A history'; status := 'STOP'; detail := 'error: ' || sqlerrm; return next; end;

  -- P1b · what Release A builds on is there (0203 / 0204 / 0212 / 0215 / 0187 / 0218)
  begin
    select string_agg(x, ', ') into s from unnest(need) x
     where not exists (select 1 from supabase_migrations.schema_migrations m where m.name = x);
    chk := 'P1b the earlier production migrations Release A needs are in the history'; status := case when s is null then 'ok' else 'STOP' end;
    detail := coalesce('missing: ' || s, 'all ' || array_length(need, 1) || ' found'); return next;
  exception when others then chk := 'P1b prerequisites'; status := 'STOP'; detail := 'error: ' || sqlerrm; return next; end;

  -- P2 · the functions Release A patches in place are as on 10 Dec (else: re-run the rehearsal first)
  for i in 1 .. array_length(fp_want, 1) loop
    begin
      s := case when to_regprocedure(fp_want[i][1]) is null then 'missing' else md5(pg_get_functiondef(to_regprocedure(fp_want[i][1]))) end;
      chk := 'P2 ' || fp_want[i][1] || ' unchanged (' || fp_want[i][3] || ')'; status := case when s = fp_want[i][2] then 'ok' else 'STOP' end;
      detail := s || case when s = fp_want[i][2] then '' else ' (expected ' || fp_want[i][2] || ')' end; return next;
    exception when others then chk := 'P2 ' || fp_want[i][1]; status := 'STOP'; detail := 'error: ' || sqlerrm; return next; end;
  end loop;

  -- P3 · pg_cron is there and neither offer job exists yet
  begin
    if not exists (select 1 from pg_extension where extname = 'pg_cron') then
      chk := 'P3 pg_cron installed, no offer jobs yet'; status := 'STOP'; detail := 'pg_cron is not installed'; return next;
    else
      execute $q$select string_agg(jobname, ', ') from cron.job where jobname in ('vsat-offer-lapse', 'vsat-offer-remind')$q$ into s;
      chk := 'P3 pg_cron installed, no offer jobs yet'; status := case when s is null then 'ok' else 'STOP' end;
      detail := coalesce('jobs already there: ' || s, 'pg_cron on, no offer jobs'); return next;
    end if;
  exception when others then chk := 'P3 pg_cron'; status := 'STOP'; detail := 'error: ' || sqlerrm; return next; end;

  -- P4 · students at "Offer sent" whose deadline has passed would be lapsed by the first run of the offer job (D6)
  begin
    select count(*), count(*) filter (where (to_jsonb(am) ->> 'offer_expires_at')::timestamptz < now()) into n, n2
      from public.vsat_pipeline vp join public.application_manager am on am.application_id = vp.application_id
     where vp.stage = 'offer_sent';
    chk := 'P4 students at Offer sent, deadline passed (D6)'; status := case when n2 = 0 then 'ok' else 'DECIDE' end;
    detail := n || ' at Offer sent, ' || n2 || ' past their deadline'; return next;
  exception when others then chk := 'P4 Offer sent'; status := 'STOP'; detail := 'error: ' || sqlerrm; return next; end;

  -- P5 · interviews booked now; pasted links stay manual (D2)
  begin
    select count(*), count(*) filter (where coalesce(to_jsonb(ia) ->> 'meet_link', to_jsonb(ia) ->> 'zoom_link', '') <> '') into n, n2
      from public.interview_assignments ia
     where ia.slot_datetime > now() and (to_jsonb(ia) ->> 'cancelled_at') is null;
    chk := 'P5 upcoming interviews (pasted links stay manual, D2)'; status := 'info';
    detail := n || ' upcoming, ' || n2 || ' with a pasted link'; return next;
  exception when others then chk := 'P5 interviews'; status := 'STOP'; detail := 'error: ' || sqlerrm; return next; end;

  -- P6 · admin roles: @vedam.org staff without the admin role lose the admin pages with 0208 (D5)
  begin
    select string_agg(coalesce(p.email, ur.user_id::text), ', ' order by p.email) into s
      from public.user_roles ur left join public.profiles p on p.id = ur.user_id where ur.role::text = 'admin';
    select count(*), string_agg(p.email, ', ' order by p.email) into n, s2
      from public.profiles p
     where lower(p.email) like '%@vedam.org'
       and not exists (select 1 from public.user_roles ur where ur.user_id = p.id and ur.role::text = 'admin');
    chk := 'P6 admins now, and @vedam.org staff who lose admin pages (D5)'; status := case when n = 0 then 'ok' else 'DECIDE' end;
    detail := 'admins: ' || coalesce(s, 'none') || ' | without admin role: ' || coalesce(left(s2, 1500), 'none'); return next;
  exception when others then chk := 'P6 admin roles'; status := 'STOP'; detail := 'error: ' || sqlerrm; return next; end;

  -- P7 · email steps that send for real now (for comparison with Q6)
  begin
    if to_regclass('public.vsat_comm_steps') is null then s := 'no vsat_comm_steps table';
    else
      execute $q$select coalesce(string_agg(step_key, ', ' order by step_key), 'none')
                   from public.vsat_comm_steps where enabled and coalesce(email_enabled, true) and not coalesce(test_mode, false)$q$ into s;
    end if;
    chk := 'P7 email steps live now'; status := 'info'; detail := s; return next;
  exception when others then chk := 'P7 email steps'; status := 'STOP'; detail := 'error: ' || sqlerrm; return next; end;

  -- P8 · counselling forms saved with 0215's override that 0217 will move into the Override columns
  begin
    select count(*) into n from public.counselling_assignments c
     where c.submitted_at is not null and coalesce((to_jsonb(c) ->> 'adjust_pct')::numeric, 0) = 0
       and c.actual_pct is not null and c.calculated_pct is not null and c.actual_pct <> c.calculated_pct and c.actual_reason is not null;
    chk := 'P8 overrides saved since 10 Dec (0217 moves them, final % unchanged)'; status := 'info'; detail := n || ' row(s)'; return next;
  exception when others then chk := 'P8 overrides'; status := 'STOP'; detail := 'error: ' || sqlerrm; return next; end;
end $chk$;

select chk, status, detail from pg_temp.release_a_precheck();
