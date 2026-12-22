-- 0273 · Growth → Season Dashboard: "Slot selected" on the Paid Applications card, opening VSAT Applications
--         (owner's request, 22 Dec 2026) — STAGING FIRST
--
-- Why: the owner wants the Paid Applications card to show how many of those paid students picked a VSAT slot, and
-- to open exactly those students in VSAT Applications.
--
-- What: growth_season_slot_apps(p) — read only. Request keys: from / to, or campaign_id (the same window as the
-- cards, growth__season_window). Access: growth__admin() (admin or Growth member), like every Season RPC.
--   Students  = the Paid Applications card's students (growth__season_ids 'paid') who reached the funnel's
--               "VSAT Slot selected" step (0229 / 0230): picked a VSAT date, or went further (exam, PI, counselling,
--               offer, seat). The same rule, written out once more; the tests compare it with growth__season_funnel
--               for many windows, so the card and the funnel can never disagree unnoticed.
--   Answer    = { from, to, campaign, locked, students, applications, application_ids, too_many }.
--               application_ids = those students' applications that are in the VSAT pipeline (what VSAT Applications
--               can show), sorted; null when there are more than 5000 (vsat__grid's own limit), too_many = true then.
-- The screen sends these ids to vsat_grid_list / export through the existing application_ids key (vsat__grid
-- unchanged). It never sends an empty list (vsat__grid treats an empty list as "no filter").
--
-- Cost: the paid set of the window (P students) + indexed look-ups per student (application_manager by lead_id,
-- vsat_pipeline by application_id, vsat_stage_history (application_id, created_at)) → O(P log n), one call.
-- NOT changed: any table, vsat__grid, the funnel, the Season cards.
--
-- Rollback: supabase/rollback/0273_growth_season_slot_apps_down.sql
-- Tests:    supabase/tests/growth_season_slot_apps.test.sql

create or replace function public.growth_season_slot_apps(p jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $fn$
declare w record; v_students int; v_apps int; v_ids text[];
begin
  perform public.growth__admin();
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' then raise exception 'BAD_REQUEST' using errcode = '22023'; end if;
  perform public.growth__keys(p, array['from', 'to', 'campaign_id']);
  select * into w from public.growth__season_window(p);

  with paid as materialized (          -- the Paid Applications card's students
    select distinct i lead_id from public.growth__season_ids('paid', w.d_from, w.d_to, w.exam) i
  ), app as materialized (             -- their applications
    select a.lead_id, a.application_id, a.exam_date_id, a.exam_given, a.enrollment_stage
      from public.application_manager a join paid on paid.lead_id = a.lead_id
  ), reach as materialized (           -- every pipeline stage those applications have ever been in
    select app.lead_id, vp.stage s from app join public.vsat_pipeline vp on vp.application_id = app.application_id
    union
    select app.lead_id, h.to_stage from app join public.vsat_stage_history h on h.application_id = app.application_id
  ), slot as materialized (            -- funnel step "VSAT Slot selected" (cumulative: this step or any below it)
    select paid.lead_id from paid
     where exists (select 1 from app where app.lead_id = paid.lead_id
                     and (app.exam_date_id is not null or app.exam_given or app.enrollment_stage = 'approved'))
        or exists (select 1 from reach r where r.lead_id = paid.lead_id and r.s in (
             'booked', 'eligible', 'vsat_not_appeared',                          -- slot
             'exam_taken', 'vsat_not_cleared',                                   -- attempted
             'vsat_cleared', 'interview_scheduled', 'pi_not_appeared',           -- selected for PI
             'interviewed', 'pi_not_cleared',                                    -- PI appeared
             'pi_cleared', 'counselling_scheduled', 'counselling_not_appeared',  -- selected for counselling
             'counselled', 'offer_sent', 'offer_lapsed', 'offer_cancelled', 'seat_blocked', 'enrolled'))
  ), shown as (                        -- what VSAT Applications can show: their applications in the pipeline
    select distinct app.application_id
      from slot join app on app.lead_id = slot.lead_id
      join public.vsat_pipeline vp on vp.application_id = app.application_id
  )
  select (select count(*) from slot), (select count(*) from shown),
         (select array_agg(s.application_id order by s.application_id) from shown s)
    into v_students, v_apps, v_ids;

  return jsonb_build_object(
    'from', w.d_from, 'to', w.d_to, 'campaign', w.camp_name, 'locked', w.locked,
    'students', v_students,
    'applications', v_apps,
    'application_ids', case when v_apps > 5000 then null else to_jsonb(coalesce(v_ids, '{}'::text[])) end,
    'too_many', v_apps > 5000);
end $fn$;
revoke all on function public.growth_season_slot_apps(jsonb) from public, anon;
grant execute on function public.growth_season_slot_apps(jsonb) to authenticated;

comment on function public.growth_season_slot_apps(jsonb) is
  '0273: Season Dashboard → Paid Applications card → Slot selected: the paid students of the window who reached the funnel''s slot step, and their VSAT Applications ids. Admin / Growth only.';
