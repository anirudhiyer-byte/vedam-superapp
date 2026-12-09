-- 0213 · Growth · Season Dashboard: a new "Offline" category; an education-fair payment is Offline, not School Connect
--
-- Why (production, 9 Dec 2026): Elevate shows School Connect paid = 103 and counts education-fair paid forms in their
-- own section (1, Prayagraj fair). The Season Dashboard showed School Connect paid = 104, because 0201 reads EVERY
-- Elevate payment (provider 'partner') as School Connect. Decision (Ranita Ma'am, 9 Dec): education fair is not School
-- Connect; it goes into a new, larger category "Offline". Only the Season Dashboard changes; only education fair for now.
--
-- Rule (Season Dashboard only):
--   • growth__season_src (new, private, immutable): one name per category. A source that is, after lower-case + trim,
--       "schoolconnect"  → "school connect"   (0207, unchanged)
--       "education_fair" → "offline"          (0213)
--     anything else is returned as it is. An exact match, not a pattern. More offline sources can be added here later.
--   • An Elevate payment is still School Connect (0201) unless the source of that student's Elevate push (the prepaid
--     push first, then the latest) is an offline source: then it is "offline".
--   Applied in the same three places as 0207:
--     growth_season_sources      Leads donut
--     growth__season_rows        campaign_source of the Leads / Paid / Enrolments lists (the donut filter uses it)
--     growth_season_source_paid  Paid donut (paid source and lead source)
--   The screen label comes from sourceLabel(): "offline" → "Offline". No app code change is needed.
-- NOT changed: who is counted (growth__season_ids), the cards, growth_season_counts / growth_season_drill, the School
-- Connect module (0211), Insights, the Elevate intake, any table or data. Signatures and grants are unchanged.
--
-- Rollback: supabase/rollback/0213_growth_season_offline_down.sql (puts back the 0207 bodies, drops the helper)
-- Tests:    supabase/tests/growth_season_offline.test.sql

create or replace function public.growth__season_src(p_src text)
returns text
language sql
immutable
set search_path to ''
as $fn$
  select case lower(btrim(p_src))
           when 'schoolconnect'  then 'school connect'   -- 0207
           when 'education_fair' then 'offline'          -- 0213
           else p_src end;
$fn$;
revoke all on function public.growth__season_src(text) from public, anon, authenticated;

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

  with raw as (
    -- 1) group by the stored spelling, as 0196: one pass over the window's leads
    select nullif(left(lower(btrim(lm.utm_source)), 100), '') as source, count(*) as leads
      from public.lead_manager lm
     where lm.lead_id in (select i from public.growth__season_ids('leads', w.d_from, w.d_to, w.exam) i)
     group by 1
  ), s as (
    -- 2) one name per category (growth__season_src): "schoolconnect" is "school connect" (0207), "education_fair" is
    --    "offline" (0213). The rule runs on the few distinct sources, not on every lead.
    select public.growth__season_src(raw.source) as source,
           sum(raw.leads)::bigint as leads
      from raw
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

