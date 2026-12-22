-- 0271 · VSAT → Offer Tracker: "as on date" report + refunds (owner's request, 22 Dec 2026) — STAGING FIRST
--
-- Why: the owner wants one collective report for a chosen date (not date-wise rows), with two ARPUs — one over the
-- offer letters (OLs) sent and one over the payments received — and refunds included. No refund was recorded anywhere
-- in Vedam One before this (see 0229), so this also adds a way to mark one.
--
-- What:
--   1. vsat_offer_refunds        — one row per application: refund requested / completed (amount, dates, note).
--      vsat_offer_refund_events  — append-only log of every refund action (who, when, what).
--      Both: RLS on, no policies, no grants — only the functions below touch them.
--      Not on application_manager on purpose: every update there fires trg_elevate_application (pushes the status to
--      the Elevate portal) and the audit trigger; a refund mark must not do that.
--   2. vsat_offer_refund(p) — staff action. Keys: application_id, action ('request' | 'complete' | 'withdraw'),
--      amount (complete only; default = the seat fee paid; never more than it), note (≤ 500).
--      Who: the same rule as releasing offers (vsat__can_manage: admin, or admissions for that campus / no campus).
--      Only for a paid offer (stage enrolled or seat fee approved). "Withdraw" removes a refund request; a completed
--      refund is final. Does NOT change the student's stage or any other table.
--   3. vsat_offer_report(p) — read only, admins and admissions (their campus + students with no campus), like 0270.
--      Keys: campus ('pune' | 'gurugram'), as_on ('YYYY-MM-DD', default today in India; not before 2024, not after today).
--      Everything is counted as it stood at the END of that India day:
--        OL sent           = offer released by then      (offer_released_at; else the 'released' offer event; else the
--                            stage history; an offer with none of these is returned as "undated", not counted)
--        payment received  = seat fee paid by then       (enrollment_paid_at; else the stage history to enrolled; else release)
--        refund requested / refunded = marked by then (vsat_offer_refunds)
--        cancelled / lapsed = by then (the offer event; lapsed falls back to the last date to accept)
--        pending           = everything else; "payment started" only when as_on is today (it has no time of its own)
--      ARPU (OL)   = campus programme fee × (1 − scholarship %), averaged over the OLs sent (formula of 0184 / 0270)
--      ARPU (Paid) = the same, averaged over payments received that were not refunded (a refund request still counts).
--      Returns: cells (one per VSAT × campus, with counts and fee sums so the screen rolls them up with exact
--      averages), list (≤ 1000 offers, with the refund fields the Refund button needs), undated (count).
--   vsat_offer_tracker (0270) is NOT changed; it stays for its tests and the rollback.
--
-- Cost: report — the offer-stage rows (k) + two indexed look-ups each (offer events, stage history: both have an
-- (application_id, created_at desc) index) → O(k log n), one call. Refund action — O(1), one locked pipeline row.
--
-- Rollback: supabase/rollback/0271_vsat_offer_report_refunds_down.sql (refuses to drop refund records that exist)
-- Tests:    supabase/tests/vsat_offer_report_refunds.test.sql

-- ═════════════ 1. tables ═════════════

create table if not exists public.vsat_offer_refunds (
  application_id text primary key references public.application_manager(application_id) on delete cascade,
  attempt_no     int,
  status         text not null check (status in ('requested', 'completed')),
  amount         numeric check (amount is null or (amount > 0 and amount <= 10000000)),
  requested_at   timestamptz not null default now(),
  completed_at   timestamptz,
  note           text check (note is null or char_length(note) <= 500),
  created_by     uuid,
  updated_by     uuid,
  updated_at     timestamptz not null default now(),
  constraint vsat_offer_refunds_done check ((status = 'completed') = (completed_at is not null)),
  constraint vsat_offer_refunds_amount check (status <> 'completed' or amount is not null)
);
alter table public.vsat_offer_refunds enable row level security;
revoke all on table public.vsat_offer_refunds from public, anon, authenticated;

create table if not exists public.vsat_offer_refund_events (
  id             bigint generated always as identity primary key,
  application_id text not null references public.application_manager(application_id) on delete cascade,
  attempt_no     int,
  action         text not null check (action in ('requested', 'completed', 'withdrawn')),
  amount         numeric,
  note           text check (note is null or char_length(note) <= 500),
  actor_id       uuid,
  created_at     timestamptz not null default now()
);
create index if not exists vsat_offer_refund_events_app_idx on public.vsat_offer_refund_events (application_id, created_at desc);
alter table public.vsat_offer_refund_events enable row level security;
revoke all on table public.vsat_offer_refund_events from public, anon, authenticated;

-- ═════════════ 2. staff action: mark a refund ═════════════

create or replace function public.vsat_offer_refund(p jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path to ''
as $fn$
declare
  uid uuid := auth.uid(); v_app text; v_action text; v_amount numeric; v_note text;
  v_stage text; v_attempt int; v_campus text; v_enrol text; v_paid numeric; v_flag text; rf public.vsat_offer_refunds; found_app boolean;
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' then raise exception 'BAD_REQUEST' using errcode = '22023'; end if;
  perform public.vsat__check_keys(p, array['application_id', 'action', 'amount', 'note']);
  -- staff only (before any look-up, so others learn nothing about the application)
  if not public.vsat__can_manage(null) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;

  v_app    := public.vsat__txt(p, 'application_id', 64, true);
  v_action := public.vsat__txt(p, 'action', 10, true);
  if v_action not in ('request', 'complete', 'withdraw') then raise exception 'BAD_VALUE: action' using errcode = '22023'; end if;
  v_amount := public.vsat__num(p, 'amount', 1, 10000000, false);
  if v_amount is not null and (v_action <> 'complete' or v_amount <> round(v_amount, 2)) then
    raise exception 'BAD_VALUE: amount' using errcode = '22023';
  end if;
  v_note := public.vsat__txt(p, 'note', 500, false);

  -- one refund action at a time per student: lock the pipeline row (the stage engine locks the same row)
  select vp.stage, vp.attempt_no into v_stage, v_attempt
    from public.vsat_pipeline vp where vp.application_id = v_app for update;
  select true, public.vsat__campus_key(am.campus_applied), am.enrollment_stage, am.enrollment_amount
    into found_app, v_campus, v_enrol, v_paid
    from public.application_manager am where am.application_id = v_app;
  if not coalesce(found_app, false) or v_stage is null then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if not public.vsat__can_manage(v_campus) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;

  select * into rf from public.vsat_offer_refunds r where r.application_id = v_app;

  if v_action in ('request', 'complete') and not (v_stage = 'enrolled' or v_enrol = 'approved') then
    raise exception 'NOT_PAID' using errcode = '22023';
  end if;

  if v_action = 'request' then
    if rf.application_id is not null then
      raise exception '%', case when rf.status = 'completed' then 'ALREADY_REFUNDED' else 'ALREADY_REQUESTED' end using errcode = '22023';
    end if;
    insert into public.vsat_offer_refunds (application_id, attempt_no, status, note, created_by, updated_by)
    values (v_app, v_attempt, 'requested', v_note, uid, uid)
    returning * into rf;

  elsif v_action = 'complete' then
    if rf.status = 'completed' then raise exception 'ALREADY_REFUNDED' using errcode = '22023'; end if;
    if v_paid is null then  -- older rows: the flat seat fee (server value, 0041)
      select f.value into v_flag from public.app_flags f where f.key = 'enrollment_fee';
      if v_flag ~ '^\d{1,8}(\.\d{1,2})?$' then v_paid := v_flag::numeric; end if;
    end if;
    v_amount := coalesce(v_amount, v_paid);
    if v_amount is null then raise exception 'BAD_VALUE: amount' using errcode = '22023'; end if;
    if v_paid is not null and v_amount > v_paid then raise exception 'AMOUNT_TOO_HIGH' using errcode = '22023'; end if;
    insert into public.vsat_offer_refunds as t (application_id, attempt_no, status, amount, completed_at, note, created_by, updated_by)
    values (v_app, v_attempt, 'completed', v_amount, now(), v_note, uid, uid)
    on conflict (application_id) do update
      set status = 'completed', amount = excluded.amount, completed_at = excluded.completed_at,
          note = coalesce(excluded.note, t.note), updated_by = uid, updated_at = now()
    returning * into rf;

  else -- withdraw a request
    if rf.application_id is null then raise exception 'NO_REFUND' using errcode = '22023'; end if;
    if rf.status = 'completed' then raise exception 'REFUND_DONE' using errcode = '22023'; end if;
    delete from public.vsat_offer_refunds r where r.application_id = v_app;
  end if;

  insert into public.vsat_offer_refund_events (application_id, attempt_no, action, amount, note, actor_id)
  values (v_app, v_attempt,
          case v_action when 'request' then 'requested' when 'complete' then 'completed' else 'withdrawn' end,
          case when v_action = 'complete' then v_amount end, v_note, uid);

  return jsonb_build_object(
    'application_id', v_app,
    'refund_status', case when v_action = 'withdraw' then null else rf.status end,
    'refund_amount', case when v_action = 'withdraw' then null else rf.amount end,
    'refund_requested_at', case when v_action = 'withdraw' then null else rf.requested_at end,
    'refunded_at', case when v_action = 'withdraw' then null else rf.completed_at end);
end $fn$;
revoke all on function public.vsat_offer_refund(jsonb) from public, anon;
grant execute on function public.vsat_offer_refund(jsonb) to authenticated;

comment on function public.vsat_offer_refund(jsonb) is
  '0271: mark a seat-fee refund (request / complete / withdraw a request) for a paid offer. Admin / admissions (campus). Logged in vsat_offer_refund_events.';

-- ═════════════ 3. the "as on date" report ═════════════

create or replace function public.vsat_offer_report(p jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $fn$
declare
  uid uuid := auth.uid(); f_admin boolean; f_adm boolean; f_adm_all boolean; adm_campuses text[];
  v_campus text; v_raw text; v_today date := (now() at time zone 'Asia/Kolkata')::date; v_on date; v_cut timestamptz; r jsonb;
begin
  if uid is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' then raise exception 'BAD_REQUEST' using errcode = '22023'; end if;
  perform public.vsat__check_keys(p, array['campus', 'as_on']);

  -- roles: admin, or admissions (campus-scoped) — the same check as 0270 / Counselling Evaluation (0184)
  f_admin := coalesce(public.is_admin(), false);
  select bool_or(true), bool_or(t.campus is null), array_agg(t.campus) filter (where t.campus is not null)
    into f_adm, f_adm_all, adm_campuses
    from public.vsat_team t where t.user_id = uid and t.role = 'admissions' and t.active;
  f_adm := coalesce(f_adm, false); f_adm_all := coalesce(f_adm_all, false);
  if not (f_admin or f_adm) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;

  v_campus := public.vsat__txt(p, 'campus', 20, false);
  if v_campus is not null and v_campus not in ('pune', 'gurugram') then raise exception 'BAD_VALUE: campus' using errcode = '22023'; end if;

  v_raw := public.vsat__txt(p, 'as_on', 10, false);
  if v_raw is null then
    v_on := v_today;
  else
    if v_raw !~ '^\d{4}-\d{2}-\d{2}$' then raise exception 'BAD_VALUE: as_on' using errcode = '22023'; end if;
    begin
      v_on := v_raw::date;
    exception when others then
      raise exception 'BAD_VALUE: as_on' using errcode = '22023';
    end;
    if v_on < date '2024-01-01' or v_on > v_today then raise exception 'BAD_VALUE: as_on' using errcode = '22023'; end if;
  end if;
  v_cut := (v_on + 1)::timestamp at time zone 'Asia/Kolkata';   -- the end of that India day

  with o as materialized (
    select vp.application_id, vp.stage, am.application_no, am.registered_name nm, am.exam_date_id,
           ed.label vsat, ed.exam_date, public.vsat__campus_key(am.campus_applied) campus, s.programme_fee fee,
           coalesce(ca.scholarship_pct, am.scholarship_percentage, am.scholarship_pct_1) pct,
           am.offer_expires_at expires, (am.offer_expires_at at time zone 'Asia/Kolkata')::date last_date,
           am.enrollment_stage, am.enrollment_amount,
           (vp.stage = 'enrolled' or am.enrollment_stage = 'approved') paid_now,
           coalesce(am.offer_released_at, ev.t_rel, sh.t_off) released,
           case when vp.stage = 'enrolled' or am.enrollment_stage = 'approved'
                then coalesce(am.enrollment_paid_at, sh.t_enr, am.offer_released_at, ev.t_rel, sh.t_off) end paid_t,
           case when vp.stage = 'offer_lapsed' then coalesce(ev.t_lap, am.offer_expires_at) end lapsed_t,
           case when vp.stage = 'offer_cancelled' or coalesce(am.offer_cancelled, false)
                then coalesce(ev.t_can, sh.t_can, am.offer_released_at, ev.t_rel, sh.t_off) end cancelled_t,
           rf.status rf_status, rf.amount rf_amount, rf.requested_at rf_req, rf.completed_at rf_done
      from public.vsat_pipeline vp
      join public.application_manager am on am.application_id = vp.application_id
      left join public.vsat_exam_dates ed on ed.id = am.exam_date_id
      left join public.vsat_campus_settings s on s.campus = public.vsat__campus_key(am.campus_applied)
      left join public.vsat_offer_refunds rf on rf.application_id = vp.application_id
      left join lateral (select c.scholarship_pct from public.counselling_assignments c
                          where c.application_id = vp.application_id and c.attempt_no = vp.attempt_no
                          order by c.created_at desc limit 1) ca on true
      left join lateral (select max(e.created_at) filter (where e.kind = 'released') t_rel,
                                max(e.created_at) filter (where e.kind = 'lapsed') t_lap,
                                max(e.created_at) filter (where e.kind = 'cancelled') t_can
                           from public.vsat_offer_events e where e.application_id = vp.application_id) ev on true
      left join lateral (select max(h.created_at) filter (where h.to_stage = 'offer_sent') t_off,
                                max(h.created_at) filter (where h.to_stage = 'enrolled') t_enr,
                                max(h.created_at) filter (where h.to_stage = 'offer_cancelled') t_can
                           from public.vsat_stage_history h where h.application_id = vp.application_id) sh on true
     where vp.stage in ('offer_sent', 'enrolled', 'offer_lapsed', 'offer_cancelled')
       and (v_campus is null or public.vsat__campus_key(am.campus_applied) = v_campus)
       and (f_admin or f_adm_all or public.vsat__campus_key(am.campus_applied) is null
            or public.vsat__campus_key(am.campus_applied) = any(adm_campuses))
  ), x as materialized (
    select o.*,
           case when o.fee is not null and o.pct is not null then round(o.fee * (1 - o.pct / 100)) end net,
           case when o.released is null then 'undated'
                when o.released >= v_cut then 'later'
                when o.paid_t < v_cut then
                  case when o.rf_done < v_cut then 'refunded' when o.rf_req < v_cut then 'refund_requested' else 'paid' end
                when o.cancelled_t < v_cut then 'cancelled'
                when o.lapsed_t < v_cut then 'lapsed'
                when v_on = v_today and o.enrollment_stage = 'initiated' then 'payment_started'
                else 'pending' end state
      from o
  ), y as (
    select * from x where x.state not in ('undated', 'later')
  )
  select jsonb_build_object(
    'campus', v_campus,
    'as_on', v_on,
    'today', v_today,
    'fees', (select coalesce(jsonb_object_agg(s.campus, s.programme_fee), '{}'::jsonb) from public.vsat_campus_settings s),
    'undated', (select count(*) from x where x.state = 'undated'),
    'cells', (select coalesce(jsonb_agg(c order by c.exam_date nulls last, c.vsat nulls last, c.campus nulls last), '[]'::jsonb) from (
        select y.exam_date_id, max(y.vsat) vsat, max(y.exam_date) exam_date, y.campus,
               count(*) offers,
               count(*) filter (where y.state in ('paid', 'refund_requested', 'refunded')) paid,
               count(*) filter (where y.state = 'refund_requested') refund_requested,
               count(*) filter (where y.state = 'refunded') refunded,
               coalesce(sum(y.rf_amount) filter (where y.state = 'refunded'), 0) refund_amount,
               count(*) filter (where y.state = 'lapsed') lapsed,
               count(*) filter (where y.state = 'cancelled') cancelled,
               count(*) filter (where y.state in ('pending', 'payment_started')) pending,
               count(*) filter (where y.state = 'payment_started') payment_started,
               coalesce(sum(y.net), 0) net_sum, count(y.net) net_n,
               coalesce(sum(y.net) filter (where y.state in ('paid', 'refund_requested')), 0) paid_net_sum,
               count(y.net) filter (where y.state in ('paid', 'refund_requested')) paid_net_n
          from y group by y.exam_date_id, y.campus) c),
    'list', (select coalesce(jsonb_agg(jsonb_build_object(
               'application_id', l.application_id, 'application_no', l.application_no, 'name', l.nm,
               'vsat', l.vsat, 'exam_date_id', l.exam_date_id, 'campus', l.campus, 'scholarship_pct', l.pct, 'fee', l.fee, 'net_fee', l.net,
               'released_at', l.released, 'expires_at', l.expires, 'last_date', l.last_date, 'paid_at', l.paid_t, 'state', l.state,
               'paid_now', l.paid_now, 'seat_fee', l.enrollment_amount,
               'refund_status', l.rf_status, 'refund_amount', l.rf_amount, 'refund_requested_at', l.rf_req, 'refunded_at', l.rf_done)
               order by l.last_date nulls last, l.nm), '[]'::jsonb)
               from (select * from y order by y.last_date nulls last, y.nm limit 1000) l)
  ) into r;
  return r;
end $fn$;
revoke all on function public.vsat_offer_report(jsonb) from public, anon;
grant execute on function public.vsat_offer_report(jsonb) to authenticated;

comment on function public.vsat_offer_report(jsonb) is
  '0271: VSAT → Offer Tracker as on a date: OLs sent, payments received, refunds, lapsed, cancelled, pending, ARPU (OL / Paid), per VSAT × campus. Admin / admissions (campus) only.';
