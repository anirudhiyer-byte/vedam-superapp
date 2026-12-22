-- Tests for migration 0275 (STAGING ONLY): a prepaid student's form row gets application_stage_1 = 'mock_enabled', and the
-- one-time fix moves rows left at 'payment_not_initiated'.
--
-- How to run: paste into the staging SQL editor (or the Supabase MCP) AFTER 0275 is applied. Returns test | pass | detail.
-- Everything is rolled back at the end. Fake data only (@example.invalid, ZZTEST PRE names). The data-fix block in section B
-- is a copy of 0275's (copy again if 0275 changes).
--
-- Section C sets app_flags.environment to 'production' inside the test (rolled back) to check the 5-row cap.
--
-- Fixtures:  ZZPRE1  paid first, then the form row is made (the Elevate case)          → mock_enabled + payment_approved
--            ZZPRE2  no payment, form row made                                          → stays payment_not_initiated
--            ZZPRE3  paid first, form row made for attempt 2                            → stage untouched
--            ZZPRE4  paid first, form row made already at slot_selected                 → never moved back
--            ZZPRE5  form row first, payment later, stage left at payment_not_initiated → fixed by the data fix, logged
--            ZZPRE6  like ZZPRE5 but a VSAT date is set                                 → left alone by the data fix

create or replace function pg_temp.mk_user(p_email text) returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data) values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
  values (v, 'ZZTEST PRE ' || split_part(p_email, '@', 1), p_email, 'applicant_paid')
  on conflict (lead_id) do nothing;
  return v;
end $$;

create or replace function pg_temp.pay(p_lead uuid) returns void language sql as $$
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_lead, now(), 'zztest:' || p_lead::text, 'partner', 'zztest:' || p_lead::text, 250, 'INR') $$;

-- the row /api/vsat/application inserts for a brand-new applicant (payment_not_initiated twice)
create or replace function pg_temp.mk_app(p_id text, p_lead uuid, p_attempt int, p_stage text, p_date uuid) returns void language sql as $$
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, form_name,
                                          form_stage_1, payment_stage_1, application_stage_1, current_attempt, exam_date_id, created_at)
  values (p_id, p_lead, p_id, 'ZZTEST PRE ' || p_id, lower(p_id) || '@example.invalid', 'VSAT Application',
          'form_initiated', 'payment_not_initiated', p_stage::public.vm_app_stage, p_attempt, p_date, now()) $$;

create or replace function pg_temp.st(p_id text) returns text language sql as $$
  select coalesce(application_stage_1::text, 'null') || '/' || coalesce(payment_stage_1::text, 'null')
    from public.application_manager where application_id = p_id $$;

create or replace function pg_temp.run_vsat_0275_tests() returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  u1 uuid; u2 uuid; u3 uuid; u4 uuid; u5 uuid; u6 uuid; d1 uuid; s text; n int;
  fix constant text := $fx$
do $fix$
declare n int;
begin
  select count(*) into n
    from public.application_manager am
   where am.application_stage_1 = 'payment_not_initiated'::public.vm_app_stage
     and coalesce(am.current_attempt, 1) = 1
     and am.exam_date_id is null
     and exists (select 1 from public.vsat_payments vp where vp.lead_id = am.lead_id);
  -- staging carries demo rows (GDEMO-…, 76 on 22 Dec), so the cap applies everywhere except app_flags.environment = 'staging'
  if n > 5 and coalesce((select f.value from public.app_flags f where f.key = 'environment'), '') <> 'staging' then
    raise exception '0275: % rows would change (expected at most 5); review before fixing', n;
  end if;

  with fixed as (
    update public.application_manager am
       set application_stage_1 = 'mock_enabled', last_updated_date = now()
     where am.application_stage_1 = 'payment_not_initiated'::public.vm_app_stage
       and coalesce(am.current_attempt, 1) = 1
       and am.exam_date_id is null
       and exists (select 1 from public.vsat_payments vp where vp.lead_id = am.lead_id)
    returning am.application_id, am.lead_id
  )
  insert into public.crm_activity_log (entity_type, application_id, lead_id, action, stage_type, from_value, to_value, attempt_no, actor, path, metadata)
  select 'application', f.application_id, f.lead_id, 'stage_change', 'application', 'payment_not_initiated', 'mock_enabled', 1,
         'system', 'migration:0275', jsonb_build_object('reason', 'prepaid payment existed; journey stage was not set')
    from fixed f;
  get diagnostics n = row_count;
  raise notice '0275: % application(s) moved payment_not_initiated → mock_enabled', n;
