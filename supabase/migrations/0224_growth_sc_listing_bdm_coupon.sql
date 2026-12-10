-- 0224 · Growth → School Connect → Listing: the BDM's coupon fills in by itself (from Exam Center → Coupons)
--
-- Why: BDMs visit schools; each school session is one Listing row with its own UTM link
--   (utm_source=school connect, utm_medium=<school>, utm_campaign=<BDM>). Each BDM has coupon codes in
--   Exam Center → Coupons whose note reads "Offline Connect - <BDM name>". The owner wants the Listing row to show
--   that BDM's codes and how many of that row's students paid with them. The separate BDM Coupons page (0223) is
--   not wanted: it is removed here.
--
-- What, for a Listing row with NO typed coupon (a row with a typed coupon keeps 0222's rule, unchanged):
--   Coupon Code            = the codes of the row's BDM (comma list, by amount then code), shown as coupon_auto.
--   Applications (Coupon)  = students who paid the VSAT fee with one of those codes AND came from this row's UTM link.
--   Enrollments (Coupon)   = those of them whose application is approved.
--   • Row's BDM = the UTM campaign. It matches the coupon note's name with case, spaces and "-" ignored
--     ("shubham-raut" = "Shubham Raut"); a one-word campaign also matches the only BDM with that first name
--     ("yogesh" = "Yogesh Kumar"). Two BDMs with that first name → no match (no guessing).
--   • BDM coupon = vsat_coupons, coupon_type 'vsat', note starting "Offline Connect" (any of - – — : | after it).
--   • Student's UTM link = the School Connect UTM of their first Elevate push (partner_leads), else their own
--     sign-up UTM (profiles.utm_primary) when it is a School Connect UTM.
--   • A student counts once: their first paid VSAT-fee order with a BDM coupon, only with a vsat_payments row.
--     Staff (app__is_internal_email) and dummy leads are left out, as everywhere.
--   • Two rows with the same UTM: the row whose VSAT campaign holds the paid day, else the oldest row.
--   • A coupon student with no School Connect UTM cannot be put on any row (no school is known).
--
-- How (cost): new private helper growth__coupon_sc_auto(p_trash) → (id, codes, apps_coupon, enr_coupon), joined by
--   growth_sc_list. Coupons (few) and BDM-coupon orders (few) are read once; each such student looks up their own
--   partner_leads / profile by key. Roughly O(rows + coupon orders · pushes per student).
--
-- Changed: growth_sc_list (0222 text + coupon_auto, and the auto counts when the row has no typed coupon).
-- Removed: growth_sc_bdm_coupons (0223, the BDM Coupons page).
-- Not changed: growth_sc_rows, growth_sc_columns, save / bulk / import, growth__coupon_sc_counts (typed coupons),
--   vsat_coupons, payments, Elevate, Consultants, Season Dashboard.
--
-- Security: helper is SECURITY DEFINER, search_path '', not callable by public / anon / authenticated.
--   growth_sc_list keeps its admin check (growth__admin) and grants.
--
-- Deploy: code first (the new app works with the old database), then this migration.
-- Rollback: supabase/rollback/0224_growth_sc_listing_bdm_coupon_down.sql
-- Tests:    supabase/tests/growth_sc_listing_bdm_coupon.test.sql (growth_sc_coupon and growth_schoolconnect tests
--           must still pass)

drop function if exists public.growth_sc_bdm_coupons(jsonb);

-- ═══════════════════════════════ private helper: the BDM's coupon on a row ═══════════════════════════════
create or replace function public.growth__coupon_sc_auto(p_trash boolean)
returns table (id uuid, codes text, apps_coupon int, enr_coupon int)
language sql stable security definer set search_path to '' as $fn$
  with r as materialized (          -- rows in view with no typed coupon; BDM key = the UTM campaign
    select a.id, a.utm_key k, a.created_at, c.campaign_start s, c.campaign_end e,
           btrim(regexp_replace(lower(split_part(a.utm_key, '/', 3)), '[^a-z0-9]+', ' ', 'g')) bk
      from public.growth_sc_rows a
      left join public.vsat_campaigns c on c.id = public.growth__vd_campaign(a.live_date)
     where (a.deleted_at is not null) = p_trash and a.utm_key is not null
       and nullif(btrim(a.coupon_code), '') is null
  ), cp as materialized (           -- BDM coupons: note "Offline Connect - <name>"
    select v.code, v.amount, lower(btrim(v.code)) lc,
           btrim(regexp_replace(lower(regexp_replace(v.note, '^\s*offline\s*connect\s*[-–—:|]*\s*', '', 'i')),
                                '[^a-z0-9]+', ' ', 'g')) nk
      from public.vsat_coupons v
     where v.coupon_type = 'vsat' and nullif(btrim(v.code), '') is not null
       and v.note ~* '^\s*offline\s*connect'
  ), nm as (
    select distinct cp.nk from cp where cp.nk <> ''
  ), rb as materialized (           -- row → BDM: the same name, else the only BDM with that first name
    select r.id, r.k, r.created_at, r.s, r.e,
           coalesce((select nm.nk from nm where nm.nk = r.bk),
                    (select min(nm.nk) from nm
                      where position(' ' in r.bk) = 0 and split_part(nm.nk, ' ', 1) = r.bk
                     having count(*) = 1)) nk
      from r where r.bk <> ''
  ), st as materialized (           -- students who paid the VSAT fee with a BDM coupon, each once (first such order)
    select distinct on (o.lead_id) o.lead_id, cp.nk, (o.created_at at time zone 'Asia/Kolkata')::date d
      from public.vsat_payment_orders o
      join cp on cp.lc = lower(btrim(o.discount_coupon))
      join public.profiles p on p.id = o.lead_id
     where o.status = 'paid' and o.kind = 'vsat_fee'
       and exists (select 1 from public.vsat_payments vp where vp.lead_id = o.lead_id)
       and not public.app__is_internal_email(p.email)
       and coalesce(p.utm_campaign, '') <> 'zz_dummy_campaign'
       and lower(coalesce(p.utm_medium, '')) <> 'dummy'
     order by o.lead_id, o.created_at, o.cf_order_id
  ), sk as materialized (           -- the student's UTM: first Elevate push with a School Connect key, else own sign-up
    select st.lead_id, st.nk, st.d,
           coalesce(
             (select x.k from (select regexp_replace(public.vsat__norm_utm(public.utm_triple(pl.utm_source, pl.utm_medium, pl.utm_campaign)),
                                                     '^schoolconnect(/|$)', 'school connect\1') k, pl.created_at, pl.id
                                 from public.partner_leads pl where pl.claimed_by = st.lead_id) x
               where x.k ~ '^school connect(/|$)' order by x.created_at, x.id limit 1),
             (select f.k from (select regexp_replace(public.vsat__norm_utm(p.utm_primary), '^schoolconnect(/|$)', 'school connect\1') k
                                 from public.profiles p where p.id = st.lead_id) f
               where f.k ~ '^school connect(/|$)')) k
      from st
  ), own as (                       -- one row per student: same UTM + same BDM; the row whose campaign holds the day
    select distinct on (sk.lead_id) sk.lead_id, rb.id
      from sk join rb on rb.k = sk.k and rb.nk = sk.nk
     order by sk.lead_id, coalesce(sk.d between rb.s and rb.e, false) desc, rb.created_at, rb.id
  ), cnt as (
    select own.id, count(*)::int a,
           count(*) filter (where exists (select 1 from public.application_manager am
                                           where am.lead_id = own.lead_id and am.enrollment_stage = 'approved'))::int en
      from own group by own.id
  )
  select rb.id,
         (select string_agg(cp.code, ', ' order by cp.amount, cp.code) from cp where cp.nk = rb.nk),
         coalesce(cnt.a, 0), coalesce(cnt.en, 0)
    from rb left join cnt on cnt.id = rb.id
   where rb.nk is not null;
$fn$;

-- ═══════════════════════════════ changed: growth_sc_list ═══════════════════════════════
-- 0222 + coupon_auto; Applications / Enrollments (Coupon) = typed coupon's counts, else the BDM coupon's
create or replace function public.growth_sc_list(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_trash boolean; v_rows jsonb;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['view']);
  if coalesce(p->>'view', 'active') not in ('active', 'trash') then raise exception 'BAD_VALUE: view' using errcode = '22023'; end if;
  v_trash := coalesce(p->>'view', 'active') = 'trash';
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', r.id, 'channel', r.channel, 'live_link', r.live_link, 'utm_link', r.utm_link, 'live_date', r.live_date,
      'campaign_id', t.campaign_id, 'campaign', t.campaign, 'notes', r.notes, 'coupon_code', r.coupon_code, 'coupon_auto', ca.codes, 'extra', r.extra,
      'created_at', r.created_at, 'updated_at', r.updated_at, 'deleted_at', r.deleted_at, 'utm_key', t.utm_key,
      'signups', t.signups, 'leads', t.leads, 'applications', t.applications, 'payments', t.payments, 'enrollments', t.enrollments,
      'signups_all', t.signups_all, 'leads_all', t.leads_all, 'applications_all', t.applications_all,
      'payments_all', t.payments_all, 'enrollments_all', t.enrollments_all,
      'apps_coupon', coalesce(cc.apps_coupon, ca.apps_coupon, 0), 'enr_coupon', coalesce(cc.enr_coupon, ca.enr_coupon, 0))
      order by r.live_date desc, r.created_at, r.id), '[]'::jsonb)
    into v_rows
    from public.growth_sc_rows r
    join public.growth__sc_attr(v_trash) t on t.id = r.id
    left join public.growth__coupon_sc_counts(v_trash) cc on cc.id = r.id
    left join public.growth__coupon_sc_auto(v_trash) ca on ca.id = r.id;
  return jsonb_build_object(
    'rows', v_rows,
    'counts', jsonb_build_object('active', (select count(*) from public.growth_sc_rows where deleted_at is null),
                                 'trash',  (select count(*) from public.growth_sc_rows where deleted_at is not null)),
    'columns', coalesce((select jsonb_agg(jsonb_build_object('key', c.col_key, 'label', c.label, 'type', c.col_type,
        'required', c.required, 'standard', c.is_standard, 'hidden', c.is_hidden) order by c.display_order, c.created_at)
        from public.growth_sc_columns c where c.deleted_at is null), '[]'::jsonb));
end $fn$;

-- ═══════════════════════════════ grants ═══════════════════════════════
revoke all on function public.growth__coupon_sc_auto(boolean) from public, anon, authenticated;
revoke all on function public.growth_sc_list(jsonb)           from public, anon;
grant execute on function public.growth_sc_list(jsonb)        to authenticated;
