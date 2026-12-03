-- Rollback of 0198: the four functions exactly as 0047 (open dates, select date) and 0165 (upsert, admin list)
-- wrote them, then the booking_closes_at column dropped. Grants are unchanged by create or replace (authenticated only).
-- Any booking cut-offs set in Exam Center are lost with the column.

create or replace function public.vsat_exam_open_dates()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare u uuid := auth.uid(); v jsonb; v_paid boolean;
begin
  if u is null then return jsonb_build_object('ok', false, 'code', 'UNAUTHENTICATED'); end if;
  v_paid := exists (select 1 from public.vsat_payments vp where vp.lead_id = u);
  if not v_paid and not public.vsat_is_staff() then return jsonb_build_object('ok', false, 'code', 'NOT_PAID'); end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d.id, 'label', d.label, 'examDate', d.exam_date, 'startAt', d.start_at, 'endAt', d.end_at,
    'clickableFrom', d.start_at - make_interval(mins => d.clickable_lead_minutes)
  ) order by d.start_at), '[]'::jsonb) into v
  from public.vsat_exam_dates d where d.enabled = true;
  return jsonb_build_object('ok', true, 'dates', v);
end $fn$;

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

create or replace function public.vsat_exam_date_upsert(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $function$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  k text; v_id uuid; v_start timestamptz; v_end timestamptz; v_who text;
begin
  if not public.vsat_is_staff() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;
  if p is null or jsonb_typeof(p) <> 'object' or octet_length(p::text) > 8000 then
    return jsonb_build_object('ok', false, 'code', 'INVALID');
  end if;
  for k in select jsonb_object_keys(p) loop
    if k not in ('id','label','testId','testName','domainName','examDate','startAt','endAt','capacity','leadMinutes') then
      return jsonb_build_object('ok', false, 'code', 'INVALID');
    end if;
  end loop;
  if jsonb_typeof(p->'label') is distinct from 'string' or jsonb_typeof(p->'testId') is distinct from 'string'
     or jsonb_typeof(p->'examDate') is distinct from 'string' or jsonb_typeof(p->'startAt') is distinct from 'string'
     or jsonb_typeof(p->'endAt') is distinct from 'string' then
    return jsonb_build_object('ok', false, 'code', 'INVALID');
  end if;
  begin v_start := (p->>'startAt')::timestamptz; v_end := (p->>'endAt')::timestamptz;
  exception when others then return jsonb_build_object('ok', false, 'code', 'INVALID_DATE'); end;
  if v_end <= v_start then return jsonb_build_object('ok', false, 'code', 'BAD_WINDOW'); end if;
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
      updated_at = now()
     where id = v_id;
    if not found then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;
  else
    insert into public.vsat_exam_dates (label, wheebox_test_id, test_name, domain_name, exam_date, start_at, end_at, capacity, clickable_lead_minutes, created_by)
    values (btrim(p->>'label'), btrim(p->>'testId'),
            nullif(btrim(p->>'testName'),''), nullif(btrim(p->>'domainName'),''),
            (p->>'examDate')::date, v_start, v_end,
            case when jsonb_typeof(p->'capacity') = 'number' then (p->>'capacity')::int end,
            coalesce(case when jsonb_typeof(p->'leadMinutes') = 'number' then (p->>'leadMinutes')::int end, 15), v_who)
    returning id into v_id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $function$;

create or replace function public.vsat_exam_dates_admin_list()
returns jsonb language plpgsql stable security definer set search_path to '' as $function$
declare v jsonb;
begin
  if not public.vsat_is_staff() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', d.id, 'label', d.label, 'testId', d.wheebox_test_id,
    'testName', d.test_name, 'domainName', d.domain_name,
    'examDate', d.exam_date, 'startAt', d.start_at, 'endAt', d.end_at, 'leadMinutes', d.clickable_lead_minutes,
    'capacity', d.capacity, 'enabled', d.enabled,
    'picked', (select count(*) from public.application_manager am where am.exam_date_id = d.id)
  ) order by d.start_at), '[]'::jsonb) into v from public.vsat_exam_dates d;
  return jsonb_build_object('ok', true, 'dates', v);
end $function$;

alter table public.vsat_exam_dates drop column if exists booking_closes_at;
