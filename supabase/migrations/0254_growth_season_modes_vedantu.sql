-- 0254 · Growth → Season Dashboard → Online vs Offline: Telegram counts as Influencer, Vedantu gets its own bucket
--
-- Why (Ranita Ma'am, 17 Dec 2026, with the spend on the Online vs Offline chart):
--   • Telegram is part of Influencer Marketing.
--   • Vedantu is its own Online bucket.
--   Until now both fell into Organic (their source matched no bucket).
--
-- What changes (the 0226 / 0230 rule, otherwise unchanged):
--   • growth__season_mode_ids: a student who is not Offline goes to
--       influencer      source influencer(s), or UTM of a live Influencer post, or (new) source telegram, or UTM of a
--                       live Telegram row
--       paid_ads        unchanged
--       vedantu  (new)  source vedantu, or UTM of a live Vedantu row
--       other_products  unchanged
--       organic         everything else
--     Offline buckets, the BDM-coupon / Elevate proof and who is counted do not change. Telegram and Vedantu were
--     Online already (Organic), so Online / Offline totals and the Online / Offline funnels (0230) do not change.
--   • growth__season_modes: same body as 0230 (recreated because it reads the helper).
--   • growth_season_modes(p): 9 buckets in place of 8 (vedantu, Online, after paid_ads). Same keys, same checks.
--
-- Cost: two more UTM sets, built once per call like the Influencer / Ads ones (hash lookups): O(students + rows).
-- Security: unchanged. RPC checks growth__admin() first; SECURITY DEFINER, search_path ''. Private helpers revoked
--   from public / anon / authenticated; the RPC granted to authenticated only. Read only. Counts only.
-- Rollback: supabase/rollback/0254_growth_season_modes_vedantu_down.sql (puts back 0230's helper and 0226's RPC)
-- Tests:    supabase/tests/growth_season_modes_vedantu.test.sql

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
  ), tg as materialized (             -- 0254: leads whose UTM is the link of a live Telegram row (counted as Influencer)
    select distinct l.lead_id
      from public.growth__leads(coalesce((select array_agg(distinct k.k) from (select public.growth__utm_key(a.utm_link) k
                                            from public.growth_tg_rows a where a.deleted_at is null) k
                                           where k.k is not null), '{}'::text[])) l
  ), vd as materialized (             -- 0254: leads whose UTM is the link of a live Vedantu row (own bucket)
    select distinct l.lead_id
      from public.growth__leads(coalesce((select array_agg(distinct k.k) from (select public.growth__utm_key(a.utm_link) k
                                            from public.growth_vd_rows a where a.deleted_at is null) k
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
                  -- 0254: Telegram is part of Influencer Marketing
                  when c.src = 'telegram' or c.lead_id in (select tg.lead_id from tg) then 'influencer'
                  when c.src = 'paid' or c.lead_id in (select ads.lead_id from ads) then 'paid_ads'
                  -- 0254: Vedantu is its own Online bucket
                  when c.src = 'vedantu' or c.lead_id in (select vd.lead_id from vd) then 'vedantu'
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


-- ═══════════════════════════════ public: 9 buckets ═══════════════════════════════
create or replace function public.growth_season_modes(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare w record; v_rows jsonb; v_proof jsonb;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['from', 'to', 'campaign_id']);
  select * into w from public.growth__season_window(p);

  with m as materialized (
    select * from public.growth__season_modes(w.d_from, w.d_to, w.exam)
  ), k (ord, mode, bucket) as (
    values (1, 'online', 'influencer'), (2, 'online', 'paid_ads'), (3, 'online', 'vedantu'), (4, 'online', 'other_products'),
           (5, 'online', 'organic'),
           (6, 'offline', 'school_connect'), (7, 'offline', 'education_fair'), (8, 'offline', 'consultant'), (9, 'offline', 'other_offline')
  )
  select jsonb_agg(jsonb_build_object(
           'mode', k.mode, 'bucket', k.bucket,
           'leads',    coalesce((select m.n from m where m.stage = 'leads'    and m.bucket = k.bucket), 0),
           'paid',     coalesce((select m.n from m where m.stage = 'paid'     and m.bucket = k.bucket), 0),
           'enrolled', coalesce((select m.n from m where m.stage = 'enrolled' and m.bucket = k.bucket), 0)) order by k.ord),
         jsonb_build_object(
           'leads',    coalesce((select sum(m.by_proof) from m where m.stage = 'leads'), 0),
           'paid',     coalesce((select sum(m.by_proof) from m where m.stage = 'paid'), 0),
           'enrolled', coalesce((select sum(m.by_proof) from m where m.stage = 'enrolled'), 0))
    into v_rows, v_proof
    from k;

  return jsonb_build_object('buckets', v_rows, 'proof', v_proof,
                            'from', w.d_from, 'to', w.d_to, 'locked', w.locked, 'campaign', w.camp_name);
end $fn$;

-- ═══════════════════════════════ grants (as in 0226 / 0230) ═══════════════════════════════
revoke all on function public.growth__season_mode_ids(date, date, date) from public, anon, authenticated;
revoke all on function public.growth__season_modes(date, date, date)    from public, anon, authenticated;
revoke all on function public.growth_season_modes(jsonb)                from public, anon;
grant execute on function public.growth_season_modes(jsonb)             to authenticated;
