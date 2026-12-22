-- 0270 · VSAT → Offer Tracker (owner's request, 22 Dec 2026) — STAGING FIRST
--
-- Why: the team tracks offer conversion by hand (last year's "VSAT-13 Counselling conversion Tracker" sheet: offers
-- rolled out and paid per "last date to accept", acceptance % and ARPU). This gives the same numbers from Vedam One,
-- VSAT-wise and campus-wise.
--
-- What: vsat_offer_tracker(p) — read only, admins and admissions (admissions: their own campus + students with no
-- campus, the same rule as Counselling Evaluation, 0184). Request key: campus ('pune' | 'gurugram', optional).
--   Who is an offer: an application whose current stage is offer_sent, enrolled, offer_lapsed or offer_cancelled.
--   State of an offer:  paid      = stage enrolled, or the seat fee is approved (enrollment_stage 'approved')
--                       lapsed    = stage offer_lapsed (the last date passed without payment)
--                       cancelled = stage offer_cancelled, or offer_cancelled is true
--                       pending   = everything else; "payment started" = pending with enrollment_stage 'initiated'
--   Last date to accept = offer_expires_at, as an India date.
--   ARPU = programme fee of the campus (vsat_campus_settings) × (1 − scholarship %), the same formula as Counselling
--   Evaluation; scholarship % = the latest counselling form of the current attempt, else the offer's own %
--   (scholarship_percentage, what the offer was released with), else scholarship_pct_1.
--   Returns: cells — one row per VSAT × campus × last date, with counts and the fee sums the screen needs to roll the
--   cells up into "by last date", "by VSAT" and "by campus" with exact averages; list — one row per offer (≤ 1000).
--
-- Cost: vsat_pipeline is one row per application; the stage index finds the k offers → O(k), one call.
-- NOT changed: any table or data; no other function.
--
-- Rollback: supabase/rollback/0270_vsat_offer_tracker_down.sql
-- Tests:    supabase/tests/vsat_offer_tracker.test.sql

create or replace function public.vsat_offer_tracker(p jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $fn$
declare
  uid uuid := auth.uid(); f_admin boolean; f_adm boolean; f_adm_all boolean; adm_campuses text[];
  v_campus text; r jsonb;
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' then raise exception 'BAD_REQUEST' using errcode = '22023'; end if;
  perform public.vsat__check_keys(p, array['campus']);

  -- roles: admin, or admissions (campus-scoped) — the same check as Counselling Evaluation (0184)
  f_admin := coalesce(public.is_admin(), false);
  select bool_or(true), bool_or(t.campus is null), array_agg(t.campus) filter (where t.campus is not null)
    into f_adm, f_adm_all, adm_campuses
    from public.vsat_team t where t.user_id = uid and t.role = 'admissions' and t.active;
  f_adm := coalesce(f_adm, false); f_adm_all := coalesce(f_adm_all, false);
  if not (f_admin or f_adm) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;

  v_campus := public.vsat__txt(p, 'campus', 20, false);
  if v_campus is not null and v_campus not in ('pune', 'gurugram') then raise exception 'BAD_VALUE: campus' using errcode = '22023'; end if;

  with o as materialized (
    select vp.application_id, vp.stage, am.application_no, am.registered_name nm, am.exam_date_id,
           ed.label vsat, ed.exam_date, public.vsat__campus_key(am.campus_applied) campus, s.programme_fee fee,
           coalesce(ca.scholarship_pct, am.scholarship_percentage, am.scholarship_pct_1) pct,
           am.offer_released_at released, am.offer_expires_at expires,
           (am.offer_expires_at at time zone 'Asia/Kolkata')::date last_date,
           case when vp.stage = 'enrolled' or am.enrollment_stage = 'approved' then 'paid'
                when vp.stage = 'offer_lapsed' then 'lapsed'
                when vp.stage = 'offer_cancelled' or coalesce(am.offer_cancelled, false) then 'cancelled'
                when am.enrollment_stage = 'initiated' then 'payment_started'
                else 'pending' end state
      from public.vsat_pipeline vp
      join public.application_manager am on am.application_id = vp.application_id
      left join public.vsat_exam_dates ed on ed.id = am.exam_date_id
      left join public.vsat_campus_settings s on s.campus = public.vsat__campus_key(am.campus_applied)
      left join lateral (select c.scholarship_pct from public.counselling_assignments c
                          where c.application_id = vp.application_id and c.attempt_no = vp.attempt_no
                          order by c.created_at desc limit 1) ca on true
     where vp.stage in ('offer_sent', 'enrolled', 'offer_lapsed', 'offer_cancelled')
       and (v_campus is null or public.vsat__campus_key(am.campus_applied) = v_campus)
       and (f_admin or f_adm_all or public.vsat__campus_key(am.campus_applied) is null
            or public.vsat__campus_key(am.campus_applied) = any(adm_campuses))
  ), x as materialized (
    select o.*, case when o.fee is not null and o.pct is not null then round(o.fee * (1 - o.pct / 100)) end net from o
  )
  select jsonb_build_object(
    'campus', v_campus,
    'fees', (select coalesce(jsonb_object_agg(s.campus, s.programme_fee), '{}'::jsonb) from public.vsat_campus_settings s),
    'cells', (select coalesce(jsonb_agg(c order by c.last_date nulls last, c.exam_date nulls last, c.campus nulls last), '[]'::jsonb) from (
        select x.exam_date_id, max(x.vsat) vsat, max(x.exam_date) exam_date, x.campus, x.last_date,
               count(*) offers,
               count(*) filter (where x.state = 'paid') paid,
               count(*) filter (where x.state = 'lapsed') lapsed,
               count(*) filter (where x.state = 'cancelled') cancelled,
               count(*) filter (where x.state in ('pending', 'payment_started')) pending,
               count(*) filter (where x.state = 'payment_started') payment_started,
               coalesce(sum(x.net), 0) net_sum, count(x.net) net_n,
               coalesce(sum(x.net) filter (where x.state = 'paid'), 0) paid_net_sum, count(x.net) filter (where x.state = 'paid') paid_net_n
          from x group by x.exam_date_id, x.campus, x.last_date) c),
    'list', (select coalesce(jsonb_agg(jsonb_build_object(
               'application_id', l.application_id, 'application_no', l.application_no, 'name', l.nm,
               'vsat', l.vsat, 'exam_date_id', l.exam_date_id, 'campus', l.campus, 'scholarship_pct', l.pct, 'fee', l.fee, 'net_fee', l.net,
               'released_at', l.released, 'expires_at', l.expires, 'last_date', l.last_date, 'state', l.state)
               order by l.last_date nulls last, l.nm), '[]'::jsonb)
               from (select * from x order by x.last_date nulls last, x.nm limit 1000) l)
  ) into r;
  return r;
end $fn$;
revoke all on function public.vsat_offer_tracker(jsonb) from public, anon;
grant execute on function public.vsat_offer_tracker(jsonb) to authenticated;

comment on function public.vsat_offer_tracker(jsonb) is
  '0270: VSAT → Offer Tracker. Offers by VSAT × campus × last date to accept: paid, lapsed, cancelled, pending, ARPU. Admin / admissions (campus) only.';
