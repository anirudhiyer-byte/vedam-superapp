-- Season Dashboard → Paid Applications → Slot selected · tests for migration 0273 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- Nothing is left behind: all test data lives in a block rolled back with a private error code (ZDONE) at the end.
-- Fake data only (@example.invalid, ZZTEST-SS ids), paid in March 2031 so no real payment falls in the test window.
--
-- Fixtures (window 01-03-2031 – 31-03-2031):
--   A paid 10-03, application on a test VSAT date (booked)           → counted, shown
--   B paid 12-03, application with no VSAT date (not booked)         → not counted
--   C paid 15-03, application with no date but the pipeline reached exam_taken → counted (funnel is cumulative), shown
--   D paid 02-04 (outside the window), booked                        → not counted
--   E paid 20-03, no application at all                              → not counted
-- Plus: for every real window below, "students" must equal the funnel's "VSAT Slot selected" step.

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

-- a paid lead (payment on p_paid, India noon), optionally with an application and a pipeline stage
create or replace function pg_temp.mk_paid(p_id text, p_paid date, p_app boolean, p_date uuid, p_stage text)
returns uuid language plpgsql as $$
declare e text := 'zztest-ss-' || lower(p_id) || '@example.invalid'; u uuid := pg_temp.mk_user(e);
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, user_registration_date)
  values (u, 'ZZTEST SS ' || p_id, e, now()) on conflict (lead_id) do nothing;
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount, currency)
  values (u, (p_paid + time '12:00')::timestamp at time zone 'Asia/Kolkata', 'ZZTEST-SS-' || p_id, 'backfill', 0, 'INR');
  if p_app then
    insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, exam_date_id)
    values ('ZZTEST-SS-' || p_id, u, 'ZZTEST-SS-' || p_id, 'ZZTEST SS ' || p_id, e, p_date);
    if p_stage is not null then
      insert into public.vsat_pipeline (application_id, attempt_no, stage, status) values ('ZZTEST-SS-' || p_id, 1, p_stage, 'active')
      on conflict (application_id) do update set stage = excluded.stage, status = excluded.status, attempt_no = 1;
    end if;
  end if;
  return u;
end $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated;
  end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role; perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.rpc(p jsonb)
returns text language sql as $$ select format('select public.growth_season_slot_apps(%L::jsonb)', p::text) $$;
create or replace function pg_temp.funnel(p jsonb)
returns text language sql as $$ select format('select public.growth_season_funnel(%L::jsonb)', p::text) $$;
create or replace function pg_temp.slot_of(f jsonb)
returns int language sql as $$ select (s->>'n')::int from jsonb_array_elements(f->'steps') s where s->>'step' = 'slot' $$;

