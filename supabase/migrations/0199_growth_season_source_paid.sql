-- 0199 · Growth · Season Dashboard: Leads → Paid by campaign source (admin only, read-only)
--
-- Numbers for the "Leads → Paid by source" bars next to the "Leads by campaign source" donut (0196).
-- One new function, nothing else changes: growth_season_counts, growth_season_drill, growth_season_sources and the
-- growth__season_* helpers are not touched.
--
-- public.growth_season_source_paid(p jsonb) → jsonb
--   Input: the same as growth_season_counts: {"from","to"} (IST dates) or {"campaign_id"}. Unknown keys refused.
--   Leads per source: exactly the donut (0196): the Total Leads card's leads (growth__season_ids('leads')), grouped by
--     lead_manager.utm_source lower-cased, trimmed, max 100 characters; empty → null ("No source").
--   Paid per source: exactly the Paid Applications card's leads (growth__season_ids('paid')), grouped by the value the
--     Paid list shows in its campaign_source column (growth__season_rows, 0110: the chosen application's
--     primary_utm_source, else lead_manager.utm_source), with the same lower / trim / 100 rule. So all paid together =
--     the Paid card, and a source's paid = the Paid list filtered to that source.
--   Order: leads desc, source asc (nulls last) = the donut's order. Sources returned: the first 100 by that order plus
--     every source that has paid; the rest (leads only) are summed in "rest".
--   paid_outside_window: paid leads whose sign-up is not in the leads window (Paid counts by first payment date, Leads by
--     sign-up date), so the UI can say so. paid_source_differs: paid leads whose list source differs from their lead's
--     utm_source (the donut's source). Counts only: no names, emails, phones or ids.
--
-- Security: admin only (growth__admin → is_admin()), checked inside. SECURITY DEFINER, search_path '',
-- revoked from public/anon, granted to authenticated.
--
-- Number: first merged to staging as 0198_growth_season_source_paid (applied on staging under that name, 3 Dec 2026).
-- Renumbered to 0199 because 0198_vsat_exam_booking_cutoff (PR #347) already ran on production. The function is
-- unchanged, so staging needs nothing; production gets it as 0199.
-- Rollback: supabase/rollback/0199_growth_season_source_paid_down.sql
-- Tests:    supabase/tests/growth_season_source_paid.test.sql

create or replace function public.growth_season_source_paid(p jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $fn$
declare
  w       record;
  v_out   jsonb;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['from', 'to', 'campaign_id']);
  select * into w from public.growth__season_window(p);

  with li as (
    select i as lead_id from public.growth__season_ids('leads', w.d_from, w.d_to, w.exam) i
  ), pi as (
    select i as lead_id from public.growth__season_ids('paid', w.d_from, w.d_to, w.exam) i
  ), l as (
    select nullif(left(lower(btrim(lm.utm_source)), 100), '') as source, count(*) as leads
      from public.lead_manager lm
     where lm.lead_id in (select li.lead_id from li)
     group by 1
  ), pr as (
    -- the Paid list's campaign_source (same application pick as growth__season_rows)
    select lm.lead_id,
           nullif(left(lower(btrim(coalesce(am.primary_utm_source, lm.utm_source))), 100), '') as source,
           nullif(left(lower(btrim(lm.utm_source)), 100), '') as lead_source
      from public.lead_manager lm
      left join lateral (select a.primary_utm_source from public.application_manager a where a.lead_id = lm.lead_id
                          order by (a.enrollment_stage = 'approved') desc, a.last_updated_date desc nulls last limit 1) am on true
     where lm.lead_id in (select pi.lead_id from pi)
  ), pg as (
    select pr.source, count(*) as paid from pr group by 1
  ), k as (
    select l.source from l union select pg.source from pg
  ), s as (
    select k.source,
           coalesce((select l.leads from l where l.source is not distinct from k.source), 0) as leads,
           coalesce((select pg.paid from pg where pg.source is not distinct from k.source), 0) as paid
      from k
  ), r as (
    select s.source, s.leads, s.paid, row_number() over (order by s.leads desc, s.source asc nulls last) as rn from s
  )
  select jsonb_build_object(
    'total_leads', coalesce((select sum(r.leads) from r), 0),
    'total_paid',  coalesce((select sum(r.paid) from r), 0),
    'sources', coalesce((select jsonb_agg(jsonb_build_object('source', r.source, 'leads', r.leads, 'paid', r.paid) order by r.rn)
                           from r where r.rn <= 100 or r.paid > 0), '[]'::jsonb),
    'rest', (select jsonb_build_object('sources', count(*), 'leads', coalesce(sum(r.leads), 0))
               from r where r.rn > 100 and r.paid = 0),
    'paid_outside_window', (select count(*) from pi where pi.lead_id not in (select li.lead_id from li)),
    'paid_source_differs', (select count(*) from pr where pr.source is distinct from pr.lead_source),
    'from', w.d_from, 'to', w.d_to, 'locked', w.locked, 'campaign', w.camp_name)
  into v_out;

  return v_out;
end $fn$;

comment on function public.growth_season_source_paid(jsonb) is
  'Season Dashboard: leads and paid per campaign source (leads = donut 0196, paid = Paid list source), same window and rule as growth_season_counts. Admins only. Counts only.';

revoke all on function public.growth_season_source_paid(jsonb) from public, anon;
grant execute on function public.growth_season_source_paid(jsonb) to authenticated;
