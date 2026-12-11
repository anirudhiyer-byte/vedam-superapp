-- 0230 · Growth → Season Dashboard: VSAT funnel for Online and for Offline
--
-- Why: the owner wants two more funnels beside the total one (11 Dec 2026): Online and Offline, side by side.
--   Owner decision: a student is Online or Offline by the same rule as the Online vs Offline card (0226), so
--   Online + Offline = the total funnel on every step, and Online / Offline Leads and Paid equal the card.
--   • Leads step: the 0226 "leads" stage (the lead's own source; a BDM coupon or Elevate payment makes it Offline).
--   • Paid and every step below: the 0226 "paid" stage (application source, then the same BDM coupon / Elevate
--     proof). The steps below Paid follow those paid students, exactly as in 0229.
--
-- What changes:
--   • New private growth__season_mode_ids(from, to, exam) → (stage, lead_id, bucket, mode, proof): the 0226 rule,
--     one row per student and stage. Its body is 0226's, unchanged, only keeping lead_id.
--   • growth__season_modes (0226) now counts the rows of growth__season_mode_ids, so the card and the funnels share
--     one rule. Its output does not change (checked on staging: same rows for several windows, and the 0226 tests pass).
--   • New growth__season_funnel(from, to, exam, p_mode) with p_mode 'online' | 'offline' | null (= both). The 0229
--     3-argument helper stays, as a wrapper with p_mode null: same numbers as 0229.
--   • growth_season_funnel(p) takes an optional "mode" key ('online' | 'offline'; anything else → BAD_VALUE: mode).
--     Its answer has the same shape as in 0229.
--
-- Cost: with a mode, the 0226 classification runs once for the window (as the Online vs Offline card does).
-- Security: unchanged pattern. Both RPCs check growth__admin(); every function is SECURITY DEFINER with search_path ''.
--   The private helpers are revoked from public, anon and authenticated; the RPC is granted to authenticated only.
-- Rollback: supabase/rollback/0230_growth_season_funnel_modes_down.sql (restores 0226 and 0229 exactly).
-- Tests:    supabase/tests/growth_season_funnel_modes.test.sql

-- ═══════════════════════════════ private: the 0226 rule, one row per student ═══════════════════════════════
create or replace function public.growth__season_mode_ids(p_from date, p_to date, p_exam date)
returns table (stage text, lead_id uuid, bucket text, mode text, proof boolean)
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
    select c.stage, c.lead_id,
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
  select b.stage, b.lead_id, b.bucket,
         case when b.bucket in ('school_connect', 'education_fair', 'consultant', 'other_offline') then 'offline' else 'online' end,
         b.proof
    from b;
$fn$;

-- ═══════════════════════════════ private: 0226 counts now read the helper (same output) ═══════════════════════════════
create or replace function public.growth__season_modes(p_from date, p_to date, p_exam date)
returns table (stage text, bucket text, n bigint, by_proof bigint)
language sql stable security definer set search_path to '' as $fn$
  select m.stage, m.bucket, count(*)::bigint, count(*) filter (where m.proof)::bigint
    from public.growth__season_mode_ids(p_from, p_to, p_exam) m
   group by m.stage, m.bucket;
$fn$;

-- ═══════════════════════════════ private: the funnel, for both or for one side ═══════════════════════════════
create or replace function public.growth__season_funnel(p_from date, p_to date, p_exam date, p_mode text)
returns table (leads bigint, paid bigint, slot bigint, attempted bigint, pi_selected bigint, pi_appeared bigint,
               couns_selected bigint, couns_appeared bigint, seat_blocked bigint)
language sql stable security definer set search_path to '' as $fn$
  with mi as materialized (            -- online / offline of each student (0226 rule); only read when a mode is asked
    select m.stage, m.lead_id from public.growth__season_mode_ids(p_from, p_to, p_exam) m
     where p_mode is not null and m.mode = p_mode and m.stage in ('leads', 'paid')
  ), paid as materialized (
    select distinct i lead_id from public.growth__season_ids('paid', p_from, p_to, p_exam) i
     where p_mode is null
    union
    select mi.lead_id from mi where mi.stage = 'paid'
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
  select (case when p_mode is null then (select count(*) from public.growth__season_ids('leads', p_from, p_to, p_exam))
               else (select count(*) from mi where mi.stage = 'leads') end)::bigint,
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

-- the 0229 signature stays: it is the funnel for both sides (same numbers as 0229)
create or replace function public.growth__season_funnel(p_from date, p_to date, p_exam date)
returns table (leads bigint, paid bigint, slot bigint, attempted bigint, pi_selected bigint, pi_appeared bigint,
               couns_selected bigint, couns_appeared bigint, seat_blocked bigint)
language sql stable security definer set search_path to '' as $fn$
  select * from public.growth__season_funnel(p_from, p_to, p_exam, null::text);
$fn$;

-- ═══════════════════════════════ public: the funnel RPC, with an optional mode ═══════════════════════════════
create or replace function public.growth_season_funnel(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare w record; f record; v_mode text;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['from', 'to', 'campaign_id', 'mode']);
  select * into w from public.growth__season_window(p);
  if p ? 'mode' and jsonb_typeof(p->'mode') <> 'null' then
    v_mode := case when jsonb_typeof(p->'mode') = 'string' then p->>'mode' end;
    if v_mode is null or v_mode not in ('online', 'offline') then raise exception 'BAD_VALUE: mode' using errcode = '22023'; end if;
  end if;
  select * into f from public.growth__season_funnel(w.d_from, w.d_to, w.exam, v_mode);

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
revoke all on function public.growth__season_mode_ids(date, date, date)      from public, anon, authenticated;
revoke all on function public.growth__season_modes(date, date, date)         from public, anon, authenticated;
revoke all on function public.growth__season_funnel(date, date, date, text)  from public, anon, authenticated;
revoke all on function public.growth__season_funnel(date, date, date)        from public, anon, authenticated;
revoke all on function public.growth_season_funnel(jsonb)                    from public, anon;
grant execute on function public.growth_season_funnel(jsonb)                 to authenticated;
