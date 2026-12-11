-- Release A · POST-CHECK (read only) — run on PRODUCTION right after the migrations (runbook step 6)
--
-- One row per check: chk | status | detail. status = ok · ROLLBACK (stop and roll back, runbook section 7) · RERUN (run
-- the named step again) · SWITCH OFF (turn the named email steps off) · info. Reads only; the one thing it creates is a
-- temporary function that disappears when the session ends. No student data is read.
--
-- Q2's expected fingerprints are the first 12 characters of md5(pg_get_functiondef). The list below is the REHEARSAL's
-- (11 Dec 2026): production's structure copied read-only, then the 31 migrations; on that copy every row of this check
-- is ok. It differs from staging's list in 6 functions, all expected: signup_conflict and vedam_one_refresh_profile
-- (production's own versions, untouched by Release A), vsat__grid / _catalog / _virt_expr (staging also has 0200
-- "Exam date", an unreleased branch) and vsat__profile_fields (comment markers only). Run this BEFORE 0228 / 0103
-- (0228 changes vsat_profile_start). Re-checked the same evening on a copy that also has 0229 / 0230 (already on
-- production, release #452): every row ok.

create or replace function pg_temp.release_a_postcheck()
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
  steps text[] := array[
    'interview_invite', 'interview_rescheduled', 'interview_cancelled', 'interviewer_invite',
    'interviewer_rescheduled', 'interviewer_cancelled', 'counselling_invite', 'counselling_rescheduled',
    'counselling_cancelled', 'counsellor_invite', 'counsellor_rescheduled', 'counsellor_cancelled', 'pi_cleared',
    'offer_released', 'offer_reminder_1', 'offer_reminder_2', 'offer_lapsed'];
  fp_want jsonb := $fp$[["automation_matches","p_id uuid","e869b9450853"],["campaign_report_filtered","p_product text, p_channel text, p_kind text, p_from timestamp with time zone, p_to timestamp with time zone","56fdd3dd8213"],["campaign_summary","p_product text, p_channel text, p_kind text, p_from timestamp with time zone, p_to timestamp with time zone","4f9655764fbc"],["comms_opt_out","p_email text, p_phone text, p_channel text, p_reason text","76e8e64e2e0f"],["cs_finalize_module","p_uid uuid, p_module uuid","776672a56de8"],["email_click_by_addr","p_to text, p_url text","f3fe96786e48"],["email_click_by_msgid","p_msgid text, p_url text","8f4216fc58d8"],["email_delivery_by_addr","p_to text, p_status text, p_reason text","1c5c8d20d316"],["email_delivery_update","p_msgid text, p_status text, p_reason text","e03ab9130ca8"],["email_event_click","p_id uuid, p_url text","6681707b0be1"],["email_event_log","p_user uuid, p_to text, p_kind text, p_ref_id uuid, p_ref_name text, p_subject text, p_template uuid, p_html text","054d1095fa9f"],["email_event_log","p_user uuid, p_to text, p_kind text, p_ref_id uuid, p_ref_name text, p_subject text, p_template uuid, p_html text, p_campaign uuid","4b959922e31d"],["email_event_open","p_id uuid","276e5239c5fc"],["email_open_by_addr","p_to text","6430145ff9d8"],["email_open_by_msgid","p_msgid text","80464d303d7a"],["email_sent_last_24h","","570cb98284fc"],["email_set_msgid","p_id uuid, p_msgid text","ddab799f5ff2"],["fn_app_save_step","p_app_id bigint, p_step integer, p_data jsonb","43194bf9ea89"],["fn_app_start","p_lead_id uuid, p_campus text","e28e972cdedb"],["fn_app_submit","p_app_id bigint","1d6ef47bd55b"],["fn_next_public_id","","7e5b6c7bd36a"],["fn_signup_healthcheck","p_force_email boolean","c885b316aba4"],["has_role","_user_id uuid, _role app_role","609487331567"],["is_opted_out","p_email text, p_phone text, p_channel text","e3a5ec98d152"],["pp_is_admin","","cbbd8aed57d7"],["preflight_signup_test","","b57defd79905"],["rate_limit_hit","p_key text, p_max integer, p_window integer","8d1753310163"],["rate_limits_gc","","911c6c1795e9"],["refresh_bootcamp_participation","p_user uuid, p_event uuid","14a9f1483175"],["refresh_codesprint_participation","p_user uuid, p_module uuid","7f4bf74ecd74"],["reg_allowed","p_user uuid","35219addebeb"],["signup_conflict","p_phone text, p_email text","0e1ceedb31ea"],["source_columns","p_source text","d19bef11468d"],["sync_event_view","p_code text, p_fields jsonb","88c9e9f04258"],["vedam_one_dormant_days","p_user uuid","61b95770cb4b"],["vedam_one_process_refresh_queue","p_limit integer","e8c455de6ccf"],["vedam_one_recompute_dormancy","","cbf49dc6e37d"],["vedam_one_recompute_profile","p_user uuid","c8009301308c"],["vedam_one_reconcile_all","","ca2a4784b1f9"],["vedam_one_refresh_profile","p_user uuid","6edcbf66f377"],["vsat__bands_check","p_bands jsonb, p_rule boolean","c05ba4d2473a"],["vsat__bands_in_use","p_campus text, p_date uuid","6c66be6a7fe2"],["vsat__bucket_args","p jsonb, p_keys text[], OUT v_date uuid, OUT v_campus text","54794a4ef18b"],["vsat__bucket_arpu","p_date uuid, p_campus text, p_bands jsonb","648be4106153"],["vsat__bucket_cat","p_score numeric, p_bands jsonb","5827a6e15e01"],["vsat__bucket_pct","p_score numeric, p_bands jsonb, p_jee_floor numeric, p_rating integer, p_floor_on boolean","09d7d8022819"],["vsat__bucket_pop","p_date uuid, p_campus text","e02e0cadb62c"],["vsat__bucket_viewer","OUT is_admin boolean, OUT campuses text[]","4cbd31b4c785"],["vsat__calc_safe","p_inp jsonb, p_campus text, p_date uuid","727a4e0184c9"],["vsat__counselling_notes_cols","p_app text","07427247dcb5"],["vsat__cs_busy_until","p_iid uuid, p_start timestamp with time zone, p_dur integer, p_app text, p_attempt integer","8c38eebaa489"],["vsat__cs_drafts_clear","","ad8bd72067a4"],["vsat__cs_eff_busy","p_iid uuid, p_start timestamp with time zone, p_dur integer, p_exclude text[]","63fe2aa57edd"],["vsat__cs_event","p_now counselling_assignments, p_kind text, p_before counselling_assignments, p_detail jsonb, p_source text, p_actor uuid","ce6e2795af7b"],["vsat__cs_schedule","p_app text, p_iid uuid, p_slot timestamp with time zone, p_dur integer, p_link text, p_auto boolean, p_source text, p_bulk boolean","1b63143c8a9d"],["vsat__cut_curve","p_cut numeric, p_anchors jsonb","1707208d5369"],["vsat__elig","p_year10 integer, p_year12 integer, p_physics numeric, p_chemistry numeric, p_maths numeric, p_class12_pct numeric","792d8a3429c2"],["vsat__exam_pct","p_obtained numeric, p_max numeric","31d91d0ff11d"],["vsat__exam_sheet_cols","p_app text, p_name text, p_lead uuid","31c45ca48de6"],["vsat__grid","p jsonb, p_max integer, p_facets boolean, p_manager_only boolean","f65e48838fb0"],["vsat__grid_catalog","","fcfe5b2e7eb1"],["vsat__grid_virt_expr","p_key text","96d56b7daf26"],["vsat__interview_verdict","p_final numeric, p_cheat boolean, p_sel numeric, p_maybe numeric","c6baa7ef9262"],["vsat__is_terminal_fail","p_stage text, p_status text","14d8d6b73a89"],["vsat__iv_busy_until","p_iid uuid, p_start timestamp with time zone, p_dur integer, p_app text, p_attempt integer","8909238a1a2b"],["vsat__iv_drafts_clear","","d4d2aedc8d3f"],["vsat__iv_dur","p jsonb","f600f7ef2029"],["vsat__iv_eff_busy","p_iid uuid, p_start timestamp with time zone, p_dur integer, p_exclude text[]","f06c1708fa4e"],["vsat__iv_event","p_now interview_assignments, p_kind text, p_before interview_assignments, p_detail jsonb, p_source text, p_actor uuid","f422e8e89533"],["vsat__iv_ids","p jsonb, p_max integer","33988f63f46a"],["vsat__iv_managed","p_app text","146392596fd7"],["vsat__iv_schedule","p_app text, p_iid uuid, p_slot timestamp with time zone, p_dur integer, p_link text, p_auto boolean, p_source text, p_bulk boolean","312b0bbb48ac"],["vsat__iv_ts","p jsonb, k text","416a8a7060b5"],["vsat__legacy_stage","p_stage text, p_status text","f3d58c0f24ef"],["vsat__move_checked","p_app text, p_to_stage text, p_to_status text, p_reason text, p_expected_stage text, p_source text","1fe0c0073130"],["vsat__offer_cols","p_app text","813011994cba"],["vsat__offer_deadline","p_app text, p_now timestamp with time zone","0db24d600472"],["vsat__offer_release","p_app text, p_attempt integer, p_actor uuid","c11ee0fb3c29"],["vsat__offer_reminder_due","p_expires timestamp with time zone, p_n integer","3d51bc54e18d"],["vsat__offer_reminder_state","p_app text, p_n integer","7f17e9426620"],["vsat__offers_lapse","","f4d71a9aef44"],["vsat__offers_remind","p_now timestamp with time zone","250888d75bd1"],["vsat__on_enrollment","","8b4fb47476ca"],["vsat__on_offer_stage","","ed0b74ee9a5a"],["vsat__on_stage_notice","","abe3ba07c3be"],["vsat__proctoring_of","p_app text","89f19506aaa7"],["vsat__profile_fields","p_app text","ec647df0fa31"],["vsat__profile_sections","p_app text","ce1d9df1a424"],["vsat__retired_status_stage","p_stage text, p_status text","5e19edf44d54"],["vsat__scholarship_cols","p_app text","4af0e4f731d9"],["vsat__section_marks","p_sections jsonb, p_which text","ecce077fd6b8"],["vsat__sheet_pctl","p numeric","165fdf0f9690"],["vsat__stage_order","p_stage text","e3b7004d67db"],["vsat__vps_calculated","p_stored numeric, p_percentile numeric, p_exam_date_id uuid","3d2ebfd53506"],["vsat_assign_counsellor","p jsonb","43161abbb632"],["vsat_assign_interview","p jsonb","b71698f31469"],["vsat_buckets_get","p jsonb","ea490214a703"],["vsat_buckets_lock","p jsonb","a7c931589f00"],["vsat_buckets_preview","p jsonb","77856fabdc36"],["vsat_buckets_save","p jsonb","a90698d86077"],["vsat_buckets_suggest","p jsonb","c4b5c6dc28d5"],["vsat_calc_vps","p_percentile numeric, p_anchors jsonb","b409bf9ab56c"],["vsat_cancel_counselling","p jsonb","9236a52c93f1"],["vsat_cancel_interview","p jsonb","c061933324b1"],["vsat_counselling_analysis","p jsonb","efda4400d01e"],["vsat_counselling_attendance_apply","p jsonb","fa50b4d6910f"],["vsat_counselling_attendance_due","p_limit integer","7751a8b34a6e"],["vsat_counselling_draft_set","p jsonb","828d7b8250c3"],["vsat_counselling_drafts_fill","p jsonb","36180cc9184c"],["vsat_counselling_drafts_send","p jsonb","9d3c07174a6c"],["vsat_counselling_meet_retry","p jsonb","4f9827527903"],["vsat_counselling_mode_staff","p jsonb","c76955734e89"],["vsat_counselling_notes_get","p jsonb","1382e2526915"],["vsat_counselling_notes_set","p jsonb","012399303611"],["vsat_counselling_notice_done","p jsonb","60b4125a536b"],["vsat_counselling_notices_claim","p jsonb","d433df709667"],["vsat_counselling_plan","p jsonb","22416b9f042b"],["vsat_counselling_sync_claim","p jsonb","00375108c8d1"],["vsat_counselling_sync_release","p jsonb","fdf95a4292ab"],["vsat_counsellor_zoom_list","","c35243b4814c"],["vsat_counsellor_zoom_set","p jsonb","310fd0df2768"],["vsat_exam_analysis","p jsonb","d5d247957ee7"],["vsat_exam_below_cutoff","p jsonb","690af25f0e55"],["vsat_exam_raise","p jsonb","a40b8ed9ac55"],["vsat_interview_analysis","p jsonb","fb7bd720f187"],["vsat_interview_attendance_apply","p jsonb","dd93c13a7189"],["vsat_interview_attendance_due","p_limit integer","3523300d7967"],["vsat_interview_draft_set","p jsonb","11373faa6415"],["vsat_interview_drafts_fill","p jsonb","831ff2dfb875"],["vsat_interview_drafts_send","p jsonb","f523ee960e12"],["vsat_interview_meet_retry","p jsonb","1d8e8c0cfbce"],["vsat_interview_notice_done","p jsonb","d6e1ebfdb5e4"],["vsat_interview_notices_claim","p jsonb","55de508b96c3"],["vsat_interview_plan","p jsonb","d21cf02f1ffb"],["vsat_interview_set_verdicts","p jsonb","3013ede82096"],["vsat_interview_sync_claim","p jsonb","3f972cc94fc9"],["vsat_interview_sync_release","p jsonb","2916f972b030"],["vsat_my_counselling","","dee2d083d16b"],["vsat_my_interview","","4adc60ff37f9"],["vsat_offer_extend","p jsonb","30c103b6fa16"],["vsat_offer_letter","p jsonb","4eda5ecdc47b"],["vsat_offer_notice_done","p jsonb","74cc2e1f7b8e"],["vsat_offer_notices_claim","p jsonb","d7ce6fc69ea6"],["vsat_offers_release","p jsonb","9d441040fdf8"],["vsat_offline_date_add","p jsonb","1bca3ed79b04"],["vsat_offline_date_remove","p jsonb","90a8049a3e15"],["vsat_offline_dates_list","p jsonb","ee90b50fc34f"],["vsat_profile_get","p jsonb","3ef1e98c0dd9"],["vsat_profile_lookup","p jsonb","46b2dbedee3c"],["vsat_profile_start","p_application_id text","2c49233586e5"],["vsat_schedule_interviews_bulk","p jsonb","9a4f4f9de01f"],["vsat_select_for_pi","p jsonb","23c41963f1a8"],["vsat_set_attendance_bulk","p jsonb","d7085ce0134e"],["vsat_set_counselling_attendance","p jsonb","ee501554a492"],["vsat_set_counselling_mode","p jsonb","d86175e428c9"],["vsat_set_interview_attendance","p jsonb","99d3054808f6"],["vsat_settings_bands_set","p jsonb","1aebe34bbb90"],["vsat_stage_notice_done","p jsonb","f3ff6bd6909a"],["vsat_stage_notices_claim","p jsonb","64ca289b3fd1"],["vsat_submit_counselling","p jsonb","4abfd3a77844"],["vsat_submit_interview","p jsonb","bf8180831748"],["vsat_team_admin_list","","e17ed76d6b1f"],["wa_delivery_update","p_txn text, p_status text, p_reason text","cc2e8cc78210"],["zoom_finalize_event","p_event_id uuid","76b264e56ff2"]]$fp$::jsonb;
  s text; s2 text; n int; n2 int;
begin
  -- Q1 · every Release A migration is in the history
  begin
    select string_agg(x, ', ') into s from unnest(rel) x
     where not exists (select 1 from supabase_migrations.schema_migrations m where m.name = x);
    chk := 'Q1 all ' || array_length(rel, 1) || ' Release A migrations are in the history'; status := case when s is null then 'ok' else 'ROLLBACK' end;
    detail := coalesce('missing: ' || s, 'all found'); return next;
  exception when others then chk := 'Q1 history'; status := 'ROLLBACK'; detail := 'error: ' || sqlerrm; return next; end;

  -- Q2 · every function Release A creates or changes matches the rehearsal's fingerprint
  begin
    with want as (select e->>0 fn, e->>1 args, e->>2 md from jsonb_array_elements(fp_want) e),
         have as (select p.proname::text fn, pg_get_function_identity_arguments(p.oid) args, left(md5(pg_get_functiondef(p.oid)), 12) md
                    from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
                     and p.proname = any(select fn from want))
    select count(*), string_agg(w.fn || '(' || w.args || '): ' || coalesce(h.md, 'missing') || ' ≠ ' || w.md, '; ' order by w.fn)
      into n, s
      from want w left join have h on h.fn = w.fn and h.args = w.args
     where h.md is distinct from w.md;
    chk := 'Q2 ' || jsonb_array_length(fp_want) || ' functions match the expected fingerprints'; status := case when n = 0 then 'ok' else 'ROLLBACK' end;
    detail := case when n = 0 then 'all match' else n || ' differ: ' || left(s, 1800) end; return next;
  exception when others then chk := 'Q2 fingerprints'; status := 'ROLLBACK'; detail := 'error: ' || sqlerrm; return next; end;

  -- Q3 · the whole-number Percentile is back (0219) and the AI profile sends the real maximums (0220)
  begin
    s := pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure);
    select count(*) into n from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
       and pg_get_functiondef(p.oid) like '%VSAT Obtained Score (correct answers out of 50)%';
    chk := 'Q3 Percentile column rounds again; AI profile has no "out of 50" label';
    status := case when position($k$then 'public.vsat__sheet_pctl(am.exam_percentile)'$k$ in s) > 0
                        and position($k$jsonb_build_object('exam_percentile', public.vsat__sheet_pctl($k$ in s) > 0 and n = 0 then 'ok' else 'RERUN' end;
    detail := case when position('vsat__sheet_pctl' in s) > 0 then 'Percentile: rounded' else 'Percentile: NOT rounded (run 0219 again)' end
              || ' | old profile label in ' || n || ' function(s)' || case when n > 0 then ' (run 0220 again)' else '' end; return next;
  exception when others then chk := 'Q3 Percentile / profile'; status := 'RERUN'; detail := 'error: ' || sqlerrm; return next; end;

  -- Q4 · the offer jobs are scheduled
  begin
    execute $q$select count(*), string_agg(jobname || case when active then '' else ' (inactive)' end, ', ')
                 from cron.job where jobname in ('vsat-offer-lapse', 'vsat-offer-remind') and active$q$ into n, s;
    chk := 'Q4 offer jobs scheduled (vsat-offer-lapse, vsat-offer-remind)'; status := case when n = 2 then 'ok' else 'ROLLBACK' end;
    detail := coalesce(s, 'none'); return next;
  exception when others then chk := 'Q4 offer jobs'; status := 'ROLLBACK'; detail := 'error: ' || sqlerrm; return next; end;

  -- Q5 · security (0208): no locked function can be run without login; PeerPath admin = the admin role only
  begin
    select count(*), string_agg(b.sig, ', ') into n, s
      from public.sec_0208_backup b
     where b.kind = 'acl' and to_regprocedure(b.sig) is not null and has_function_privilege('anon', to_regprocedure(b.sig), 'execute');
    s2 := pg_get_functiondef('public.pp_is_admin()'::regprocedure);
    chk := 'Q5 locked functions closed to anonymous callers; pp_is_admin uses the admin role only';
    status := case when n = 0 and position('@vedam.org' in s2) = 0 then 'ok' else 'ROLLBACK' end;
    detail := n || ' open to anon' || coalesce(': ' || left(s, 500), '') || case when position('@vedam.org' in s2) > 0 then ' | pp_is_admin still checks @vedam.org' else '' end; return next;
  exception when others then chk := 'Q5 security'; status := 'ROLLBACK'; detail := 'error: ' || sqlerrm; return next; end;

  -- Q6 · none of the Release A email steps sends for real yet (runbook step 11 turns the interview steps on)
  begin
    select count(*), string_agg(c.step_key, ', ' order by c.step_key) into n, s
      from public.vsat_comm_steps c
     where c.step_key = any(steps) and c.enabled and coalesce(c.email_enabled, true) and not coalesce(c.test_mode, false);
    select count(*) into n2 from public.vsat_comm_steps c where c.step_key = any(steps);
    chk := 'Q6 Release A email steps are off or in test mode'; status := case when n = 0 then 'ok' else 'SWITCH OFF' end;
    detail := n2 || ' of ' || array_length(steps, 1) || ' steps present; live: ' || coalesce(s, 'none'); return next;
  exception when others then chk := 'Q6 email steps'; status := 'SWITCH OFF'; detail := 'error: ' || sqlerrm; return next; end;

  -- Q7 · counselling: the Override columns exist; rows 0217 moved (compare with P8)
  begin
    select count(*) into n from public.counselling_assignments c where c.override_pct is not null;
    chk := 'Q7 counselling Override columns present'; status := 'ok'; detail := n || ' override row(s) (P8 said how many to expect)'; return next;
  exception when others then chk := 'Q7 Override columns'; status := 'ROLLBACK'; detail := 'error: ' || sqlerrm; return next; end;
end $chk$;

select chk, status, detail from pg_temp.release_a_postcheck();