end $fix$;
$fx$;
begin
  begin
    s := pg_get_functiondef('public.vsat__app_prepaid_reflect()'::regprocedure);
    t_name := t_name || text '0 0275 is applied (trigger body carries 0275)'; t_det := t_det || md5(s);
    t_pass := t_pass || (position('0275' in s) > 0);

    -- A. the trigger
    u1 := pg_temp.mk_user('zzpre1-' || left(md5(random()::text), 6) || '@example.invalid');
    perform pg_temp.pay(u1);
    perform pg_temp.mk_app('ZZPRE1', u1, 1, 'payment_not_initiated', null);
    t_name := t_name || text 'A1 paid first, then form row → mock_enabled / payment_approved'; t_det := t_det || pg_temp.st('ZZPRE1');
    t_pass := t_pass || (pg_temp.st('ZZPRE1') = 'mock_enabled/payment_approved');

    u2 := pg_temp.mk_user('zzpre2-' || left(md5(random()::text), 6) || '@example.invalid');
    perform pg_temp.mk_app('ZZPRE2', u2, 1, 'payment_not_initiated', null);
    t_name := t_name || text 'A2 no payment → unchanged (normal flow: pay after the form)'; t_det := t_det || pg_temp.st('ZZPRE2');
    t_pass := t_pass || (pg_temp.st('ZZPRE2') = 'payment_not_initiated/payment_not_initiated');

    u3 := pg_temp.mk_user('zzpre3-' || left(md5(random()::text), 6) || '@example.invalid');
    perform pg_temp.pay(u3);
    perform pg_temp.mk_app('ZZPRE3', u3, 2, 'payment_not_initiated', null);
    t_name := t_name || text 'A3 attempt 2 → journey stage untouched (payment still reflected)'; t_det := t_det || pg_temp.st('ZZPRE3');
    t_pass := t_pass || (pg_temp.st('ZZPRE3') = 'payment_not_initiated/payment_approved');

    u4 := pg_temp.mk_user('zzpre4-' || left(md5(random()::text), 6) || '@example.invalid');
    perform pg_temp.pay(u4);
    perform pg_temp.mk_app('ZZPRE4', u4, 1, 'slot_selected', null);
    t_name := t_name || text 'A4 a later stage is never moved back'; t_det := t_det || pg_temp.st('ZZPRE4');
    t_pass := t_pass || (pg_temp.st('ZZPRE4') = 'slot_selected/payment_approved');

    -- B. the one-time data fix
    u5 := pg_temp.mk_user('zzpre5-' || left(md5(random()::text), 6) || '@example.invalid');
    perform pg_temp.mk_app('ZZPRE5', u5, 1, 'payment_not_initiated', null);
    perform pg_temp.pay(u5);
    u6 := pg_temp.mk_user('zzpre6-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, enabled)
    values ('ZZTEST PRE VSAT', 'ZZTEST', date '2031-04-25', timestamptz '2031-04-25 15:00+05:30', timestamptz '2031-04-25 17:00+05:30', false)
    returning id into d1;
    perform pg_temp.mk_app('ZZPRE6', u6, 1, 'payment_not_initiated', d1);
    perform pg_temp.pay(u6);
    t_name := t_name || text 'B0 before the fix: ZZPRE5 is stuck at payment_not_initiated'; t_det := t_det || pg_temp.st('ZZPRE5');
    t_pass := t_pass || (split_part(pg_temp.st('ZZPRE5'), '/', 1) = 'payment_not_initiated');

    -- on staging the cap is off (demo rows); section C checks the cap with the environment flag set to production
    begin
      execute fix;
      t_name := t_name || text 'B1 the fix moves ZZPRE5 to mock_enabled'; t_det := t_det || pg_temp.st('ZZPRE5');
      t_pass := t_pass || (split_part(pg_temp.st('ZZPRE5'), '/', 1) = 'mock_enabled');
      t_name := t_name || text 'B2 …and logs it (path migration:0275)';
      select count(*) into n from public.crm_activity_log where application_id = 'ZZPRE5' and path = 'migration:0275' and to_value = 'mock_enabled';
      t_det := t_det || (n || ' log row(s)'); t_pass := t_pass || (n = 1);
      t_name := t_name || text 'B3 a row with a VSAT date is left alone'; t_det := t_det || pg_temp.st('ZZPRE6');
      t_pass := t_pass || (split_part(pg_temp.st('ZZPRE6'), '/', 1) = 'payment_not_initiated');
      t_name := t_name || text 'B4 the unpaid row is left alone'; t_det := t_det || pg_temp.st('ZZPRE2');
      t_pass := t_pass || (pg_temp.st('ZZPRE2') = 'payment_not_initiated/payment_not_initiated');
      execute fix;
      select count(*) into n from public.crm_activity_log where application_id = 'ZZPRE5' and path = 'migration:0275';
      t_name := t_name || text 'B5 running the fix again changes nothing (no 2nd log row)'; t_det := t_det || (n || ' log row(s)'); t_pass := t_pass || (n = 1);
    exception when others then
      t_name := t_name || text 'B1 data fix ran'; t_det := t_det || sqlerrm; t_pass := t_pass || false;
    end;

    -- C. the guard
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, enabled)
    values ('ZZTEST PRE VSAT2', 'ZZTEST', date '2031-04-26', timestamptz '2031-04-26 15:00+05:30', timestamptz '2031-04-26 17:00+05:30', false);
    for i in 1 .. 6 loop
      perform pg_temp.mk_app('ZZPREG' || i, pg_temp.mk_user('zzpreg' || i || '-' || left(md5(random()::text), 6) || '@example.invalid'), 1, 'payment_not_initiated', null);
    end loop;
    perform pg_temp.pay(lead_id) from public.application_manager where application_id like 'ZZPREG%';
    insert into public.app_flags (key, value) values ('environment', 'production')
    on conflict (key) do update set value = 'production';   -- rolled back with everything else
    begin
      execute fix;
      t_name := t_name || text 'C1 more than 5 matching rows → the fix refuses'; t_det := t_det || 'ran'; t_pass := t_pass || false;
    exception when others then
      t_name := t_name || text 'C1 more than 5 matching rows → the fix refuses'; t_det := t_det || sqlerrm; t_pass := t_pass || (sqlerrm like '0275: % rows would change%');
    end;

    -- D. grants unchanged
    select coalesce(proacl::text, 'null') into s from pg_proc where oid = 'public.vsat__app_prepaid_reflect()'::regprocedure;
    t_name := t_name || text 'D1 trigger function grants unchanged (postgres, service_role only)'; t_det := t_det || s;
    t_pass := t_pass || (s = '{postgres=X/postgres,service_role=X/postgres}');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 220) as detail from pg_temp.run_vsat_0275_tests();
