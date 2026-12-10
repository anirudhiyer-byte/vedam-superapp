-- 0225 · Growth → Overview → Season Dashboard: Total Spend (for the Total Spend card and CPL / CPP / CPE)
--
-- Why: the Season Dashboard shows Total Leads, Paid Applications and Enrolments. The owner wants a fourth card,
--   Total Spend, and under the three cards the cost per lead (CPL), per paid application (CPP) and per enrolment (CPE).
--   The spend is already typed by the team in each marketing channel's Listing; this file only adds it up for the
--   dashboard's window. Nothing is stored.
--
-- What (owner decisions, 10 Dec 2026): Total Spend = the sum of the five channels below, for the dashboard's window
--   (From–To, or a campaign's campaign_start..campaign_end; the same window growth_season_counts uses):
--   • Ads          growth_ad_rows.spend of live rows whose Live Date is inside the window.
--   • Influencers  growth_infl_posts.cost of live rows whose Live Date is inside the window (Planned and Live posts,
--                  as the Influencer Listing adds them up).
--   • Vedantu      rows whose Live Date is inside the window: Video Spend + CPA × Payments (all time) — the row's
--                  "Total Spend" on the Vedantu Listing (growth__vd_attr).
--   • Telegram     Σ row CPL × the row's leads registered inside the window + Σ row CPA × the row's payments paid inside
--                  the window — the Telegram Performance rule for a period (growth__tgperf_people; a lead counts for a
--                  row only when it registered inside that row's VSAT dates).
--   • Consultants  Enrollment Spend + Sunstone Slab Spend of every live row. These have no date, so they are added
--                  whole whatever the window (as on Consultant Performance).
--   "Live row" = not in the Trash (deleted_at is null). A row with no Live Date (Ads / Influencers allow that) cannot
--   be placed in a window and is not counted. School Connect has no spend column: it adds nothing.
--   CPL / CPP / CPE and the two conversion percentages are worked out on screen from this total and the three counts
--   of growth_season_counts (src/lib/growth/season-spend.ts).
--
-- How (cost): one private helper growth__season_spend(from, to) → one line per channel; the public
--   growth_season_spend(p) checks the admin, reads the window with growth__season_window and returns the total and
--   the per-channel amounts. Roughly O(spend rows + leads of the Telegram / Vedantu UTMs); a few hundred rows.
--
-- New: growth__season_spend(date, date), growth_season_spend(jsonb).
-- Not changed: growth_season_counts, growth_season_drill, every growth__season_* helper, every channel function,
--   any table, RLS, grants. Helpers growth__admin, growth__keys, growth__season_window, growth__tgperf_people and
--   growth__vd_attr are called, not redefined.
--
-- Security: admin only (growth__admin → is_admin()), checked first inside the public function. SECURITY DEFINER,
--   search_path '', revoked from public / anon, granted to authenticated. The private helper is revoked from everyone
--   (also authenticated). Request: only from / to / campaign_id; unknown keys are refused. Read only.
--
-- Rollback: supabase/rollback/0225_growth_season_spend_down.sql
-- Tests:    supabase/tests/growth_season_spend.test.sql

-- ═══════════════════════════════ private helper: spend per channel for a window ═══════════════════════════════
create or replace function public.growth__season_spend(p_from date, p_to date)
returns table (channel text, amount numeric)
language sql stable security definer set search_path to '' as $fn$
  select 'ads'::text, coalesce(sum(a.spend), 0)::numeric
    from public.growth_ad_rows a
   where a.deleted_at is null and a.live_date between p_from and p_to
  union all
  select 'influencers', coalesce(sum(a.cost), 0)
    from public.growth_infl_posts a
   where a.deleted_at is null and a.live_date between p_from and p_to
  union all
  select 'vedantu', coalesce(sum(a.video_spend + a.cpa * t.payments_all), 0)
    from public.growth_vd_rows a
    join public.growth__vd_attr(false) t on t.id = a.id
   where a.deleted_at is null and a.live_date between p_from and p_to
  union all
  select 'telegram', coalesce(sum(r.cpl * m.leads + r.cpa * m.payments), 0)
    from public.growth_tg_rows r
    join (select x.row_id,
                 count(*) filter (where x.created_d between p_from and p_to) leads,
                 count(*) filter (where x.paid_d between p_from and p_to) payments
            from public.growth__tgperf_people(null, null) x
           group by x.row_id) m on m.row_id = r.id
   where r.deleted_at is null
  union all
  select 'consultants', coalesce(sum(a.enrollment_spend + a.slab_spend), 0)
    from public.growth_cons_rows a
   where a.deleted_at is null;
$fn$;

-- ═══════════════════════════════ public: the Total Spend of the dashboard's window ═══════════════════════════════
-- { from, to } or { campaign_id } → { spend, by_channel: {ads, influencers, vedantu, telegram, consultants}, from, to, locked, campaign }
create or replace function public.growth_season_spend(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare w record; v_by jsonb; v_total numeric;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['from', 'to', 'campaign_id']);
  select * into w from public.growth__season_window(p);
  select coalesce(jsonb_object_agg(s.channel, s.amount), '{}'::jsonb), coalesce(sum(s.amount), 0)
    into v_by, v_total
    from public.growth__season_spend(w.d_from, w.d_to) s;
  return jsonb_build_object('spend', v_total, 'by_channel', v_by,
                            'from', w.d_from, 'to', w.d_to, 'locked', w.locked, 'campaign', w.camp_name);
end $fn$;

-- ═══════════════════════════════ grants ═══════════════════════════════
revoke all on function public.growth__season_spend(date, date) from public, anon, authenticated;
revoke all on function public.growth_season_spend(jsonb)       from public, anon;
grant execute on function public.growth_season_spend(jsonb)    to authenticated;
