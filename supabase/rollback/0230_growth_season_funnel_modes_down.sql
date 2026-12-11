-- Rollback of 0230 · restores the funnel helper + RPC (0229) and growth__season_modes (0226) exactly,
-- then drops the two functions 0230 added.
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

drop function if exists public.growth__season_funnel(date, date, date, text);

create or replace function public.growth__season_modes(p_from date, p_to date, p_exam date)
returns table (stage text, bucket text, n bigint, by_proof bigint)
language sql stable security definer set search_path to '' as $fn$
  with ids as materialized (
    select 'leads'::text stage, i lead_id from public.growth__season_ids('leads', p_from, p_to, p_exam) i
    union all
    select 'paid', i from public.growth__season_ids('paid', p_from, p_to, p_exam) i
    union all
    select 'enrolled', i from public.growth__season_ids('enrolled', p_from, p_to, p_exam) i
  ), u as materialized (
    select distinct ids.lead_id from ids
  ), cp as materialized (             -- BDM coupons (0224): note "Offline Connect …"
    select lower(btrim(v.code)) lc
      from public.vsat_coupons v
     where v.coupon_type = 'vsat' and nullif(btrim(v.code), '') is not null
       and v.note ~* '^\s*offline\s*connect'
  ), st as materialized (             -- one line per student: the two sources and the proof of an offline sale
    select u.lead_id,
           regexp_replace(lower(coalesce(lm.utm_source, '')), '[^a-z0-9]+', '', 'g') lead_src,
           regexp_replace(lower(coalesce(am.primary_utm_source, lm.utm_source, '')), '[^a-z0-9]+', '', 'g') app_src,
           exists (select 1 from public.vsat_payments x where x.lead_id = u.lead_id and x.provider = 'partner') partner,
           exists (select 1 from public.vsat_payment_orders o join cp on cp.lc = lower(btrim(o.discount_coupon))
                    where o.lead_id = u.lead_id and o.status = 'paid' and o.kind = 'vsat_fee'
                      and exists (select 1 from public.vsat_payments vp where vp.lead_id = o.lead_id)) coupon,
           -- 0213: the source of the student's Elevate push (the prepaid one first, then the latest)
           (select regexp_replace(lower(coalesce(pl.utm_source, '')), '[^a-z0-9]+', '', 'g')
              from public.partner_leads pl where pl.claimed_by = u.lead_id
             order by pl.prepaid desc, pl.created_at desc, pl.id desc limit 1) push_src
      from u
      left join public.lead_manager lm on lm.lead_id = u.lead_id
      left join lateral (select a.primary_utm_source from public.application_manager a where a.lead_id = u.lead_id
                          order by (a.enrollment_stage = 'approved') desc, a.last_updated_date desc nulls last limit 1) am on true
  ), infl as materialized (           -- leads whose UTM is the link of a live Influencer post
    select distinct l.lead_id
      from public.growth__leads(coalesce((select array_agg(distinct k.k) from (select public.growth__utm_key(a.utm_link) k
                                            from public.growth_infl_posts a where a.deleted_at is null) k
                                           where k.k is not null), '{}'::text[])) l
  ), ads as materialized (            -- leads whose UTM is the link of a live Ads row
    select distinct l.lead_id
      from public.growth__leads(coalesce((select array_agg(distinct k.k) from (select public.growth__utm_key(a.utm_link) k
                                            from public.growth_ad_rows a where a.deleted_at is null) k
                                           where k.k is not null), '{}'::text[])) l
  ), c as (
    select ids.stage, ids.lead_id, f.src, st.partner, st.coupon, st.push_src,
           case when f.src in ('schoolconnect')              then 'school_connect'
                when f.src in ('educationfair', 'offline')   then 'education_fair'
                when f.src in ('consultant', 'consultants')  then 'consultant'
                when f.src in ('vsatoffline')                then 'other_offline'
           end by_src
      from ids
      join st on st.lead_id = ids.lead_id
      cross join lateral (select case when ids.stage = 'leads' then st.lead_src else st.app_src end src) f
  ), b as (
    select c.stage,
           coalesce(
             c.by_src,
             case when c.partner or c.coupon
                  then case when c.partner and c.push_src in ('educationfair', 'offline') then 'education_fair' else 'school_connect' end end,
             case when c.src in ('influencer', 'influencers') or c.lead_id in (select infl.lead_id from infl) then 'influencer'
                  when c.src = 'paid' or c.lead_id in (select ads.lead_id from ads) then 'paid_ads'
                  when c.src in ('codesprint', 'bootcamp', 'pyq', 'pyqs', 'collegepredictor') then 'other_products'
                  else 'organic' end) bucket,
           (c.by_src is null and (c.partner or c.coupon)) proof
      from c
  )
  select b.stage, b.bucket, count(*)::bigint, count(*) filter (where b.proof)::bigint
    from b group by b.stage, b.bucket;
$fn$;

drop function if exists public.growth__season_mode_ids(date, date, date);

revoke all on function public.growth__season_modes(date, date, date)  from public, anon, authenticated;
revoke all on function public.growth__season_funnel(date, date, date) from public, anon, authenticated;
revoke all on function public.growth_season_funnel(jsonb)             from public, anon;
grant execute on function public.growth_season_funnel(jsonb)          to authenticated;
