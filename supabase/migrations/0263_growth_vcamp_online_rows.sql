-- 0263 · Growth → VSAT Online Acq Report: EVERY row counts ONLINE students only (not just Achievement)
--
-- Why (owner, 19 Dec 2026): 0259 made only Achievement (paid) online. The six other rows still counted everyone, so on
--   production VSAT 2 (19 Dec IST) "Total leads" showed 819 (384 online) and "Yesterday's leads" 270 (69 online), and
--   the payment rows would count School Connect payments the day one arrives. In an Online report every row is online.
--
-- What: only growth__vcamp_data(uuid, date) changes (0259 body + these filters):
--   • the online students of the campaign window are read ONCE from growth__season_mode_ids(campaign_start, cut, null)
--     (stage 'paid' and stage 'leads', mode 'online'; the Season Dashboard's Online vs Offline rule, 0226 / 0230 / 0254);
--   • Achievement, Today's / Yesterday's / Last 3 days payments keep a paid row only when its student is online (paid);
--   • Today's / Yesterday's / Total leads keep a lead row only when its student is online (leads).
--   Why one call is enough: a student's mode comes from the student (UTM source, application source, BDM coupon,
--   Elevate payment), not from the window; and every row's window lies inside campaign_start .. cut (today / yesterday
--   / last 3 days are counted only when they are inside the campaign). Nothing else changes: the target, the windows,
--   the @vedam.org rule on leads, the campus split, the answer's keys.
--
-- Not changed: growth_vcamp_report (the RPC), growth__paid_rows, growth__lead_rows, growth__season_mode_ids, every
--   table, every other function, the screen.
-- Cost: the same single growth__season_mode_ids call 0259 made (now shared by all seven rows), then array lookups.
-- Security: unchanged. growth_vcamp_report checks growth__admin() first; growth__vcamp_data stays private
--   (SECURITY DEFINER, search_path '', revoked from public / anon / authenticated).
-- Rollback: supabase/rollback/0263_growth_vcamp_online_rows_down.sql (the 0259 body exactly)
-- Tests:    supabase/tests/growth_vcamp_online_rows.test.sql

-- the whole report for one campaign on one IST day (0259 body; every row filtered to online students)
create or replace function public.growth__vcamp_data(p_id uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  c public.vsat_campaigns%rowtype;
  zero constant jsonb := '{"total":0,"ggn":0,"pune":0,"other":0}';
  y date := p_today - 1;
  cut date; t3_from date; t3_to date; t3_ok boolean; today_in boolean; yday_in boolean;
  ach jsonb; tp jsonb; yp jsonb; l3 jsonb; tl jsonb; yl jsonb; al jsonb;
  on_paid uuid[]; on_leads uuid[];   -- 0263: the campaign's ONLINE students, per stage (built once)
begin
  select * into c from public.vsat_campaigns where id = p_id;
  if not found then raise exception 'NOT_FOUND' using errcode = '22023'; end if;

  -- the columns allow a campaign without dates (older rows); it has no window, so every number is 0
  if c.campaign_start is null or c.campaign_end is null then
    return jsonb_build_object(
      'campaign', jsonb_build_object('id', c.id, 'name', c.name, 'campaign_start', c.campaign_start, 'campaign_end', c.campaign_end,
                                     'application_target', coalesce(c.application_target, 0)),
      'today', p_today, 'over', false, 'last3_valid', false,
      'rows', jsonb_build_object('achievement', zero, 'today_pay', zero, 'yday_pay', zero, 'last3_pay', zero,
                                 'today_leads', zero, 'yday_leads', zero, 'total_leads', zero));
  end if;

  cut := least(p_today, c.campaign_end);
  today_in := p_today between c.campaign_start and c.campaign_end;
  yday_in := y between c.campaign_start and c.campaign_end;
  t3_from := greatest(p_today - 3, c.campaign_start);
  t3_to := least(y, c.campaign_end);
  t3_ok := t3_from <= t3_to and t3_from between c.campaign_start and c.campaign_end;

  -- 0263: EVERY row counts ONLINE students only (Season Dashboard Online vs Offline rule, growth__season_mode_ids, 0254).
  -- A student's mode does not depend on the window, and every row's window lies inside campaign_start .. cut, so one
  -- call over the campaign window gives the online students of each stage for all seven rows.
  select coalesce(array_agg(m.lead_id) filter (where m.stage = 'paid'), '{}'),
         coalesce(array_agg(m.lead_id) filter (where m.stage = 'leads'), '{}')
    into on_paid, on_leads
    from public.growth__season_mode_ids(c.campaign_start, cut, null) m
   where m.mode = 'online' and m.stage in ('paid', 'leads');

  select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                            'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
    into ach from public.growth__paid_rows(c.campaign_start, cut) r
   where r.lead_id = any(on_paid);
  tp := zero; yp := zero; l3 := zero; tl := zero; yl := zero;
  if today_in then
    select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                              'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
      into tp from public.growth__paid_rows(p_today, p_today) r where r.lead_id = any(on_paid);
    select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                              'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
      into tl from public.growth__lead_rows(p_today, p_today) r
     where (r.email is null or r.email not ilike '%@vedam.org') and r.lead_id = any(on_leads);
  end if;
  if yday_in then
    select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                              'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
      into yp from public.growth__paid_rows(y, y) r where r.lead_id = any(on_paid);
    select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                              'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
      into yl from public.growth__lead_rows(y, y) r
     where (r.email is null or r.email not ilike '%@vedam.org') and r.lead_id = any(on_leads);
  end if;
  if t3_ok then
    select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                              'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
      into l3 from public.growth__paid_rows(t3_from, t3_to) r where r.lead_id = any(on_paid);
  end if;
  select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                            'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
    into al from public.growth__lead_rows(c.campaign_start, cut) r
   where (r.email is null or r.email not ilike '%@vedam.org') and r.lead_id = any(on_leads);

  return jsonb_build_object(
    'campaign', jsonb_build_object('id', c.id, 'name', c.name, 'campaign_start', c.campaign_start, 'campaign_end', c.campaign_end,
                                   'application_target', coalesce(c.application_target, 0)),
    'today', p_today,
    'over', p_today > c.campaign_end,
    'last3_valid', t3_ok,
    'rows', jsonb_build_object('achievement', ach, 'today_pay', tp, 'yday_pay', yp, 'last3_pay', l3,
                               'today_leads', tl, 'yday_leads', yl, 'total_leads', al));
end $fn$;

revoke all on function public.growth__vcamp_data(uuid, date) from public, anon, authenticated;
