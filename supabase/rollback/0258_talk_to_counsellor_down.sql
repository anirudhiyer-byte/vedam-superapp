-- Rollback of 0258_talk_to_counsellor.sql (Talk to your Counsellor, Phase 1). STAGING FIRST.
-- Deploy order when rolling back: the web app first (it calls the ctc_* functions), then this.
--
-- Data note: this DROPS public.counsellor_requests with every request in it. Export the list first
-- (Growth → Calling → Callback Requests → Export CSV) if any of it is still needed.
-- crm_activity_log rows written by 0258 ('callback_requested', 'callback_status') stay: they are history.
-- pp_rate_limits keys 'ctc:<uid>' stay too; they expire on their own (1-hour window).

drop function if exists public.ctc_admin_set_status(jsonb);
drop function if exists public.ctc_admin_list(jsonb);
drop function if exists public.ctc_request_callback(jsonb);
drop function if exists public.ctc_my_request();
drop table if exists public.counsellor_requests;
