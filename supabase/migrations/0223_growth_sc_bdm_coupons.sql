-- 0223 · Growth → School Connect → BDM Coupons: how many students paid (and enrolled) with each BDM's coupon
--
-- Why: BDMs run School Connect sessions in schools. Each BDM has their own VSAT discount coupons, made by admins in
-- VSAT → Exam Center → Coupons with the note "Offline Connect - <BDM name>" (production 10 Dec 2026: 8 codes for
-- 4 BDMs, e.g. SRBDM500 / SRBDM750 for Shubham Raut). A BDM wants to know how many students came with their coupon.
-- Elevate pushes never carry a coupon (checked 10 Dec 2026: 0 of 668), so the only place the coupon is recorded is the
-- student's own VSAT-fee order on Vedam One (vsat_payment_orders.discount_coupon).
--
-- public.growth_sc_bdm_coupons(p jsonb) → jsonb, admin only, read only. Takes no request keys ({}).
--   BDM coupons  = vsat_coupons with coupon_type 'vsat' whose note starts with "Offline Connect" (any case/spaces).
--                  BDM name = the rest of the note after "Offline Connect" and a "-", "–", "—", ":" or "|".
--                  Codes of the same name (case and spaces ignored) are one BDM. No name → "(No name)".
--   Paid student = a VSAT-fee order (kind 'vsat_fee') with status 'paid' whose discount_coupon is one of those codes
--                  (case and outer spaces ignored), and the student has a vsat_payments row (the source of truth for
--                  "paid"). Each student once: their first such paid order (created_at, then cf_order_id) decides the
--                  coupon and the BDM. Staff (internal email) and dummy leads are left out, as everywhere in Growth.
--   Enrolled     = that student has an application with enrollment_stage 'approved'.
--   NOT the School Connect Listing rule of 0222: there is no "UTM first" step here. A BDM's coupon counts every paid
--   student who used it, also students that Elevate pushed or that sign up through a School Connect UTM link.
-- Returns {"bdms": [...], "students": [...]}:
--   bdms[]     key, bdm, paid, enrolled, codes[] (code, amount, discount_type, active, used_count, paid, enrolled);
--              most paid first, then by name. Every BDM coupon is listed, also one nobody used yet.
--   students[] bdm_key, bdm, coupon, user_id (public id), full_name, email, phone, paid_on (IST date), amount,
--              application_no, enrollment_stage (latest application), enrolled; newest payment first.
-- vsat_coupons.used_count is shown as it is (the Coupon Maker's counter) next to "paid", which is worked out here.
--
-- Nothing is written. No table, column, trigger or other function changes. Coupon Maker, payment code (vsat-fee.ts),
-- Elevate intake, the School Connect Listing / Performance (0222 coupon column included) are untouched.
-- Security: SECURITY DEFINER, search_path '', growth__admin() (NOT_SIGNED_IN / FORBIDDEN), unknown keys refused,
-- revoked from public/anon, granted to authenticated only.
--
-- Rollback: supabase/rollback/0223_growth_sc_bdm_coupons_down.sql (drops the function)
-- Tests:    supabase/tests/growth_sc_bdm_coupons.test.sql

create or replace function public.growth_sc_bdm_coupons(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_bdms jsonb; v_students jsonb;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array[]::text[]);

  with cp as materialized (          -- the BDM coupons
    select c.id, c.code, lower(btrim(c.code)) k, c.amount, c.discount_type, c.active, c.used_count, c.created_at,
           coalesce(nullif(btrim(regexp_replace(c.note, '^\s*offline\s*connect\s*[-–—:|]*\s*', '', 'i')), ''), '(No name)') bdm
      from public.vsat_coupons c
     where c.coupon_type = 'vsat' and c.code is not null and btrim(c.code) <> ''
       and c.note ~* '^\s*offline\s*connect'
  ), b as materialized (             -- one key per BDM name; the name as written on the oldest code
    select cp.*, lower(regexp_replace(cp.bdm, '\s+', ' ', 'g')) bkey,
           first_value(cp.bdm) over (partition by lower(regexp_replace(cp.bdm, '\s+', ' ', 'g')) order by cp.created_at, cp.code) bname
      from cp
  ), st as materialized (            -- paid students, each once (first paid order with a BDM coupon)
    select distinct on (o.lead_id) o.lead_id, lower(btrim(o.discount_coupon)) k, o.created_at, o.amount
      from public.vsat_payment_orders o
      join public.profiles pr on pr.id = o.lead_id
     where o.status = 'paid' and o.kind = 'vsat_fee'
       and lower(btrim(o.discount_coupon)) in (select b.k from b)
       and exists (select 1 from public.vsat_payments vp where vp.lead_id = o.lead_id)
       and not public.app__is_internal_email(pr.email)
       and coalesce(pr.utm_campaign, '') <> 'zz_dummy_campaign'
       and lower(coalesce(pr.utm_medium, '')) <> 'dummy'
     order by o.lead_id, o.created_at, o.cf_order_id
  ), s as materialized (             -- + their BDM and enrolment
    select st.*, b.bkey, b.bname, b.code,
           exists (select 1 from public.application_manager am
                    where am.lead_id = st.lead_id and am.enrollment_stage = 'approved') enrolled
      from st join b on b.k = st.k
  ), per_code as (
    select b.bkey, b.bname, b.code, b.amount, b.discount_type, b.active, b.used_count, b.created_at,
           (select count(*) from s where s.k = b.k)::int paid,
           (select count(*) from s where s.k = b.k and s.enrolled)::int enrolled
      from b
  ), per_bdm as (
    select pc.bkey, min(pc.bname) bname, sum(pc.paid)::int paid, sum(pc.enrolled)::int enrolled,
           jsonb_agg(jsonb_build_object('code', pc.code, 'amount', pc.amount, 'discount_type', pc.discount_type,
                                        'active', pc.active, 'used_count', pc.used_count,
                                        'paid', pc.paid, 'enrolled', pc.enrolled)
                     order by pc.amount, pc.code) codes
      from per_code pc group by pc.bkey
  )
  select coalesce(jsonb_agg(jsonb_build_object('key', x.bkey, 'bdm', x.bname, 'paid', x.paid, 'enrolled', x.enrolled,
                                               'codes', x.codes)
                            order by x.paid desc, lower(x.bname), x.bkey), '[]'::jsonb),
         coalesce((select jsonb_agg(jsonb_build_object(
                     'bdm_key', s.bkey, 'bdm', s.bname, 'coupon', s.code,
                     'user_id', pr.public_id, 'full_name', pr.full_name, 'email', pr.email, 'phone', pr.phone,
                     'paid_on', (s.created_at at time zone 'Asia/Kolkata')::date, 'amount', s.amount,
                     'application_no', am.application_no, 'enrollment_stage', am.enrollment_stage, 'enrolled', s.enrolled)
                     order by s.created_at desc, s.lead_id)
                     from s
                     join public.profiles pr on pr.id = s.lead_id
                     left join lateral (select a.application_no, a.enrollment_stage from public.application_manager a
                                         where a.lead_id = s.lead_id
                                         order by a.last_updated_date desc nulls last, a.created_at desc limit 1) am on true),
                  '[]'::jsonb)
    into v_bdms, v_students
    from per_bdm x;

  return jsonb_build_object('bdms', v_bdms, 'students', v_students);
end $fn$;

revoke all on function public.growth_sc_bdm_coupons(jsonb) from public, anon;
grant execute on function public.growth_sc_bdm_coupons(jsonb) to authenticated;
