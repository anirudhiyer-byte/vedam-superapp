-- 0196 · Growth · Season Dashboard: Total Leads by campaign source (admin only, read-only)
--
-- Adds the numbers for the "Leads by campaign source" chart on Growth → Overview → Season Dashboard.
-- One new function, nothing else changes: no table, no existing function (growth_season_counts,
-- growth_season_drill, growth__season_ids …) is touched.
--
-- public.growth_season_sources(p jsonb) → jsonb
--   Input: the same as growth_season_counts: {"from","to"} (IST dates) or {"campaign_id"}. Unknown keys refused.
--   Who is counted: exactly the Total Leads card — growth__season_ids('leads', …) over growth__season_window(p).
--     So the sum of all sources always equals the card (internal @vedam.org / @vedamcoms.org leads are already
--     left out there, 0142).
--   Source = the list's campaign_source column (lead_manager.utm_source), lower-cased and trimmed so "Meta" and
--     "meta" are one source. Empty / missing → null ("No source").
--   Output: { "total": n, "sources": [ { "source": text|null, "leads": n } … ] (largest first, at most 100),
--             "rest": { "sources": n, "leads": n } (whatever did not fit in the 100),
--             "from", "to", "locked", "campaign" (same as growth_season_counts) }
--   Counts only: no names, emails, phones or ids.
--
-- Security: admin only (growth__admin → is_admin()), checked inside. SECURITY DEFINER, search_path '',
-- revoked from public/anon, granted to authenticated.
--
-- Rollback: supabase/rollback/0196_growth_season_sources_down.sql
-- Tests:    supabase/tests/growth_season_sources.test.sql

create or replace function public.growth_season_sources(p jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $fn$
declare
  w       record;
  v_total bigint;
  v_rows  jsonb;
  v_rest  jsonb;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['from', 'to', 'campaign_id']);
  select * into w from public.growth__season_window(p);

  with s as (
    select nullif(left(lower(btrim(lm.utm_source)), 100), '') as source, count(*) as leads
      from public.lead_manager lm
     where lm.lead_id in (select i from public.growth__season_ids('leads', w.d_from, w.d_to, w.exam) i)
     group by 1
  ), r as (
    select s.source, s.leads, row_number() over (order by s.leads desc, s.source asc nulls last) as rn
      from s
  )
  select coalesce(sum(r.leads), 0),
         coalesce(jsonb_agg(jsonb_build_object('source', r.source, 'leads', r.leads) order by r.rn) filter (where r.rn <= 100), '[]'::jsonb),
         jsonb_build_object('sources', count(*) filter (where r.rn > 100),
                            'leads', coalesce(sum(r.leads) filter (where r.rn > 100), 0))
    into v_total, v_rows, v_rest
    from r;

  return jsonb_build_object(
    'total', v_total, 'sources', v_rows, 'rest', v_rest,
    'from', w.d_from, 'to', w.d_to, 'locked', w.locked, 'campaign', w.camp_name);
end $fn$;

comment on function public.growth_season_sources(jsonb) is
  'Season Dashboard: Total Leads per campaign source (lead_manager.utm_source), same window and rule as growth_season_counts. Admins only. Counts only.';

revoke all on function public.growth_season_sources(jsonb) from public, anon;
grant execute on function public.growth_season_sources(jsonb) to authenticated;
