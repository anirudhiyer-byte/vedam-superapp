-- VSAT · "last date to book" for each VSAT date — tests for 0198 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- Nothing is left behind: all test data is created inside a block that is rolled back with a private error code at
-- the end. Fake data only (@example.invalid, ZZTEST names; the staff user is a fake zztest-…@vedam.org address that
-- exists only inside the rolled-back block).

create or replace function pg_temp.mk_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- an applicant (application row), paid unless p_paid = false
create or replace function pg_temp.mk_app(p_id text, p_email text, p_paid boolean default true)
returns uuid language plpgsql as $$
declare u uuid := pg_temp.mk_user(p_email);
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
  values (u, 'ZZTEST ' || p_id, p_email, case when p_paid then 'applicant_paid' else 'applicant_unpaid' end::public.vm_lead_stage)
  on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, p_email);
  if p_paid then
    insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount)
    values (u, now(), 'ZZTEST-' || p_id, 'backfill', 1000);
  end if;
  return u;
end $$;

create or replace function pg_temp.mk_date(p_label text, p_closes timestamptz, p_enabled boolean default true)
returns uuid language plpgsql as $$
declare v uuid; t0 timestamptz := date_trunc('hour', now()) + interval '5 days';
begin
  insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, clickable_lead_minutes, enabled, booking_closes_at, created_by)
  values (p_label, 'zztest-' || lower(replace(p_label, ' ', '-')), (t0 at time zone 'Asia/Kolkata')::date, t0, t0 + interval '2 hours', 15, p_enabled, p_closes, 'zztest')
  returning id into v;
  return v;
end $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_role text default 'authenticated')
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_role = 'anon' then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    set local role anon;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select to_jsonb(public.%I(%L::jsonb))', p_fn, p::text) $$;

-- ids of the dates an open-dates answer lists
create or replace function pg_temp.ids(r jsonb)
returns text[] language sql as $$ select coalesce(array_agg(x->>'id'), '{}') from jsonb_array_elements(coalesce(r->'dates', '[]'::jsonb)) x $$;

create or replace function pg_temp.item(r jsonb, p_id uuid)
returns jsonb language sql as $$ select x from jsonb_array_elements(coalesce(r->'dates', '[]'::jsonb)) x where x->>'id' = p_id::text $$;

