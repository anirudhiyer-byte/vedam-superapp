-- 0265 · Growth → VSAT Online Acq Report: "Source-wise performance (online)" table (staging first; production only
-- with the owner's OK). Read only. No table changes.
--
-- Why (owner, 21 Dec 2026): under the 7-row report the team wants the same ONLINE students split by source, with the
--   spend the app already stores, so CPL / CPP / CAC can be read per source.
--
-- What: one new RPC and four private helpers. Nothing that exists is changed.
--   growth_vcamp_sources(p)               {campaign_id?} → {campaign, today, window, rows[], total}; admin / growth only
--   growth__vcamp_sources_data(id, day)   the answer for one campaign on one IST day (tests pass a fixed day)
--   growth__vcamp_source_ids(from, to)    each student of the page, per stage, in exactly ONE source row
--   growth__vcamp_source_spend(from, to)  spend per source row, by the Season Dashboard spend rule (0256 / 0257)
--   growth__vcamp_product_leads(from, to) product sign-ups and MQL of the window (Total Leads / MQL Leads columns)
--
-- Who is counted (the students this page already counts, 0263):
--   leads     growth__lead_rows(start, cut), not @vedam.org, ONLINE at stage 'leads'   → sum = "Total leads (campaign window)"
--   paid      ONLINE at stage 'paid' (= growth__paid_rows(start, cut) ∩ online)         → sum = the Achievement card
--   enrolled  ONLINE at stage 'enrolled' (the Season Dashboard rule; this page did not show it before)
--   start = campaign_start, cut = least(today IST, campaign_end). Online / bucket come from growth__season_mode_ids
--   (0254), unchanged; as there, the bucket is decided per stage (lead source for leads, application source for paid /
--   enrolled), so one student can sit in different rows at different stages.
--
-- The source row inside each 0254 bucket (one row per student per stage; 0254's own order decides the bucket):
--   influencer      1. UTM = link of an Influencer post (not deleted) → 'instagram' / 'youtube' by the post's platform.
--                      Several posts with that link: a Live post first, then the earliest Live Date, then created, id.
--                   2. else UTM = link of a Telegram row (not deleted), or source telegram → 'telegram'
--                   3. else (source "influencer", no link matched) → 'infl_unmatched'
--   paid_ads        UTM = link of an Ads row (not deleted) → 'google' / 'meta' by the row's platform (earliest Live Date,
--                   then created, id); else (source "paid", no link matched) → 'ads_unmatched'
--   vedantu         'vedantu'
--   other_products  by source: 'college_predictor', 'codesprint', 'bootcamp', 'pyq'
--   organic         a referred friend (referral_invites.friend_user_id, invite not cancelled) → 'referral'; else 'organic'
--   ('infl_other' / 'ads_other' exist only for a platform outside today's CHECK lists, so sums can never lose a row.)
--
-- Spend (only what the app already stores; anything else is null → "—" on screen):
--   instagram / youtube   cost of the Live posts of that platform, Live Date in start .. cut      (sum = 'influencers')
--   google / meta         spend of the Ads rows of that platform, Live Date in start .. cut       (sum = 'ads')
--   vedantu, telegram     growth__season_spend(start, cut) as is
--   College Predictor / Codesprint / Bootcamp cost tables have no usable date, PYQs and Referral have no cost: null.
--
-- Total Leads / MQL Leads (product rows only): the product's sign-ups in the window and those that are MQL
--   (stream PCM / PCMB and 12th passing year 2026 / 2027): Bootcamp, Codesprint, PYQs by the dash_product_leads rule;
--   College Predictor by the 0012 rule (profile with utm_medium 'College Predictor'), profile created in the window.
--   These are product users, not NPF students, and are not part of the online split.
--
-- Cost: one growth__season_mode_ids call (as the report itself), one growth__leads call for all link keys (index lookup
--   per key), hash joins: O(students of the window + listing rows). Measured on staging: see the PR.
-- Security: the RPC checks growth__admin() first, refuses unknown keys and a bad id; SECURITY DEFINER, search_path '';
--   revoked from public / anon, granted to authenticated. Helpers revoked from public / anon / authenticated.
--   Counts and amounts only: no name, email or phone leaves the database.
-- Rollback: supabase/rollback/0265_growth_vcamp_sources_down.sql (drops the five functions; nothing else to restore)
-- Tests:    supabase/tests/growth_vcamp_sources.test.sql

-- ═══════════════════════════════ private: one source row per student per stage ═══════════════════════════════
create or replace function public.growth__vcamp_source_ids(p_from date, p_to date)
returns table (stage text, lead_id uuid, bucket text, src_row text)
language sql stable security definer set search_path to '' as $fn$
  with m as materialized (            -- online students of the window, per stage, with their 0254 bucket
    select x.stage, x.lead_id, x.bucket
      from public.growth__season_mode_ids(p_from, p_to, null) x
     where x.mode = 'online'
  ), pl as materialized (             -- the page's lead rows (0263): registered in the window, not @vedam.org
    select r.lead_id
      from public.growth__lead_rows(p_from, p_to) r
     where r.email is null or r.email not ilike '%@vedam.org'
  ), s as materialized (              -- the students this page counts
    select m.stage, m.lead_id, m.bucket
      from m
     where m.stage in ('paid', 'enrolled')
        or (m.stage = 'leads' and m.lead_id in (select pl.lead_id from pl))
  ), sr as materialized (             -- the source 0254 used at that stage (lead source for leads, application source after)
    select s.stage, s.lead_id,
           case when s.stage = 'leads'
                then regexp_replace(lower(coalesce(lm.utm_source, '')), '[^a-z0-9]+', '', 'g')
                else regexp_replace(lower(coalesce(am.primary_utm_source, lm.utm_source, '')), '[^a-z0-9]+', '', 'g') end src
      from s
      left join public.lead_manager lm on lm.lead_id = s.lead_id
      left join lateral (select a.primary_utm_source from public.application_manager a where a.lead_id = s.lead_id
                          order by (a.enrollment_stage = 'approved') desc, a.last_updated_date desc nulls last limit 1) am on true
     where s.bucket in ('influencer', 'other_products')
  ), rw as materialized (             -- the listing rows a UTM can match (not deleted), with their source row
    select 'infl'::text t, public.growth__utm_key(a.utm_link) k,
           case when a.platform ilike 'instagram%' then 'instagram'
                when a.platform ilike 'youtube%' then 'youtube' else 'infl_other' end sub,
           coalesce(a.live_status = 'Live', false) live, a.live_date d, a.created_at c, a.id
      from public.growth_infl_posts a where a.deleted_at is null
    union all
    select 'ads', public.growth__utm_key(a.utm_link),
           case lower(btrim(a.platform)) when 'google' then 'google' when 'meta' then 'meta' else 'ads_other' end,
           true, a.live_date, a.created_at, a.id
      from public.growth_ad_rows a where a.deleted_at is null
    union all
    select 'tg', public.growth__utm_key(a.utm_link), 'telegram', true, null::date, a.created_at, a.id
      from public.growth_tg_rows a where a.deleted_at is null
  ), lk as materialized (             -- leads behind those links (one call for all keys; same matcher as 0254)
    select l.lead_id, l.k
      from public.growth__leads(coalesce((select array_agg(distinct rw.k) from rw where rw.k is not null), '{}'::text[])) l
  ), hit as materialized (            -- per student: the Influencer post that wins, any Telegram row, the Ads row that wins
    select lk.lead_id,
           (array_agg(rw.sub order by rw.live desc, rw.d asc nulls last, rw.c, rw.id) filter (where rw.t = 'infl'))[1] infl_sub,
           coalesce(bool_or(rw.t = 'tg'), false) tg,
           (array_agg(rw.sub order by rw.d asc nulls last, rw.c, rw.id) filter (where rw.t = 'ads'))[1] ads_sub
      from lk join rw on rw.k = lk.k
     group by lk.lead_id
  )
  select s.stage, s.lead_id, s.bucket,
         case s.bucket
           when 'influencer' then coalesce(h.infl_sub,
                                           case when coalesce(h.tg, false) or sr.src = 'telegram' then 'telegram' else 'infl_unmatched' end)
           when 'paid_ads' then coalesce(h.ads_sub, 'ads_unmatched')
           when 'vedantu' then 'vedantu'
           when 'other_products' then case sr.src when 'collegepredictor' then 'college_predictor'
                                                  when 'codesprint' then 'codesprint'
                                                  when 'bootcamp' then 'bootcamp' else 'pyq' end
           else case when exists (select 1 from public.referral_invites i
                                   where i.friend_user_id = s.lead_id and i.status <> 'cancelled')
                     then 'referral' else 'organic' end
         end
    from s
    left join sr on sr.stage = s.stage and sr.lead_id = s.lead_id
    left join hit h on h.lead_id = s.lead_id;
$fn$;

-- ═══════════════════════════════ private: spend per source row (Season Dashboard rule) ═══════════════════════════════
create or replace function public.growth__vcamp_source_spend(p_from date, p_to date)
returns table (src_row text, amount numeric)
language sql stable security definer set search_path to '' as $fn$
  -- Influencers by platform: the 0257 rule (not deleted, Live Date in the window, Live posts only)
  select case when a.platform ilike 'instagram%' then 'instagram'
              when a.platform ilike 'youtube%' then 'youtube' else 'infl_other' end,
         coalesce(sum(a.cost), 0)::numeric
    from public.growth_infl_posts a
   where a.deleted_at is null and a.live_date between p_from and p_to and a.live_status = 'Live'
   group by 1
  union all
  -- Ads by platform: the 0256 rule (not deleted, Live Date in the window)
  select case lower(btrim(a.platform)) when 'google' then 'google' when 'meta' then 'meta' else 'ads_other' end,
         coalesce(sum(a.spend), 0)::numeric
    from public.growth_ad_rows a
   where a.deleted_at is null and a.live_date between p_from and p_to
   group by 1
  union all
  -- Vedantu and Telegram: the Season Dashboard's own numbers, as they are
  select s.channel, s.amount
    from public.growth__season_spend(p_from, p_to) s
   where s.channel in ('vedantu', 'telegram');
$fn$;

-- ═══════════════════════════════ private: product sign-ups and MQL of the window ═══════════════════════════════
create or replace function public.growth__vcamp_product_leads(p_from date, p_to date)
returns table (src_row text, total_leads bigint, mql bigint)
language sql stable security definer set search_path to '' as $fn$
  with w as (
    select (p_from::timestamp at time zone 'Asia/Kolkata') t0, ((p_to + 1)::timestamp at time zone 'Asia/Kolkata') t1
  ), reg as (                         -- the dash_product_leads rule: one line per product user who signed up in the window
    select distinct 'bootcamp'::text k, b.user_id
      from public.bootcamp_participation b, w
     where b.registered_at >= w.t0 and b.registered_at < w.t1
    union all
    select distinct 'pyq', a.user_id
      from public.pyq_attempts a, w
     where a.created_at >= w.t0 and a.created_at < w.t1
    union all
    select 'codesprint', cs.user_id
      from (select u.id user_id,
                   least(coalesce(en.enrolled_at, 'infinity'::timestamptz),
                         coalesce(vp.cs_registered_at, 'infinity'::timestamptz),
                         u.created_at) reg_at
              from auth.users u
              left join (select e.user_id, min(e.enrolled_at) enrolled_at from public.cs_enrollments e group by e.user_id) en on en.user_id = u.id
              left join public.vedam_one_profiles vp on vp.user_id = u.id
             where en.user_id is not null
                or vp.cs_registered is true
                or coalesce(u.raw_user_meta_data->>'landing_path', '') ilike '%codesprint%'
                or coalesce(u.raw_user_meta_data->>'utm_source', '')   ilike '%sprint%'
                or coalesce(u.raw_user_meta_data->>'utm_campaign', '') ilike '%sprint%') cs, w
     where cs.reg_at >= w.t0 and cs.reg_at < w.t1
  )
  select reg.k, count(*)::bigint,
         count(*) filter (where pr.stream in ('PCM', 'PCMB') and pr.grad_year in (2026, 2027))::bigint
    from reg
    left join public.profiles pr on pr.id = reg.user_id
   group by reg.k
  union all
  -- College Predictor (0012): a profile whose utm_medium is 'College Predictor'; MQL with the leads-table fallback
  select 'college_predictor', count(*)::bigint,
         count(*) filter (where coalesce(l.class_12_stream, p.stream) = any (array['PCM', 'PCMB'])
                            and coalesce(case when l.passing_year ~ '^\d{4}$' then l.passing_year::int end, p.grad_year)
                                = any (array[2026, 2027]))::bigint
    from public.profiles p
    left join public.leads l on l.public_id = p.public_id, w
   where p.utm_medium = 'College Predictor' and p.created_at >= w.t0 and p.created_at < w.t1;
$fn$;

-- ═══════════════════════════════ private: the table for one campaign on one IST day ═══════════════════════════════
create or replace function public.growth__vcamp_sources_data(p_id uuid, p_today date)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  c public.vsat_campaigns%rowtype;
  cut date; v_camp jsonb; v_rows jsonb; v_total jsonb;
begin
  select * into c from public.vsat_campaigns where id = p_id;
  if not found then raise exception 'NOT_FOUND' using errcode = '22023'; end if;
  v_camp := jsonb_build_object('id', c.id, 'name', c.name, 'campaign_start', c.campaign_start, 'campaign_end', c.campaign_end);

  -- a campaign without dates has no window (as in the report): no rows
  if c.campaign_start is null or c.campaign_end is null then
    return jsonb_build_object('campaign', v_camp, 'today', p_today, 'window', null, 'rows', '[]'::jsonb, 'total', null);
  end if;
  cut := least(p_today, c.campaign_end);   -- nothing dated after today (IST) counts

  with k (ord, key, has_spend, product, optional) as (values
      (1,  'instagram',         true,  false, false), (2,  'youtube',        true,  false, false),
      (3,  'infl_other',        true,  false, true),  (4,  'telegram',       true,  false, false),
      (5,  'infl_unmatched',    false, false, true),
      (6,  'google',            true,  false, false), (7,  'meta',           true,  false, false),
      (8,  'ads_other',         true,  false, true),  (9,  'ads_unmatched',  false, false, true),
      (10, 'vedantu',           true,  false, false),
      (11, 'college_predictor', false, true,  false), (12, 'codesprint',     false, true,  false),
      (13, 'bootcamp',          false, true,  false), (14, 'pyq',            false, true,  false),
      (15, 'referral',          false, false, false), (16, 'organic',        false, false, false)
  ), n as materialized (
    select i.src_row, count(*) filter (where i.stage = 'leads') leads, count(*) filter (where i.stage = 'paid') paid,
           count(*) filter (where i.stage = 'enrolled') enrolled
      from public.growth__vcamp_source_ids(c.campaign_start, cut) i
     group by i.src_row
  ), sp as materialized (
    select s.src_row, sum(s.amount) amount from public.growth__vcamp_source_spend(c.campaign_start, cut) s group by s.src_row
  ), pd as materialized (
    select d.src_row, d.total_leads, d.mql from public.growth__vcamp_product_leads(c.campaign_start, cut) d
  ), r as (
    select k.ord, k.key, k.has_spend, k.optional,
           coalesce(n.leads, 0) leads, coalesce(n.paid, 0) paid, coalesce(n.enrolled, 0) enrolled,
           case when k.has_spend then coalesce(sp.amount, 0) end spend,
           case when k.product then coalesce(pd.total_leads, 0) end total_leads,
           case when k.product then coalesce(pd.mql, 0) end mql
      from k
      left join n on n.src_row = k.key
      left join sp on sp.src_row = k.key
      left join pd on pd.src_row = k.key
  )
  select coalesce(jsonb_agg(jsonb_build_object(
             'key', r.key, 'total_leads', r.total_leads, 'mql', r.mql,
             'leads', r.leads, 'paid', r.paid, 'enrolled', r.enrolled, 'spend', r.spend) order by r.ord)
           filter (where not r.optional or r.leads + r.paid + r.enrolled > 0 or coalesce(r.spend, 0) > 0), '[]'::jsonb),
         jsonb_build_object(
           'total_leads', coalesce(sum(r.total_leads), 0), 'mql', coalesce(sum(r.mql), 0),
           'leads', coalesce(sum(r.leads), 0), 'paid', coalesce(sum(r.paid), 0), 'enrolled', coalesce(sum(r.enrolled), 0),
           'spend', coalesce(sum(r.spend), 0),
           -- the students of the rows that HAVE a spend: the Total row's CPL / CPP / CAC divide by these
           'spend_leads', coalesce(sum(r.leads) filter (where r.has_spend), 0),
           'spend_paid', coalesce(sum(r.paid) filter (where r.has_spend), 0),
           'spend_enrolled', coalesce(sum(r.enrolled) filter (where r.has_spend), 0))
    into v_rows, v_total
    from r;

  return jsonb_build_object(
    'campaign', v_camp, 'today', p_today,
    'window', jsonb_build_object('from', c.campaign_start, 'to', cut, 'open', cut >= c.campaign_start),
    'rows', v_rows, 'total', v_total);
end $fn$;

-- ═══════════════════════════════ public: the RPC ═══════════════════════════════
-- {campaign_id?} → {campaign, today, window, rows[], total}; no campaign_id → the report's default campaign
create or replace function public.growth_vcamp_sources(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
  v_id uuid;
begin
  perform public.growth__admin();
  p := coalesce(p, '{}'::jsonb);
  perform public.growth__keys(p, array['campaign_id']);
  if p ? 'campaign_id' and jsonb_typeof(p->'campaign_id') <> 'null' then
    if jsonb_typeof(p->'campaign_id') <> 'string' or char_length(p->>'campaign_id') > 64 then
      raise exception 'BAD_VALUE: campaign_id' using errcode = '22023';
    end if;
    begin v_id := (p->>'campaign_id')::uuid;
    exception when others then raise exception 'BAD_VALUE: campaign_id' using errcode = '22023'; end;
  else
    v_id := public.growth__vcamp_default(v_today);
    if v_id is null then return jsonb_build_object('campaign', null, 'today', v_today); end if;
  end if;
  return public.growth__vcamp_sources_data(v_id, v_today);
end $fn$;

-- ═══════════════════════════════ grants ═══════════════════════════════
revoke all on function public.growth__vcamp_source_ids(date, date)      from public, anon, authenticated;
revoke all on function public.growth__vcamp_source_spend(date, date)    from public, anon, authenticated;
revoke all on function public.growth__vcamp_product_leads(date, date)   from public, anon, authenticated;
revoke all on function public.growth__vcamp_sources_data(uuid, date)    from public, anon, authenticated;
revoke all on function public.growth_vcamp_sources(jsonb)               from public, anon;
grant execute on function public.growth_vcamp_sources(jsonb)            to authenticated;
