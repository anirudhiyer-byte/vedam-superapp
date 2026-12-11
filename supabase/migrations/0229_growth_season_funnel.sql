-- 0229 · Growth → Overview → Season Dashboard: VSAT funnel (Leads → … → Total Seat Blocked)
--
-- Why: the owner wants one funnel chart at the bottom of the Season Dashboard (half width) that shows how many
--   students reach each step, Online + Offline together.
--
-- What (owner decisions, 11 Dec 2026):
--   Leads                       = the Total Leads card (growth__season_ids 'leads').
--   Paid Applications for VSAT  = the Paid Applications card (growth__season_ids 'paid').
--   Every later step follows THOSE paid students ("VSAT-wise": pick a VSAT campaign and you see that VSAT's
--   paid students move down the funnel). A student counts once, whatever the attempt (1st or 2nd).
--     VSAT Slot selected             an application with a VSAT exam date (application_manager.exam_date_id)
--     VSAT - Attempted by students   application_manager.exam_given
--     Selected for PI                the pipeline reached vsat_cleared or any later stage
--     Appeared for PI                the pipeline reached interviewed or any later stage (absent / not appeared don't count)
--     Selected for Counselling       the pipeline reached pi_cleared or any later stage
--     Appeared for Counselling       the pipeline reached counselled or any later stage
--     Total Seat Blocked             application_manager.enrollment_stage = 'approved' (the Enrolments card's rule)
--   "Reached" = the stage is the current pipeline stage or appears in vsat_stage_history.
--   A student who reached a step also counts in every step above it (owner: a skipped step still counts), so the
--   funnel never widens: e.g. an enrolled student with no exam date on record still counts as Slot selected.
--   Slot selected also counts the stages booked / eligible / vsat_not_appeared; Attempted also counts exam_taken /
--   vsat_not_cleared.
--   Total Seat Blocked after Refund: no refund is recorded anywhere in the database today, so it is returned
--   as null (the chart shows "—"). ARPU is left out on purpose (owner).
--
-- How (cost): one pass over the paid students of the window with index lookups into application_manager,
--   vsat_pipeline and vsat_stage_history: roughly O(paid students + their history rows).
--
-- New: growth__season_funnel(date, date, date), growth_season_funnel(jsonb).
-- Not changed: every existing function, table and RLS.
--
-- Security: admin only (growth__admin → is_admin()), checked first inside the public function. SECURITY DEFINER,
--   search_path '', revoked from public / anon, granted to authenticated. The private helper is revoked from everyone.
--   Request: only from / to / campaign_id; unknown keys are refused. Read only. The answer holds counts only.
--
-- Rollback: supabase/rollback/0229_growth_season_funnel_down.sql
-- Tests:    supabase/tests/growth_season_funnel.test.sql

-- ═══════════════════════════════ private helper: one count per step ═══════════════════════════════
create or replace function public.growth__season_funnel(p_from date, p_to date, p_exam date)
returns table (leads bigint, paid bigint, slot bigint, attempted bigint, pi_selected bigint, pi_appeared bigint,
               couns_selected bigint, couns_appeared bigint, seat_blocked bigint)
language sql stable security definer set search_path to '' as $fn$
  with paid as materialized (
    select distinct i lead_id from public.growth__season_ids('paid', p_from, p_to, p_exam) i
  ), app as materialized (            -- every application of those students
    select a.lead_id, a.application_id, a.exam_date_id, a.exam_given, a.enrollment_stage
      from public.application_manager a join paid on paid.lead_id = a.lead_id
  ), reach as materialized (          -- every pipeline stage those applications have ever been in
    select app.lead_id, p.stage s from app join public.vsat_pipeline p on p.application_id = app.application_id
    union
    select app.lead_id, h.to_stage from app join public.vsat_stage_history h on h.application_id = app.application_id
  ), st as (                          -- each step on its own
    select paid.lead_id,
      exists (select 1 from app where app.lead_id = paid.lead_id and app.exam_date_id is not null)
        or exists (select 1 from reach r where r.lead_id = paid.lead_id and r.s in ('booked', 'eligible', 'vsat_not_appeared')) slot,
      exists (select 1 from app where app.lead_id = paid.lead_id and app.exam_given)
        or exists (select 1 from reach r where r.lead_id = paid.lead_id and r.s in ('exam_taken', 'vsat_not_cleared')) attempted,
      exists (select 1 from reach r where r.lead_id = paid.lead_id and r.s in ('vsat_cleared', 'interview_scheduled', 'pi_not_appeared')) pi_selected,
      exists (select 1 from reach r where r.lead_id = paid.lead_id and r.s in ('interviewed', 'pi_not_cleared')) pi_appeared,
      exists (select 1 from reach r where r.lead_id = paid.lead_id and r.s in ('pi_cleared', 'counselling_scheduled', 'counselling_not_appeared')) couns_selected,
      exists (select 1 from reach r where r.lead_id = paid.lead_id and r.s in ('counselled', 'offer_sent', 'offer_lapsed', 'offer_cancelled',
                'seat_blocked', 'enrolled')) couns_appeared,
      exists (select 1 from app where app.lead_id = paid.lead_id and app.enrollment_stage = 'approved') seat_blocked
      from paid
  ), cum as (                         -- reached a step = this step or any step below it
    select st.lead_id, st.seat_blocked s9,
           st.seat_blocked or st.couns_appeared s8,
           st.seat_blocked or st.couns_appeared or st.couns_selected s7,
           st.seat_blocked or st.couns_appeared or st.couns_selected or st.pi_appeared s6,
           st.seat_blocked or st.couns_appeared or st.couns_selected or st.pi_appeared or st.pi_selected s5,
           st.seat_blocked or st.couns_appeared or st.couns_selected or st.pi_appeared or st.pi_selected or st.attempted s4,
           st.seat_blocked or st.couns_appeared or st.couns_selected or st.pi_appeared or st.pi_selected or st.attempted or st.slot s3
      from st
  )
  select (select count(*) from public.growth__season_ids('leads', p_from, p_to, p_exam))::bigint,
         count(*)::bigint,
         count(*) filter (where cum.s3)::bigint,
         count(*) filter (where cum.s4)::bigint,
         count(*) filter (where cum.s5)::bigint,
         count(*) filter (where cum.s6)::bigint,
         count(*) filter (where cum.s7)::bigint,
         count(*) filter (where cum.s8)::bigint,
         count(*) filter (where cum.s9)::bigint
    from cum;
$fn$;

-- ═══════════════════════════════ public: the funnel for the dashboard's window ═══════════════════════════════
-- { from, to } or { campaign_id } →
-- { steps: [ { step, n } × 10 ], from, to, locked, campaign }   (n is null for seat_blocked_after_refund)
create or replace function public.growth_season_funnel(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare w record; f record;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['from', 'to', 'campaign_id']);
  select * into w from public.growth__season_window(p);
  select * into f from public.growth__season_funnel(w.d_from, w.d_to, w.exam);

  return jsonb_build_object(
    'steps', jsonb_build_array(
      jsonb_build_object('step', 'leads',                    'n', f.leads),
      jsonb_build_object('step', 'paid',                     'n', f.paid),
      jsonb_build_object('step', 'slot',                     'n', f.slot),
      jsonb_build_object('step', 'attempted',                'n', f.attempted),
      jsonb_build_object('step', 'pi_selected',              'n', f.pi_selected),
      jsonb_build_object('step', 'pi_appeared',              'n', f.pi_appeared),
      jsonb_build_object('step', 'couns_selected',           'n', f.couns_selected),
      jsonb_build_object('step', 'couns_appeared',           'n', f.couns_appeared),
      jsonb_build_object('step', 'seat_blocked',             'n', f.seat_blocked),
      jsonb_build_object('step', 'seat_blocked_after_refund','n', null)),
    'from', w.d_from, 'to', w.d_to, 'locked', w.locked, 'campaign', w.camp_name);
end $fn$;

-- ═══════════════════════════════ grants ═══════════════════════════════
revoke all on function public.growth__season_funnel(date, date, date) from public, anon, authenticated;
revoke all on function public.growth_season_funnel(jsonb)             from public, anon;
grant execute on function public.growth_season_funnel(jsonb)          to authenticated;