create or replace function pg_temp.run_growth_season_slot_apps_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; grw uuid; usr uuid; d1 uuid; r jsonb; f jsonb; got text; exp1 text; w jsonb; c record; bad text := '';
  today date := (now() at time zone 'Asia/Kolkata')::date; n_checked int := 0;
  win constant jsonb := '{"from":"2031-03-01","to":"2031-03-31"}';
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zztest-ss-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    grw := pg_temp.mk_user('zztest-ss-growth@example.invalid');
    insert into public.user_roles (user_id, role) values (grw, 'growth');
    usr := pg_temp.mk_user('zztest-ss-user@example.invalid');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, enabled)
    values ('ZZTEST SS VSAT', 'ZZTEST', date '2031-03-25', timestamptz '2031-03-25 15:00+05:30', timestamptz '2031-03-25 17:00+05:30', false)
    returning id into d1;

    perform pg_temp.mk_paid('A', date '2031-03-10', true, d1, 'booked');
    perform pg_temp.mk_paid('B', date '2031-03-12', true, null, null);
    perform pg_temp.mk_paid('C', date '2031-03-15', true, null, 'exam_taken');
    perform pg_temp.mk_paid('D', date '2031-04-02', true, d1, 'booked');
    perform pg_temp.mk_paid('E', date '2031-03-20', false, null, null);

    -- ════ A. access ════
    r := pg_temp.call_as(null, pg_temp.rpc(win), true);
    t_name := t_name || text 'A anon cannot call it'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(usr, pg_temp.rpc(win));
    t_name := t_name || text 'A a signed-in user with no admin / Growth role is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(grw, pg_temp.rpc(win));
    t_name := t_name || text 'A a Growth member can call it (same as the Season cards)'; t_det := t_det || r::text; t_pass := t_pass || ((r->>'students') is not null);

    -- ════ B. who is counted (fixture window) ════
    r := pg_temp.call_as(adm, pg_temp.rpc(win));
    t_name := t_name || text 'B only A (booked) and C (reached exam_taken) are counted';
    got := concat(r->>'students', '|', r->>'applications', '|', r->'application_ids'::text, '|', r->>'too_many');
    exp1 := '2|2|["ZZTEST-SS-A", "ZZTEST-SS-C"]|false';
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);
    t_name := t_name || text 'B the answer echoes the window';
    t_det := t_det || concat(r->>'from', ' ', r->>'to', ' locked=', r->>'locked');
    t_pass := t_pass || (r->>'from' = '2031-03-01' and r->>'to' = '2031-03-31' and r->>'locked' = 'false');
    f := pg_temp.call_as(adm, pg_temp.funnel(win));
    t_name := t_name || text 'B fixture window: students = the funnel''s Slot selected step';
    t_det := t_det || concat(r->>'students', ' vs funnel ', pg_temp.slot_of(f)); t_pass := t_pass || ((r->>'students')::int = pg_temp.slot_of(f));
    r := pg_temp.call_as(adm, pg_temp.rpc('{"from":"2031-04-01","to":"2031-04-30"}'));
    t_name := t_name || text 'B April 2031: only D';
    got := concat(r->>'students', '|', r->'application_ids'::text); exp1 := '1|["ZZTEST-SS-D"]';
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);
    r := pg_temp.call_as(adm, pg_temp.rpc('{"from":"2031-05-01","to":"2031-05-31"}'));
    t_name := t_name || text 'B a window with nobody: 0 students and an empty list (never null)';
    got := concat(r->>'students', '|', r->>'applications', '|', r->'application_ids'::text); exp1 := '0|0|[]';
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);

    -- ════ C. the same number as the funnel, on real staging windows ════
    for w in select x from jsonb_array_elements(jsonb_build_array(
        jsonb_build_object('from', '2025-06-01', 'to', today::text),
        jsonb_build_object('from', '2026-11-16', 'to', '2026-12-02'),
        jsonb_build_object('from', '2026-12-03', 'to', '2026-12-22'),
        jsonb_build_object('from', '2026-12-01', 'to', '2026-12-31'),
        jsonb_build_object('from', '2026-10-01', 'to', '2026-11-30'))) x
    loop
      r := pg_temp.call_as(adm, pg_temp.rpc(w)); f := pg_temp.call_as(adm, pg_temp.funnel(w)); n_checked := n_checked + 1;
      if (r->>'students')::int is distinct from pg_temp.slot_of(f) then bad := bad || w::text || ' ' || coalesce(r->>'students', r::text) || '≠' || coalesce(pg_temp.slot_of(f)::text, f::text) || '; '; end if;
    end loop;
    for c in select id from public.vsat_campaigns where campaign_start is not null and campaign_end is not null and campaign_start <= campaign_end order by campaign_start desc limit 10
    loop
      w := jsonb_build_object('campaign_id', c.id);
      r := pg_temp.call_as(adm, pg_temp.rpc(w)); f := pg_temp.call_as(adm, pg_temp.funnel(w)); n_checked := n_checked + 1;
      if (r->>'students')::int is distinct from pg_temp.slot_of(f) then bad := bad || w::text || ' ' || coalesce(r->>'students', r::text) || '≠' || coalesce(pg_temp.slot_of(f)::text, f::text) || '; '; end if;
    end loop;
    t_name := t_name || text 'C every real window and campaign: students = funnel Slot selected';
    t_det := t_det || (n_checked || ' windows checked; ' || coalesce(nullif(bad, ''), 'all equal')); t_pass := t_pass || (bad = '' and n_checked >= 5);

    t_name := t_name || text 'C every returned id is a pipeline row (so VSAT Applications can show all of them)';
    r := pg_temp.call_as(adm, pg_temp.rpc(jsonb_build_object('from', '2025-06-01', 'to', today::text)));
    got := (select count(*)::text from jsonb_array_elements_text(r->'application_ids') i
             where not exists (select 1 from public.vsat_pipeline vp where vp.application_id = i));
    t_det := t_det || (got || ' ids not in the pipeline, of ' || coalesce(r->>'applications', '?')); t_pass := t_pass || (got = '0' and (r->>'applications')::int = jsonb_array_length(r->'application_ids'));

    -- ════ D. bad input ════
    r := pg_temp.call_as(adm, pg_temp.rpc('{"from":"2031-03-01","to":"2031-03-31","x":1}'));
    t_name := t_name || text 'D an unknown key is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '22023');
    r := pg_temp.call_as(adm, pg_temp.rpc('{"from":"2031-03-31","to":"2031-03-01"}'));
    t_name := t_name || text 'D to before from is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: to');
    r := pg_temp.call_as(adm, pg_temp.rpc('{"from":"2031-03-01"}'));
    t_name := t_name || text 'D a missing to is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'REQUIRED: to');
    r := pg_temp.call_as(adm, pg_temp.rpc('{"campaign_id":"not-a-uuid"}'));
    t_name := t_name || text 'D a bad campaign id is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: campaign_id');
    r := pg_temp.call_as(adm, pg_temp.rpc('{"campaign_id":"00000000-0000-0000-0000-000000000000"}'));
    t_name := t_name || text 'D an unknown campaign is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'NOT_FOUND');
    r := pg_temp.call_as(adm, 'select public.growth_season_slot_apps(''[]''::jsonb)');
    t_name := t_name || text 'D a request that is not an object is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '22023');

    raise exception 'ZDONE';
  exception when others then
    if sqlerrm <> 'ZDONE' then
      return query select 'FIXTURE/RUN ERROR'::text, false, sqlerrm; return;
    end if;
  end;

  for i in 1 .. array_length(t_name, 1) loop
    test := t_name[i]; pass := t_pass[i]; detail := t_det[i]; return next;
  end loop;
end $$;

select * from pg_temp.run_growth_season_slot_apps_tests();
