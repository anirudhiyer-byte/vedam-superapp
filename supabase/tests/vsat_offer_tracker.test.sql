-- VSAT → Offer Tracker · tests for migration 0270 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- Nothing is left behind: all test data lives in a block rolled back with a private error code (ZDONE) at the end.
-- Fake data only (@example.invalid, ZZTEST-OT ids). Every check reads only the two test VSATs / ZZTEST-OT applications.
-- Campus fees used for the expected ARPU: Pune 18,85,000 and Gurugram 18,35,000 (vsat_campus_settings on staging);
-- the test reads them from the function's own "fees" so a fee change does not break it.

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

-- one offer: a lead + an application on a test VSAT, then the stage, then the offer dates / seat fee state
-- (moving a row to offer_sent runs vsat__offer_release, which needs the counselling form's scholarship, so the form
--  goes in first, and the offer's own % (scholarship_percentage) is set; p_drop_form removes the form again afterwards
--  to test the fallback to the offer's own %)
create or replace function pg_temp.mk_offer(p_id text, p_date uuid, p_campus text, p_stage text, p_expires date,
                                            p_form_pct numeric, p_am_pct numeric, p_enrol text default 'not_initiated', p_drop_form boolean default false)
returns void language plpgsql as $$
declare u uuid := pg_temp.mk_user('zztest-ot-' || lower(p_id) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email) values (u, 'ZZTEST OT ' || p_id, 'zztest-ot-' || lower(p_id) || '@example.invalid')
  on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, campus_applied, exam_date_id,
                                           scholarship_pct_1, scholarship_percentage)
  values ('ZZTEST-OT-' || p_id, u, 'ZZTEST-OT-' || p_id, 'ZZTEST OT ' || p_id, p_campus, p_date, p_am_pct, coalesce(p_form_pct, p_am_pct));
  if p_form_pct is not null then
    insert into public.counselling_assignments (application_id, attempt_no, scholarship_pct, created_at) values ('ZZTEST-OT-' || p_id, 1, p_form_pct, now());
  end if;
  insert into public.vsat_pipeline (application_id, attempt_no, stage, status) values ('ZZTEST-OT-' || p_id, 1, p_stage, 'active')
  on conflict (application_id) do update set stage = excluded.stage, status = excluded.status, attempt_no = 1;
  if p_drop_form then delete from public.counselling_assignments where application_id = 'ZZTEST-OT-' || p_id; end if;
  update public.application_manager
     set offer_released_at = (p_expires - 7)::timestamp at time zone 'Asia/Kolkata',
         offer_expires_at = (p_expires + time '23:59')::timestamp at time zone 'Asia/Kolkata',
         enrollment_stage = p_enrol,
         scholarship_pct_1 = coalesce(p_am_pct, scholarship_pct_1)
   where application_id = 'ZZTEST-OT-' || p_id;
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
returns text language sql as $$ select format('select public.vsat_offer_tracker(%L::jsonb)', p::text) $$;

-- the test cells only, as "campus|last date|offers|paid|lapsed|cancelled|pending|started|net_sum|net_n|paid_net_sum|paid_net_n", sorted
create or replace function pg_temp.cells(r jsonb, d uuid)
returns text language sql as $$
  select coalesce(string_agg(concat_ws('|', c->>'campus', c->>'last_date', c->>'offers', c->>'paid', c->>'lapsed', c->>'cancelled', c->>'pending',
                                       c->>'payment_started', c->>'net_sum', c->>'net_n', c->>'paid_net_sum', c->>'paid_net_n'), ' ; '
                             order by c->>'last_date', c->>'campus'), '')
    from jsonb_array_elements(coalesce(r->'cells', '[]'::jsonb)) c where (c->>'exam_date_id')::uuid = d
$$;

