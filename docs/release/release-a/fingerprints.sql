-- Release A · FINGERPRINTS (read only) — run on the REHEARSAL database after every migration, then paste the result
-- into fp_want in postcheck.sql (it is the list release day must match). One row: a JSON list of
-- [function, identity arguments, first 12 characters of md5(pg_get_functiondef)] for every function Release A creates
-- or changes (163 names).

select coalesce(jsonb_agg(jsonb_build_array(p.proname, pg_get_function_identity_arguments(p.oid), left(md5(pg_get_functiondef(p.oid)), 12))
                          order by p.proname, pg_get_function_identity_arguments(p.oid)), '[]'::jsonb) as fp_want, count(*) as functions
  from pg_proc p
 where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
   and p.proname = any(array[
    'automation_matches', 'campaign_report_filtered', 'campaign_summary', 'comms_opt_out', 'cs_finalize_module',
    'email_click_by_addr', 'email_click_by_msgid', 'email_delivery_by_addr', 'email_delivery_update',
    'email_event_click', 'email_event_log', 'email_event_open', 'email_open_by_addr', 'email_open_by_msgid',
    'email_sent_last_24h', 'email_set_msgid', 'fn_app_save_step', 'fn_app_start', 'fn_app_submit',
    'fn_next_public_id', 'fn_signup_healthcheck', 'has_role', 'is_opted_out', 'pp_is_admin', 'preflight_signup_test',
    'rate_limit_hit', 'rate_limits_gc', 'refresh_bootcamp_participation', 'refresh_codesprint_participation',
    'reg_allowed', 'signup_conflict', 'source_columns', 'sync_event_view', 'vedam_one_dormant_days',
    'vedam_one_process_refresh_queue', 'vedam_one_recompute_dormancy', 'vedam_one_recompute_profile',
    'vedam_one_reconcile_all', 'vedam_one_refresh_profile', 'vsat__bands_check', 'vsat__bands_in_use',
    'vsat__bucket_args', 'vsat__bucket_arpu', 'vsat__bucket_cat', 'vsat__bucket_pct', 'vsat__bucket_pop',
    'vsat__bucket_viewer', 'vsat__calc_safe', 'vsat__counselling_notes_cols', 'vsat__cs_busy_until',
    'vsat__cs_drafts_clear', 'vsat__cs_eff_busy', 'vsat__cs_event', 'vsat__cs_schedule', 'vsat__cut_curve',
    'vsat__elig', 'vsat__exam_pct', 'vsat__exam_sheet_cols', 'vsat__grid', 'vsat__grid_catalog',
    'vsat__grid_virt_expr', 'vsat__interview_verdict', 'vsat__is_terminal_fail', 'vsat__iv_busy_until',
    'vsat__iv_drafts_clear', 'vsat__iv_dur', 'vsat__iv_eff_busy', 'vsat__iv_event', 'vsat__iv_ids',
    'vsat__iv_managed', 'vsat__iv_schedule', 'vsat__iv_ts', 'vsat__legacy_stage', 'vsat__move_checked',
    'vsat__offer_cols', 'vsat__offer_deadline', 'vsat__offer_release', 'vsat__offer_reminder_due',
    'vsat__offer_reminder_state', 'vsat__offers_lapse', 'vsat__offers_remind', 'vsat__on_enrollment',
    'vsat__on_offer_stage', 'vsat__on_stage_notice', 'vsat__proctoring_of', 'vsat__profile_fields',
    'vsat__profile_sections', 'vsat__retired_status_stage', 'vsat__scholarship_cols', 'vsat__section_marks',
    'vsat__sheet_pctl', 'vsat__stage_order', 'vsat__vps_calculated', 'vsat_assign_counsellor',
    'vsat_assign_interview', 'vsat_buckets_get', 'vsat_buckets_lock', 'vsat_buckets_preview', 'vsat_buckets_save',
    'vsat_buckets_suggest', 'vsat_calc_vps', 'vsat_cancel_counselling', 'vsat_cancel_interview',
    'vsat_counselling_analysis', 'vsat_counselling_attendance_apply', 'vsat_counselling_attendance_due',
    'vsat_counselling_draft_set', 'vsat_counselling_drafts_fill', 'vsat_counselling_drafts_send',
    'vsat_counselling_meet_retry', 'vsat_counselling_mode_staff', 'vsat_counselling_notes_get',
    'vsat_counselling_notes_set', 'vsat_counselling_notice_done', 'vsat_counselling_notices_claim',
    'vsat_counselling_plan', 'vsat_counselling_sync_claim', 'vsat_counselling_sync_release',
    'vsat_counsellor_zoom_list', 'vsat_counsellor_zoom_set', 'vsat_exam_analysis', 'vsat_exam_below_cutoff',
    'vsat_exam_raise', 'vsat_interview_analysis', 'vsat_interview_attendance_apply', 'vsat_interview_attendance_due',
    'vsat_interview_draft_set', 'vsat_interview_drafts_fill', 'vsat_interview_drafts_send',
    'vsat_interview_meet_retry', 'vsat_interview_notice_done', 'vsat_interview_notices_claim', 'vsat_interview_plan',
    'vsat_interview_set_verdicts', 'vsat_interview_sync_claim', 'vsat_interview_sync_release', 'vsat_my_counselling',
    'vsat_my_interview', 'vsat_offer_extend', 'vsat_offer_letter', 'vsat_offer_notice_done',
    'vsat_offer_notices_claim', 'vsat_offers_release', 'vsat_offline_date_add', 'vsat_offline_date_remove',
    'vsat_offline_dates_list', 'vsat_profile_get', 'vsat_profile_lookup', 'vsat_profile_start',
    'vsat_schedule_interviews_bulk', 'vsat_select_for_pi', 'vsat_set_attendance_bulk',
    'vsat_set_counselling_attendance', 'vsat_set_counselling_mode', 'vsat_set_interview_attendance',
    'vsat_settings_bands_set', 'vsat_stage_notice_done', 'vsat_stage_notices_claim', 'vsat_submit_counselling',
    'vsat_submit_interview', 'vsat_team_admin_list', 'wa_delivery_update', 'zoom_finalize_event']);
