-- 0198 — VSAT: a "last date to book" for each VSAT date.
--
-- Why: VSAT-1 (3 Dec) must stop taking new bookings before its exam, and VSAT-2 (23 Dec) closes for booking on
-- 22 Dec. Until now a date stayed bookable for as long as it was enabled, and switching it off on exam day also
-- hides it from the students already booked on it (their Start button then opens at the slot start instead of
-- 15 minutes early, see src/lib/vsat/exam-window.ts).
--
--   vsat_exam_dates.booking_closes_at   null = no cut-off (the old behaviour).
--   vsat_exam_open_dates()              lists a date while it is enabled AND booking is still open, or when it is
--                                       the caller's own booked date (a booked student keeps seeing it). Each date
--                                       now also carries bookingClosesAt and bookingOpen.
--   vsat_exam_select_date(p)            BOOKING_CLOSED once booking_closes_at has passed. Re-picking the date you are
--                                       already booked on stays allowed. No staff bypass: the cut-off is the same for
--                                       everyone (staff still skip NOT_PAID as before).
--   vsat_exam_date_upsert(p)            accepts bookingClosesAt (ISO string; null or '' clears it; key absent =
--                                       unchanged). It may not be later than the exam end (BAD_BOOKING_CLOSE).
--   vsat_exam_dates_admin_list()        returns bookingClosesAt.
--
-- Data (which date closes when) is NOT set here: staff set it in Exam Center → Exam dates, per environment.
-- Grants: create or replace keeps the existing ACL (authenticated only, set in 0047 / 0165). Re-stated below.
-- Rollback: supabase/rollback/0198_vsat_exam_booking_cutoff_down.sql. Tests: supabase/tests/vsat_exam_booking_cutoff.test.sql.

alter table public.vsat_exam_dates add column if not exists booking_closes_at timestamptz;

comment on column public.vsat_exam_dates.booking_closes_at is
  'Last moment a student can book this VSAT date (0198). Null = bookable while enabled.';

-- ── student: bookable dates (+ the caller''s own booked date) ─────────────────────────────────────
create or replace function public.vsat_exam_open_dates()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare u uuid := auth.uid(); v jsonb; v_paid boolean; v_mine uuid;
begin
  if u is null then return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED'); end if;
  v_paid := exists (select 1 from public.vsat_payments vp where vp.lead_id = u);
  if not v_paid and not public.vsat_is_staff() then return jsonb_build_object('ok', false, 'code', 'NOT_PAID'); end if;
  select am.exam_date_id into v_mine from public.application_manager am where am.lead_id = u limit 1;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d.id, 'label', d.label, 'examDate', d.exam_date, 'startAt', d.start_at, 'endAt', d.end_at,
    'clickableFrom', d.start_at - make_interval(mins => d.clickable_lead_minutes),
    'bookingClosesAt', d.booking_closes_at,
    'bookingOpen', (d.booking_closes_at is null or now() < d.booking_closes_at)
  ) order by d.start_at), '[]'::jsonb) into v
  from public.vsat_exam_dates d
  where d.enabled = true
    and (d.booking_closes_at is null or now() < d.booking_closes_at or d.id = v_mine);
  return jsonb_build_object('ok', true, 'dates', v);
end $fn$;