create or replace function pg_temp.states(r jsonb)
returns text language sql as $$
  select coalesce(string_agg(replace(x->>'application_id', 'ZZTEST-OT-', '') || '=' || (x->>'state') || ':' || coalesce(x->>'net_fee', '-'), ',' order by x->>'application_id'), '')
    from jsonb_array_elements(coalesce(r->'list', '[]'::jsonb)) x where x->>'application_id' like 'ZZTEST-OT-%'
$$;

create or replace function pg_temp.run_vsat_offer_tracker_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; adm_pune uuid; ivw uuid; usr uuid; d1 uuid; d2 uuid; r jsonb; fp numeric; fg numeric; exp1 text; got text;
  pune text := 'Ajeenkya DY Patil University — Pune'; ggn text := 'Sushant University — Gurugram';
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zztest-ot-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    adm_pune := pg_temp.mk_user('zztest-ot-adm-pune@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (adm_pune, 'admissions', 'pune');
    ivw := pg_temp.mk_user('zztest-ot-ivw@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (ivw, 'interviewer', null);
    usr := pg_temp.mk_user('zztest-ot-user@example.invalid');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, enabled)
    values ('ZZTEST OT VSAT A', 'ZZTEST', date '2030-01-05', timestamptz '2030-01-05 10:00+05:30', timestamptz '2030-01-05 12:00+05:30', false) returning id into d1;
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, enabled)
    values ('ZZTEST OT VSAT B', 'ZZTEST', date '2030-01-12', timestamptz '2030-01-12 10:00+05:30', timestamptz '2030-01-12 12:00+05:30', false) returning id into d2;

    -- VSAT A:  A Pune 35% pending (24 Jan) · B Pune 10% paid (24 Jan) · C Gurugram 40% payment started (24 Jan)
    --          D Gurugram 20% lapsed (20 Jan) · E Pune 25% cancelled (25 Jan) · F Pune, no counselling form, 30% on the application (25 Jan)
    --          G Gurugram counselled (not an offer → not counted)
    -- VSAT B:  I Gurugram 0% pending (28 Jan)
    perform pg_temp.mk_offer('A', d1, pune, 'offer_sent',      date '2030-01-24', 35, null);
    perform pg_temp.mk_offer('B', d1, pune, 'enrolled',        date '2030-01-24', 10, null, 'approved');
    perform pg_temp.mk_offer('C', d1, ggn,  'offer_sent',      date '2030-01-24', 40, null, 'initiated');
    perform pg_temp.mk_offer('D', d1, ggn,  'offer_lapsed',    date '2030-01-20', 20, null);
    perform pg_temp.mk_offer('E', d1, pune, 'offer_cancelled', date '2030-01-25', 25, null);
    perform pg_temp.mk_offer('F', d1, pune, 'offer_sent',      date '2030-01-25', 30, 30, 'not_initiated', true);
    perform pg_temp.mk_offer('G', d1, ggn,  'counselled',      date '2030-01-24', 15, null);
    perform pg_temp.mk_offer('I', d2, ggn,  'offer_sent',      date '2030-01-28', 0, null);

    -- ════ A. access ════
    r := pg_temp.call_as(null, pg_temp.rpc('{}'), true);
    t_name := t_name || text 'A anon cannot call it'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(usr, pg_temp.rpc('{}'));
    t_name := t_name || text 'A a signed-in user with no VSAT role is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(ivw, pg_temp.rpc('{}'));
    t_name := t_name || text 'A an interviewer is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');

    -- ════ B. what is counted (admin) ════
    r := pg_temp.call_as(adm, pg_temp.rpc('{}'));
    fp := (r->'fees'->>'pune')::numeric; fg := (r->'fees'->>'gurugram')::numeric;
    t_name := t_name || text 'B each offer gets the right state and fee after scholarship (G is not an offer)';
    got := pg_temp.states(r);
    exp1 := concat('A=pending:', round(fp * 0.65), ',B=paid:', round(fp * 0.90), ',C=payment_started:', round(fg * 0.60),
                   ',D=lapsed:', round(fg * 0.80), ',E=cancelled:', round(fp * 0.75), ',F=pending:', round(fp * 0.70), ',I=pending:', round(fg));
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);

    t_name := t_name || text 'B cells of VSAT A: one per campus × last date, with counts and fee sums';
    got := pg_temp.cells(r, d1);
    exp1 := concat('gurugram|2030-01-20|1|0|1|0|0|0|', round(fg * 0.80), '|1|0|0', ' ; ',
                   'gurugram|2030-01-24|1|0|0|0|1|1|', round(fg * 0.60), '|1|0|0', ' ; ',
                   'pune|2030-01-24|2|1|0|0|1|0|', round(fp * 0.65) + round(fp * 0.90), '|2|', round(fp * 0.90), '|1', ' ; ',
                   'pune|2030-01-25|2|0|0|1|1|0|', round(fp * 0.75) + round(fp * 0.70), '|2|0|0');
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);

    t_name := t_name || text 'B VSAT B is its own cell (VSAT-wise split works)';
    got := pg_temp.cells(r, d2); exp1 := concat('gurugram|2030-01-28|1|0|0|0|1|0|', round(fg), '|1|0|0');
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);

    t_name := t_name || text 'B a cell carries its VSAT label and exam date';
    t_det := t_det || coalesce((select c::text from jsonb_array_elements(r->'cells') c where (c->>'exam_date_id')::uuid = d2), 'none');
    t_pass := t_pass || exists (select 1 from jsonb_array_elements(r->'cells') c where (c->>'exam_date_id')::uuid = d2
                                and c->>'vsat' = 'ZZTEST OT VSAT B' and c->>'exam_date' = '2030-01-12');

    t_name := t_name || text 'B the list has India-time last dates and the scholarship used';
    t_det := t_det || coalesce((select x::text from jsonb_array_elements(r->'list') x where x->>'application_id' = 'ZZTEST-OT-F'), 'none');
    t_pass := t_pass || exists (select 1 from jsonb_array_elements(r->'list') x where x->>'application_id' = 'ZZTEST-OT-F'
                                and x->>'last_date' = '2030-01-25' and (x->>'scholarship_pct')::numeric = 30 and x->>'vsat' = 'ZZTEST OT VSAT A');

    -- ════ C. campus ════
    r := pg_temp.call_as(adm, pg_temp.rpc('{"campus":"gurugram"}'));
    t_name := t_name || text 'C campus filter gurugram: only C, D, I';
    got := pg_temp.states(r); t_det := t_det || got; t_pass := t_pass || (got ~ '^C=payment_started:\d+,D=lapsed:\d+,I=pending:\d+$');
    r := pg_temp.call_as(adm_pune, pg_temp.rpc('{}'));
    t_name := t_name || text 'C Pune admissions see only Pune offers (A, B, E, F)';
    got := pg_temp.states(r); t_det := t_det || got; t_pass := t_pass || (got ~ '^A=pending:\d+,B=paid:\d+,E=cancelled:\d+,F=pending:\d+$');
    r := pg_temp.call_as(adm_pune, pg_temp.rpc('{"campus":"gurugram"}'));
    t_name := t_name || text 'C Pune admissions asking for Gurugram get no test offers';
    got := pg_temp.states(r); t_det := t_det || coalesce(nullif(got, ''), '(none)'); t_pass := t_pass || (got = '');

    -- ════ D. bad input ════
    r := pg_temp.call_as(adm, pg_temp.rpc('{"vsat":"x"}'));
    t_name := t_name || text 'D an unknown key is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' like 'UNKNOWN_KEY%');
    r := pg_temp.call_as(adm, pg_temp.rpc('{"campus":"delhi"}'));
    t_name := t_name || text 'D an unknown campus is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: campus');
    r := pg_temp.call_as(adm, 'select public.vsat_offer_tracker(''[]''::jsonb)');
    t_name := t_name || text 'D a request that is not an object is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_REQUEST');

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

select * from pg_temp.run_vsat_offer_tracker_tests();
