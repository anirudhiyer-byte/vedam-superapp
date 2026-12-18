-- 0259 · Growth → VSAT Online Acq Report (was "VSAT Campaign Report"): Achievement counts ONLINE paid only
--
-- Why (owner, 18 Dec 2026): this report tracks online acquisition. The Achievement card and the "Achievement (paid)"
--   row must show only students who came online. Remaining and % follow from it (same campaign target).
--   On production VSAT 2 (18 Dec): 91 paid = 18 online + 73 offline (72 School Connect, 1 Education Fair).
--
-- What: only growth__vcamp_data(uuid, date) changes, and only its achievement query:
--   achievement = growth__paid_rows(start, cut) whose lead is 'online' in growth__season_mode_ids(start, cut, null),
--   stage 'paid' — the Season Dashboard's Online vs Offline rule (0226 / 0230 / 0254):
--     OFFLINE = source School Connect / Education Fair (or "offline") / Consultant / vsatoffline, or proof of an
--               offline sale (BDM "Offline Connect" coupon, or VSAT fee paid through Elevate = provider 'partner');
--     ONLINE  = everything else: Paid Ads, Influencer (+ Telegram), Vedantu, Other products, Organic.
--   Both helpers start from growth__season_ids('paid', start, cut, null), so online ⊆ the old achievement, and
--   online + offline = the old achievement. The campus split (GGN / Pune / other) is unchanged.
--   Not changed (owner): today / yesterday / last 3 days payments and the three lead rows still count everyone;
--   the target is the campaign's application_target as before. Same keys in the answer.
--
-- Not changed: growth_vcamp_report (the RPC), growth__paid_rows, growth__lead_rows, growth__season_mode_ids, every
--   table, every other function.
-- Cost: one growth__season_mode_ids call over the campaign window (the Season Dashboard makes the same call):
--   O(students of the window + UTM rows), a few thousand rows at most; built once (materialized), then a hash lookup.
-- Security: unchanged. growth_vcamp_report checks growth__admin() first; growth__vcamp_data stays private
--   (SECURITY DEFINER, search_path '', revoked from public / anon / authenticated).
-- Rollback: supabase/rollback/0259_growth_vcamp_online_achievement_down.sql (the 0116 body exactly)
-- Tests:    supabase/tests/growth_vcamp_online.test.sql (and growth_vcamp.test.sql still passes: its leads are organic)

-- the whole report for one campaign on one IST day (0116 body; only the achievement query changes)
create or replace function public.growth__vcamp_data(p_id uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  c public.vsat_campaigns%rowtype;
  zero constant jsonb := '{"total":0,"ggn":0,"pune":0,"other":0}';
  y date := p_today - 1;
  cut date; t3_from date; t3_to date; t3_ok boolean; today_in boolean; yday_in boolean;
  ach jsonb; tp jsonb; yp jsonb; l3 jsonb; tl jsonb; yl jsonb; al jsonb;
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

  -- 0259: achievement = ONLINE paid only (Season Dashboard Online vs Offline rule, growth__season_mode_ids, 0254)
  with online as materialized (
    select m.lead_id from public.growth__season_mode_ids(c.campaign_start, cut, null) m
     where m.stage = 'paid' and m.mode = 'online'
  )
  select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                            'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
    into ach from public.growth__paid_rows(c.campaign_start, cut) r
   where r.lead_id in (select online.lead_id from online);
  tp := zero; yp := zero; l3 := zero; tl := zero; yl := zero;
  if today_in then
    select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                              'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
      into tp from public.growth__paid_rows(p_today, p_today) r;
    select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                              'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
      into tl from public.growth__lead_rows(p_today, p_today) r where r.email is null or r.email not ilike '%@vedam.org';
  end if;
  if yday_in then
    select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                              'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
      into yp from public.growth__paid_rows(y, y) r;
    select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                              'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
      into yl from public.growth__lead_rows(y, y) r where r.email is null or r.email not ilike '%@vedam.org';
  end if;
  if t3_ok then
    select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                              'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
      into l3 from public.growth__paid_rows(t3_from, t3_to) r;
  end if;
  select jsonb_build_object('total', count(*), 'ggn', count(*) filter (where r.campus = 'GGN'),
                            'pune', count(*) filter (where r.campus = 'PUNE'), 'other', count(*) filter (where r.campus = 'OTHER'))
    into al from public.growth__lead_rows(c.campaign_start, cut) r where r.email is null or r.email not ilike '%@vedam.org';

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
