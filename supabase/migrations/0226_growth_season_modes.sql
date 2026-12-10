-- 0226 · Growth → Overview → Season Dashboard: Online vs Offline (leads, paid applications, enrolments)
--
-- Why: the owner wants one chart under the two donuts that compares Offline with Online: how many leads came from
--   each side, how many of them paid and how many enrolled.
--
-- What (owner decisions, 11 Dec 2026). Every student of the three cards is put in exactly one bucket:
--   OFFLINE
--     school_connect   source "school connect" / "schoolconnect"
--     education_fair   source "education_fair" (the dashboard's "offline" category, 0213)
--     consultant       source "consultant" / "consultants"
--     other_offline    source "vsatoffline" (the offline brochure)
--     + UTM plus coupon: a student whose source is NOT one of the above is still Offline when there is proof that the
--       offline team brought them:
--         • they paid the VSAT fee with a BDM coupon (vsat_coupons note "Offline Connect …", as 0224), or
--         • their VSAT fee was paid through Elevate (vsat_payments.provider 'partner'; the dashboard already reads
--           that as School Connect, 0201 / 0213).
--       They go to school_connect, or to education_fair when Elevate pushed them from an education fair (0213).
--   ONLINE (everything that is not Offline)
--     influencer       source "influencer" / "influencers", or the lead's UTM is the UTM link of a live Influencer post
--     paid_ads         source "paid", or the lead's UTM is the UTM link of a live Ads row
--     other_products   source Code Sprint / Bootcamp / PYQ / College Predictor (any spelling: codesprint, code_sprint …)
--     organic          every other source and no source
--   Sources are compared after lower-case and with everything but letters and digits removed (so "Code Sprint",
--   "code_sprint" and "codesprint" are one name). An exact name, not a pattern.
--   Which source: the same one the dashboard's lists show for that stage — the lead's utm_source for Leads; the
--   application's primary_utm_source (else the lead's) for Paid Applications and Enrolments.
--   Who is counted: exactly the students of growth_season_counts (growth__season_ids), so the buckets of a stage add
--   up to its card.
--
-- How (cost): one private helper growth__season_modes(from, to, exam) → (stage, bucket, n, by_proof); the public
--   growth_season_modes(p) checks the admin, reads the window and returns all 8 buckets × 3 stages (zeros included).
--   Roughly O(students of the window + BDM-coupon orders); a few thousand rows at most.
--
-- New: growth__season_modes(date, date, date), growth_season_modes(jsonb).
-- Not changed: growth_season_counts / _drill / _sources / _source_paid / _spend, every helper, every table, RLS.
--
-- Security: admin only (growth__admin → is_admin()), checked first inside the public function. SECURITY DEFINER,
--   search_path '', revoked from public / anon, granted to authenticated. The private helper is revoked from everyone.
--   Request: only from / to / campaign_id; unknown keys are refused. Read only. The answer holds counts only.
--
-- Rollback: supabase/rollback/0226_growth_season_modes_down.sql
-- Tests:    supabase/tests/growth_season_modes.test.sql

-- ═══════════════════════════════ private helper: one line per stage and bucket ═══════════════════════════════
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

-- ═══════════════════════════════ public: Online vs Offline for the dashboard's window ═══════════════════════════════
-- { from, to } or { campaign_id } →
-- { buckets: [ { mode, bucket, leads, paid, enrolled } × 8 ], proof: { leads, paid, enrolled }, from, to, locked, campaign }
-- proof = students counted as Offline only because of a BDM coupon or an Elevate payment (their source is not offline)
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
    values (1, 'online', 'influencer'), (2, 'online', 'paid_ads'), (3, 'online', 'other_products'), (4, 'online', 'organic'),
           (5, 'offline', 'school_connect'), (6, 'offline', 'education_fair'), (7, 'offline', 'consultant'), (8, 'offline', 'other_offline')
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

-- ═══════════════════════════════ grants ═══════════════════════════════
revoke all on function public.growth__season_modes(date, date, date) from public, anon, authenticated;
revoke all on function public.growth_season_modes(jsonb)             from public, anon;
grant execute on function public.growth_season_modes(jsonb)          to authenticated;