create or replace function pg_temp.run_vsat_exam_booking_cutoff_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; s1 uuid; s2 uuid; s3 uuid; nopay uuid;
  d_open uuid; d_soon uuid; d_closed uuid; d_off uuid; d_new uuid;
  r jsonb; s text; n int; v timestamptz;
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_app('ZZT-BC-ADM', 'zztest-bc-adm@vedam.org', false);   -- staff: @vedam.org, email confirmed
    s1 := pg_temp.mk_app('ZZT-BC-S1', 'zztest-bc-s1@example.invalid');       -- paid, not booked
    s2 := pg_temp.mk_app('ZZT-BC-S2', 'zztest-bc-s2@example.invalid');       -- paid, booked on the closed date
    s3 := pg_temp.mk_app('ZZT-BC-S3', 'zztest-bc-s3@example.invalid');       -- paid, not booked
    nopay := pg_temp.mk_app('ZZT-BC-NP', 'zztest-bc-np@example.invalid', false);

    d_open := pg_temp.mk_date('ZZTEST BC open', null);
    d_soon := pg_temp.mk_date('ZZTEST BC closes tomorrow', now() + interval '1 day');
    d_closed := pg_temp.mk_date('ZZTEST BC closed', now() - interval '1 minute');
    d_off := pg_temp.mk_date('ZZTEST BC disabled', null, false);
    update public.application_manager set exam_date_id = d_closed, application_stage_1 = 'slot_selected' where lead_id = s2;

    -- ════ A. what the student sees ════
    r := pg_temp.call_as(s1, 'select public.vsat_exam_open_dates()');
    t_name := t_name || text 'A unbooked student sees open dates and dates still taking bookings';
    t_det := t_det || r::text; t_pass := t_pass || (d_open::text = any(pg_temp.ids(r)) and d_soon::text = any(pg_temp.ids(r)));
    t_name := t_name || text 'A unbooked student does not see a date whose booking has closed';
    t_det := t_det || r::text; t_pass := t_pass || not (d_closed::text = any(pg_temp.ids(r)));
    t_name := t_name || text 'A disabled date stays hidden (as before)';
    t_det := t_det || r::text; t_pass := t_pass || not (d_off::text = any(pg_temp.ids(r)));
    t_name := t_name || text 'A each date carries bookingClosesAt and bookingOpen';
    t_det := t_det || coalesce(pg_temp.item(r, d_soon)::text, 'missing');
    t_pass := t_pass || (pg_temp.item(r, d_soon)->>'bookingClosesAt' is not null and (pg_temp.item(r, d_soon)->>'bookingOpen')::boolean
                          and pg_temp.item(r, d_open) ? 'bookingClosesAt' and (pg_temp.item(r, d_open)->>'bookingOpen')::boolean);

    r := pg_temp.call_as(s2, 'select public.vsat_exam_open_dates()');
    t_name := t_name || text 'A a student booked on a closed date still sees it (bookingOpen false), so the Start button keeps its time';
    t_det := t_det || coalesce(pg_temp.item(r, d_closed)::text, 'missing');
    t_pass := t_pass || (d_closed::text = any(pg_temp.ids(r)) and (pg_temp.item(r, d_closed)->>'bookingOpen')::boolean = false
                          and pg_temp.item(r, d_closed)->>'clickableFrom' is not null);

    r := pg_temp.call_as(nopay, 'select public.vsat_exam_open_dates()');
    t_name := t_name || text 'A unpaid applicant still gets NOT_PAID (unchanged)';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'NOT_PAID');

    r := pg_temp.call_as(adm, 'select public.vsat_exam_open_dates()');
    t_name := t_name || text 'A staff do not see a closed date either';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'ok' = 'true' and not (d_closed::text = any(pg_temp.ids(r))));

    -- ════ B. booking ════
    r := pg_temp.call_as(s1, pg_temp.rpc('vsat_exam_select_date', jsonb_build_object('dateId', d_closed)));
    select exam_date_id::text into s from public.application_manager where lead_id = s1;
    t_name := t_name || text 'B booking a closed date is refused with BOOKING_CLOSED and nothing changes';
    t_det := t_det || (r::text || ' exam_date_id=' || coalesce(s, 'null')); t_pass := t_pass || (r->>'code' = 'BOOKING_CLOSED' and s is null);

    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_exam_select_date', jsonb_build_object('dateId', d_closed)));
    t_name := t_name || text 'B staff are refused too (no bypass for the cut-off)';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'BOOKING_CLOSED');

    r := pg_temp.call_as(s1, pg_temp.rpc('vsat_exam_select_date', jsonb_build_object('dateId', d_soon)));
    select exam_date_id::text into s from public.application_manager where lead_id = s1;
    t_name := t_name || text 'B a date still taking bookings can be booked';
    t_det := t_det || (r::text || ' exam_date_id=' || coalesce(s, 'null')); t_pass := t_pass || (r->>'ok' = 'true' and s = d_soon::text);

    r := pg_temp.call_as(s3, pg_temp.rpc('vsat_exam_select_date', jsonb_build_object('dateId', d_open)));
    t_name := t_name || text 'B a date with no cut-off can be booked (old behaviour)';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'ok' = 'true');

    r := pg_temp.call_as(s2, pg_temp.rpc('vsat_exam_select_date', jsonb_build_object('dateId', d_closed)));
    t_name := t_name || text 'B re-picking the date you are already booked on stays allowed';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'ok' = 'true');

    r := pg_temp.call_as(s2, pg_temp.rpc('vsat_exam_select_date', jsonb_build_object('dateId', d_soon)));
    select exam_date_id::text into s from public.application_manager where lead_id = s2;
    t_name := t_name || text 'B a student on a closed date can still move to an open one';
    t_det := t_det || (r::text || ' exam_date_id=' || coalesce(s, 'null')); t_pass := t_pass || (r->>'ok' = 'true' and s = d_soon::text);

    r := pg_temp.call_as(s2, pg_temp.rpc('vsat_exam_select_date', jsonb_build_object('dateId', d_closed)));
    t_name := t_name || text 'B ...but cannot move back to the closed date afterwards';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'BOOKING_CLOSED');

    r := pg_temp.call_as(s1, pg_temp.rpc('vsat_exam_select_date', jsonb_build_object('dateId', d_off)));
    t_name := t_name || text 'B a disabled date is still DATE_UNAVAILABLE (unchanged)';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'DATE_UNAVAILABLE');

    -- ════ C. staff set the cut-off ════
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_exam_date_upsert', jsonb_build_object(
      'label', 'ZZTEST BC new', 'testId', 'zztest-bc-new', 'examDate', '2026-12-23',
      'startAt', '2026-12-23T15:00:00+05:30', 'endAt', '2026-12-23T17:00:00+05:30', 'leadMinutes', 15,
      'bookingClosesAt', '2026-12-22T23:59:59+05:30')));
    d_new := nullif(r->>'id', '')::uuid;
    select booking_closes_at into v from public.vsat_exam_dates where id = d_new;
    t_name := t_name || text 'C staff create a date with a last date to book (stored as 22 Dec 11:59:59 pm IST)';
    t_det := t_det || (r::text || ' stored=' || coalesce(v::text, 'null'));
    t_pass := t_pass || (r->>'ok' = 'true' and v = timestamptz '2026-12-22T23:59:59+05:30');

    r := pg_temp.call_as(adm, 'select public.vsat_exam_dates_admin_list()');
    t_name := t_name || text 'C the admin list returns bookingClosesAt';
    t_det := t_det || coalesce(pg_temp.item(r, d_new)::text, 'missing');
    t_pass := t_pass || ((pg_temp.item(r, d_new)->>'bookingClosesAt')::timestamptz = timestamptz '2026-12-22T23:59:59+05:30');

    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_exam_date_upsert', jsonb_build_object(
      'id', d_new, 'label', 'ZZTEST BC new', 'testId', '169999', 'examDate', '2026-12-23',
      'startAt', '2026-12-23T15:00:00+05:30', 'endAt', '2026-12-23T17:00:00+05:30')));
    select booking_closes_at into v from public.vsat_exam_dates where id = d_new;
    t_name := t_name || text 'C editing without bookingClosesAt keeps the cut-off';
    t_det := t_det || (r::text || ' stored=' || coalesce(v::text, 'null'));
    t_pass := t_pass || (r->>'id' = d_new::text and v = timestamptz '2026-12-22T23:59:59+05:30');

    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_exam_date_upsert', jsonb_build_object(
      'id', d_new, 'label', 'ZZTEST BC new', 'testId', '169999', 'examDate', '2026-12-23',
      'startAt', '2026-12-23T15:00:00+05:30', 'endAt', '2026-12-23T17:00:00+05:30', 'bookingClosesAt', '')));
    select booking_closes_at into v from public.vsat_exam_dates where id = d_new;
    t_name := t_name || text 'C an empty bookingClosesAt clears the cut-off';
    t_det := t_det || (r::text || ' stored=' || coalesce(v::text, 'null')); t_pass := t_pass || (d_new is not null and r->>'id' = d_new::text and v is null);

    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_exam_date_upsert', jsonb_build_object(
      'id', d_new, 'label', 'ZZTEST BC new', 'testId', '169999', 'examDate', '2026-12-23',
      'startAt', '2026-12-23T15:00:00+05:30', 'endAt', '2026-12-23T17:00:00+05:30', 'bookingClosesAt', '2026-12-22T23:59:59+05:30')));
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_exam_date_upsert', jsonb_build_object(
      'id', d_new, 'label', 'ZZTEST BC new', 'testId', '169999', 'examDate', '2026-12-23',
      'startAt', '2026-12-23T15:00:00+05:30', 'endAt', '2026-12-23T17:00:00+05:30', 'bookingClosesAt', null)));
    select booking_closes_at into v from public.vsat_exam_dates where id = d_new;
    t_name := t_name || text 'C a null bookingClosesAt clears the cut-off';
    t_det := t_det || (r::text || ' stored=' || coalesce(v::text, 'null')); t_pass := t_pass || (d_new is not null and r->>'id' = d_new::text and v is null);

    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_exam_date_upsert', jsonb_build_object(
      'id', d_new, 'label', 'ZZTEST BC new', 'testId', '169999', 'examDate', '2026-12-23',
      'startAt', '2026-12-23T15:00:00+05:30', 'endAt', '2026-12-23T17:00:00+05:30', 'bookingClosesAt', '2026-12-24T10:00:00+05:30')));
    t_name := t_name || text 'C a cut-off after the exam ends is refused (BAD_BOOKING_CLOSE)';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'BAD_BOOKING_CLOSE');

    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_exam_date_upsert', jsonb_build_object(
      'id', d_new, 'label', 'ZZTEST BC new', 'testId', '169999', 'examDate', '2026-12-23',
      'startAt', '2026-12-23T15:00:00+05:30', 'endAt', '2026-12-23T17:00:00+05:30', 'bookingClosesAt', 'not a date')));
    t_name := t_name || text 'C a bad date string is INVALID_DATE';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'INVALID_DATE');

    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_exam_date_upsert', jsonb_build_object(
      'id', d_new, 'label', 'ZZTEST BC new', 'testId', '169999', 'examDate', '2026-12-23',
      'startAt', '2026-12-23T15:00:00+05:30', 'endAt', '2026-12-23T17:00:00+05:30', 'bookingClosesAt', 5)));
    t_name := t_name || text 'C a non-string bookingClosesAt is INVALID';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'INVALID');

    r := pg_temp.call_as(s1, pg_temp.rpc('vsat_exam_date_upsert', jsonb_build_object(
      'id', d_new, 'label', 'x', 'testId', 'x', 'examDate', '2026-12-23',
      'startAt', '2026-12-23T15:00:00+05:30', 'endAt', '2026-12-23T17:00:00+05:30', 'bookingClosesAt', null)));
    t_name := t_name || text 'C a student cannot set a cut-off (FORBIDDEN)';
    t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'FORBIDDEN');

    -- ════ S. access ════
    r := pg_temp.call_as(null, 'select public.vsat_exam_open_dates()', 'anon');
    t_name := t_name || text 'S signed out cannot list dates';
    t_det := t_det || r::text; t_pass := t_pass || (r ? 'sqlstate');
    t_name := t_name || text 'S all four: security definer, empty search_path, signed-in users only (not anon / public)';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('vsat_exam_open_dates', 'vsat_exam_select_date', 'vsat_exam_date_upsert', 'vsat_exam_dates_admin_list')
       and (not p.prosecdef or p.proconfig is distinct from array['search_path=""']
            or has_function_privilege('anon', p.oid, 'execute') or not has_function_privilege('authenticated', p.oid, 'execute')
            or exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0));
    select count(*) into n from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('vsat_exam_open_dates', 'vsat_exam_select_date', 'vsat_exam_date_upsert', 'vsat_exam_dates_admin_list');
    t_det := t_det || (coalesce(s, 'ok') || ' n=' || n); t_pass := t_pass || (s is null and n = 4);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_vsat_exam_booking_cutoff_tests();