create or replace function public.growth__season_rows(p_kind text, p_from date, p_to date, p_exam date)
returns table (lead_id uuid, r jsonb)
language plpgsql stable security definer set search_path to '' as $fn$
begin
  if p_kind = 'leads' then
    return query
      select lm.lead_id, jsonb_build_object(
        'lead_id', lm.lead_id,
        'user_id', lm.public_id,
        'lead_stage', lm.lead_stage::text,
        'updated_at', to_char(lm.updated_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI:SS'),
        'campaign_name', lm.utm_campaign,
        'publisher_name', lm.publisher_name,
        'campaign_medium', lm.utm_medium,
        -- 0207 / 0213: one name per category (growth__season_src), so the donut's filter finds every lead
        'campaign_source', public.growth__season_src(lm.utm_source),
        'registered_name', lm.registered_name,
        'registered_email', lm.registered_email,
        'campus_preference', lm.campus_preference,
        'conversion_status', lm.conversion_status,
        'registered_mobile', lm.registered_mobile,
        'latest_traffic_channel', lm.latest_traffic_channel,
        'lead_verification_date', to_char(lm.lead_verification_date at time zone 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI:SS'),
        'user_registration_date', to_char(coalesce(lm.user_registration_date, lm.created_at) at time zone 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI:SS'),
        'primary_traffic_channel', lm.primary_traffic_channel,
        'latest_registration_date', to_char(lm.latest_registration_date at time zone 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI:SS'),
        'email_verification_status', lm.email_verification_status,
        'mobile_verification_status', lm.mobile_verification_status,
        'latest_registration_campaign', lm.latest_registration_campaign,
        'primary_registration_campaign', lm.primary_registration_campaign)
      from public.lead_manager lm
      where lm.lead_id in (select i from public.growth__season_ids('leads', p_from, p_to, p_exam) i);
  else
    return query
      with ps as (
        -- 0213: the source of each Elevate student's paid push (the prepaid one first, then the latest)
        select distinct on (pl.claimed_by) pl.claimed_by as lead_id, lower(btrim(pl.utm_source)) as src
          from public.partner_leads pl
         where pl.claimed_by is not null
         order by pl.claimed_by, pl.prepaid desc, pl.created_at desc, pl.id desc
      )
      select lm.lead_id, jsonb_build_object(
        'application_no', am.application_no,
        'lead_id', lm.lead_id,
        'registered_name', coalesce(am.registered_name, lm.registered_name),
        'registered_email', coalesce(am.registered_email, lm.registered_email),
        'registered_mobile', coalesce(am.registered_mobile, lm.registered_mobile),
        'registration_channel', lm.registration_channel,
        'user_registration_date', to_char(coalesce(lm.user_registration_date, lm.created_at) at time zone 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI:SS'),
        'email_verification_status', lm.email_verification_status,
        'lead_status', lm.lead_status,
        'lead_stage', lm.lead_stage::text,
        'enrolment_status', lm.enrolment_status,
        'conversion_status', coalesce(am.conversion_status, lm.conversion_status),
        'application_submitted', lm.application_submitted,
        'form_status', am.form_status,
        'application_stage', coalesce(am.application_stage_2::text, am.application_stage_1::text),
        'form_stage', coalesce(am.form_stage_2::text, am.form_stage_1::text),
        'current_stage', am.application_sub_stage,
        'campus_preference', coalesce(am.campus_applied, lm.campus_preference),
        'year_of_passing_class_12th', coalesce(am.class12_year, lm.passing_year),
        'class_12th_stream', coalesce(am.class_12_stream, lm.class_12_stream),
        'class_12th_year_of_passing_form', am.class12_year,
        'where_did_you_get_to_know_about_vedam', lm.source_hearabout,
        'exam_date', ed.exam_date::text,
        'exam_slot', to_char(ed.start_at at time zone 'Asia/Kolkata', 'HH24:MI') || '–' || to_char(ed.end_at at time zone 'Asia/Kolkata', 'HH24:MI'),
        'correspondence_country', coalesce(am.country, lm.registered_country),
        'correspondence_state', coalesce(am.state, lm.state),
        'correspondence_city', coalesce(am.city, lm.city),
        'traffic_channel', lm.primary_traffic_channel,
        'publisher_name', lm.publisher_name,
        -- 0201 / 0213: a payment made by Elevate (provider 'partner') counts as School Connect on the Paid list, unless
        -- Elevate pushed that student from an offline source (an education fair): then it is Offline
        'campaign_source', case when p_kind = 'paid' and coalesce(vp.partner, false)
                                     then case when public.growth__season_src(ps.src) = 'offline' then 'offline' else 'school connect' end
                                -- 0207 / 0213: one name per category
                                else public.growth__season_src(coalesce(am.primary_utm_source, lm.utm_source)) end,
        'campaign_medium', coalesce(am.primary_utm_medium, lm.utm_medium),
        'campaign_name', coalesce(am.primary_utm_campaign, lm.utm_campaign),
        'latest_registration_campaign', lm.latest_registration_campaign,
        'latest_registration_date', to_char(lm.latest_registration_date at time zone 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI:SS'),
        'sem_created_on', to_char(am.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI:SS'),
        'payment_amount', coalesce(vp.amount, am.payment_amount),
        'payment_status', am.payment_status,
        'payment_approved_date', to_char(coalesce(vp.paid_at, am.payment_approved_date) at time zone 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI:SS'),
        'seat_booking_amount', coalesce(am.seat_booking_amount, am.enrollment_amount),
        'seat_booking_amount_date', to_char(coalesce(am.seat_booking_amount_date, am.enrollment_paid_at) at time zone 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI:SS'),
        'updated_at', to_char(coalesce(am.last_updated_date, lm.updated_at) at time zone 'Asia/Kolkata', 'YYYY-MM-DD"T"HH24:MI:SS'))
      from public.lead_manager lm
      left join lateral (select a.* from public.application_manager a where a.lead_id = lm.lead_id
                          order by (a.enrollment_stage = 'approved') desc, a.last_updated_date desc nulls last limit 1) am on true
      left join public.vsat_exam_dates ed on ed.id = am.exam_date_id
      left join lateral (select min(x.paid_at) paid_at, (array_agg(x.amount order by x.paid_at))[1] amount,
                                bool_or(x.provider = 'partner') partner
                           from public.vsat_payments x where x.lead_id = lm.lead_id) vp on true
      left join ps on ps.lead_id = lm.lead_id
      where lm.lead_id in (select i from public.growth__season_ids(p_kind, p_from, p_to, p_exam) i);
  end if;
end $fn$;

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

  with ps as (
    -- 0213: the source of each Elevate student's paid push (same rule as growth__season_rows)
    select distinct on (pl.claimed_by) pl.claimed_by as lead_id, lower(btrim(pl.utm_source)) as src
      from public.partner_leads pl
     where pl.claimed_by is not null
     order by pl.claimed_by, pl.prepaid desc, pl.created_at desc, pl.id desc
  ), li as (
    select i as lead_id from public.growth__season_ids('leads', w.d_from, w.d_to, w.exam) i
  ), pi as (
    select i as lead_id from public.growth__season_ids('paid', w.d_from, w.d_to, w.exam) i
  ), l_raw as (
    select nullif(left(lower(btrim(lm.utm_source)), 100), '') as source, count(*) as leads
      from public.lead_manager lm
     where lm.lead_id in (select li.lead_id from li)
     group by 1
  ), l as (
    -- 0207 / 0213: one name per category (same two steps as growth_season_sources)
    select public.growth__season_src(l_raw.source) as source,
           sum(l_raw.leads)::bigint as leads
      from l_raw
     group by 1
  ), pr as (
    -- the Paid list's campaign_source (same rule as growth__season_rows): an Elevate payment (provider 'partner')
    -- is School Connect (0201), or Offline when Elevate pushed the student from an education fair (0213); otherwise
    -- the chosen application's primary_utm_source, else the lead's utm_source; one name per category (0207 / 0213)
    select lm.lead_id,
           case when exists (select 1 from public.vsat_payments x where x.lead_id = lm.lead_id and x.provider = 'partner')
                then case when public.growth__season_src(ps.src) = 'offline' then 'offline' else 'school connect' end
                else public.growth__season_src(n.app_source) end as source,
           public.growth__season_src(n.lead_source) as lead_source
      from public.lead_manager lm
      left join ps on ps.lead_id = lm.lead_id
      left join lateral (select a.primary_utm_source from public.application_manager a where a.lead_id = lm.lead_id
                          order by (a.enrollment_stage = 'approved') desc, a.last_updated_date desc nulls last limit 1) am on true
      cross join lateral (select nullif(left(lower(btrim(coalesce(am.primary_utm_source, lm.utm_source))), 100), '') as app_source,
                                 nullif(left(lower(btrim(lm.utm_source)), 100), '') as lead_source) n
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

revoke all on function public.growth_season_sources(jsonb) from public, anon;
grant execute on function public.growth_season_sources(jsonb) to authenticated;
revoke all on function public.growth__season_rows(text, date, date, date) from public, anon, authenticated;
revoke all on function public.growth_season_source_paid(jsonb) from public, anon;
grant execute on function public.growth_season_source_paid(jsonb) to authenticated;