-- ── student: book a date (refused once its booking has closed) ───────────────────────────────────
create or replace function public.vsat_exam_select_date(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  u uuid := auth.uid(); d public.vsat_exam_dates; v_app public.application_manager;
begin
  if u is null then return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED'); end if;
  if p is null or lower(coalesce(p->>'dateId','')) !~ c_uuid then return jsonb_build_object('ok', false, 'code', 'INVALID'); end if;
  select * into v_app from public.application_manager where lead_id = u limit 1;
  if v_app.application_id is null then return jsonb_build_object('ok', false, 'code', 'NOT_AN_APPLICANT'); end if;
  if not public.vsat_is_staff() and not exists (select 1 from public.vsat_payments vp where vp.lead_id = u) then return jsonb_build_object('ok', false, 'code', 'NOT_PAID'); end if;
  select * into d from public.vsat_exam_dates where id = (p->>'dateId')::uuid and enabled = true;
  if d.id is null then return jsonb_build_object('ok', false, 'code', 'DATE_UNAVAILABLE'); end if;
  if d.booking_closes_at is not null and now() >= d.booking_closes_at and d.id is distinct from v_app.exam_date_id then
    return jsonb_build_object('ok', false, 'code', 'BOOKING_CLOSED');
  end if;
  if d.capacity is not null and (select count(*) from public.application_manager am where am.exam_date_id = d.id and am.lead_id <> u) >= d.capacity then
    return jsonb_build_object('ok', false, 'code', 'DATE_FULL');
  end if;
  update public.application_manager set
    exam_date_id = d.id, application_stage_1 = 'slot_selected', vsat_slot_datetime_1 = d.start_at, last_updated_date = now()
  where lead_id = u;
  insert into public.crm_activity_log (entity_type, application_id, lead_id, action, stage_type, to_value, metadata, actor, path)
  values ('application', v_app.application_id, u, 'stage_change', 'application', 'slot_selected',
          jsonb_build_object('exam_date_id', d.id, 'test_id', d.wheebox_test_id), 'applicant', '/vsat/dashboard');
  return jsonb_build_object('ok', true, 'testId', d.wheebox_test_id, 'startAt', d.start_at, 'endAt', d.end_at);
end $fn$;

-- ── staff: create / edit a date (+ bookingClosesAt) ──────────────────────────────────────────────
create or replace function public.vsat_exam_date_upsert(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $function$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  k text; v_id uuid; v_start timestamptz; v_end timestamptz; v_who text; v_close timestamptz;
begin
  if not public.vsat_is_staff() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;
  if p is null or jsonb_typeof(p) <> 'object' or octet_length(p::text) > 8000 then
    return jsonb_build_object('ok', false, 'code', 'INVALID');
  end if;
  for k in select jsonb_object_keys(p) loop
    if k not in ('id','label','testId','testName','domainName','examDate','startAt','endAt','capacity','leadMinutes','bookingClosesAt') then
      return jsonb_build_object('ok', false, 'code', 'INVALID');
    end if;
  end loop;
  if jsonb_typeof(p->'label') is distinct from 'string' or jsonb_typeof(p->'testId') is distinct from 'string'
     or jsonb_typeof(p->'examDate') is distinct from 'string' or jsonb_typeof(p->'startAt') is distinct from 'string'
     or jsonb_typeof(p->'endAt') is distinct from 'string' then
    return jsonb_build_object('ok', false, 'code', 'INVALID');
  end if;
  if p ? 'bookingClosesAt' and jsonb_typeof(p->'bookingClosesAt') not in ('string', 'null') then
    return jsonb_build_object('ok', false, 'code', 'INVALID');
  end if;
  begin
    v_start := (p->>'startAt')::timestamptz; v_end := (p->>'endAt')::timestamptz;
    v_close := nullif(btrim(coalesce(p->>'bookingClosesAt', '')), '')::timestamptz;
  exception when others then return jsonb_build_object('ok', false, 'code', 'INVALID_DATE'); end;
  if v_end <= v_start then return jsonb_build_object('ok', false, 'code', 'BAD_WINDOW'); end if;
  if v_close is not null and v_close > v_end then return jsonb_build_object('ok', false, 'code', 'BAD_BOOKING_CLOSE'); end if;
  select coalesce(nullif(u.raw_user_meta_data->>'full_name',''), u.email) into v_who from auth.users u where u.id = auth.uid();
  if p ? 'id' and jsonb_typeof(p->'id') = 'string' then
    if lower(p->>'id') !~ c_uuid then return jsonb_build_object('ok', false, 'code', 'INVALID'); end if;
    v_id := (p->>'id')::uuid;
    update public.vsat_exam_dates set
      label = btrim(p->>'label'), wheebox_test_id = btrim(p->>'testId'),
      test_name = case when p ? 'testName' then nullif(btrim(p->>'testName'),'') else test_name end,
      domain_name = case when p ? 'domainName' then nullif(btrim(p->>'domainName'),'') else domain_name end,
      exam_date = (p->>'examDate')::date, start_at = v_start, end_at = v_end,
      capacity = case when jsonb_typeof(p->'capacity') = 'number' then (p->>'capacity')::int else capacity end,
      clickable_lead_minutes = case when jsonb_typeof(p->'leadMinutes') = 'number' then (p->>'leadMinutes')::int else clickable_lead_minutes end,
      booking_closes_at = case when p ? 'bookingClosesAt' then v_close else booking_closes_at end,
      updated_at = now()
     where id = v_id;
    if not found then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;
  else
    insert into public.vsat_exam_dates (label, wheebox_test_id, test_name, domain_name, exam_date, start_at, end_at, capacity, clickable_lead_minutes, booking_closes_at, created_by)
    values (btrim(p->>'label'), btrim(p->>'testId'),
            nullif(btrim(p->>'testName'),''), nullif(btrim(p->>'domainName'),''),
            (p->>'examDate')::date, v_start, v_end,
            case when jsonb_typeof(p->'capacity') = 'number' then (p->>'capacity')::int end,
            coalesce(case when jsonb_typeof(p->'leadMinutes') = 'number' then (p->>'leadMinutes')::int end, 15), v_close, v_who)
    returning id into v_id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $function$;

-- ── staff: list dates (+ bookingClosesAt) ────────────────────────────────────────────────────────
create or replace function public.vsat_exam_dates_admin_list()
returns jsonb language plpgsql stable security definer set search_path to '' as $function$
declare v jsonb;
begin
  if not public.vsat_is_staff() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d.id, 'label', d.label, 'testId', d.wheebox_test_id,
    'testName', d.test_name, 'domainName', d.domain_name,
    'examDate', d.exam_date, 'startAt', d.start_at, 'endAt', d.end_at, 'leadMinutes', d.clickable_lead_minutes,
    'capacity', d.capacity, 'enabled', d.enabled, 'bookingClosesAt', d.booking_closes_at,
    'picked', (select count(*) from public.application_manager am where am.exam_date_id = d.id)
  ) order by d.start_at), '[]'::jsonb) into v from public.vsat_exam_dates d;
  return jsonb_build_object('ok', true, 'dates', v);
end $function$;

-- grants (unchanged; re-stated so the migration is self-describing)
revoke all on function public.vsat_exam_open_dates() from public, anon;
revoke all on function public.vsat_exam_select_date(jsonb) from public, anon;
revoke all on function public.vsat_exam_date_upsert(jsonb) from public, anon;
revoke all on function public.vsat_exam_dates_admin_list() from public, anon;
grant execute on function public.vsat_exam_open_dates() to authenticated;
grant execute on function public.vsat_exam_select_date(jsonb) to authenticated;
grant execute on function public.vsat_exam_date_upsert(jsonb) to authenticated;
grant execute on function public.vsat_exam_dates_admin_list() to authenticated;
