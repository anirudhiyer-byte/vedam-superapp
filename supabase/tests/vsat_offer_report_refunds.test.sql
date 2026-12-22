-- VSAT → Offer Tracker "as on date" report + refunds · tests for migration 0271 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- Nothing is left behind: all test data lives in a block rolled back with a private error code (ZDONE) at the end.
-- Fake data only (@example.invalid, ZZTEST-OR ids). Every check reads only the two test VSATs / ZZTEST-OR applications.
-- Dates are relative to "today in India" (T), so the file keeps working on any day.
-- Campus fees for the expected ARPU are read from the function's own "fees".
--
-- Timeline (T = today in India)                         released   last date   paid     other
--   A Pune      35%  offer sent                          T-10       T+5         —
--   B Pune      10%  enrolled                            T-10       T-3         T-5
--   C Gurugram  40%  offer sent, payment started         T-6        T+1         —
--   D Gurugram  20%  offer lapsed (no event → last date) T-12       T-5         —
--   E Pune      25%  offer cancelled (event at T-7)      T-10       T-3         —
--   F Pune      30%  enrolled → refund requested + completed today (admin)     T-9
--   G Gurugram   0%  enrolled → refund requested, withdrawn, requested again   T-3   (released T-8)
--   H Pune      15%  offer sent                          T-2        T+5         —
--   K Pune       5%  enrolled → refund requested by Pune admissions            T-6   (released T-10)
--   U Pune      20%  offer sent with no release date anywhere → "undated", never counted
--   Z Gurugram       counselled (not an offer)
--   I Gurugram   0%  offer sent, on the second test VSAT  T-3        T+4         —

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

-- an India date + hour → timestamptz
create or replace function pg_temp.at(p_d date, p_h int)
returns timestamptz language sql immutable as $$ select (p_d + make_time(p_h, 0, 0))::timestamp at time zone 'Asia/Kolkata' $$;

-- one offer: lead + application on a test VSAT, counselling form (the offer release needs the %), the stage, then the
-- dates are set by hand (the stage trigger writes "now"; nothing else in the test depends on that)
create or replace function pg_temp.mk_offer(p_id text, p_date uuid, p_campus text, p_stage text, p_pct numeric,
                                            p_released date, p_expires date, p_paid date default null, p_enrol text default 'not_initiated')
returns void language plpgsql as $$
declare u uuid := pg_temp.mk_user('zztest-or-' || lower(p_id) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email) values (u, 'ZZTEST OR ' || p_id, 'zztest-or-' || lower(p_id) || '@example.invalid')
  on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, campus_applied, exam_date_id,
                                           scholarship_pct_1, scholarship_percentage)
  values ('ZZTEST-OR-' || p_id, u, 'ZZTEST-OR-' || p_id, 'ZZTEST OR ' || p_id, p_campus, p_date, p_pct, p_pct);
  insert into public.counselling_assignments (application_id, attempt_no, scholarship_pct, created_at) values ('ZZTEST-OR-' || p_id, 1, p_pct, now());
  insert into public.vsat_pipeline (application_id, attempt_no, stage, status) values ('ZZTEST-OR-' || p_id, 1, p_stage, 'active')
  on conflict (application_id) do update set stage = excluded.stage, status = excluded.status, attempt_no = 1;
  update public.application_manager
     set offer_released_at = pg_temp.at(p_released, 10),
         offer_expires_at  = case when p_expires is not null then pg_temp.at(p_expires, 0) + interval '23 hours 59 minutes' end,
         enrollment_stage  = p_enrol,
         enrollment_amount = case when p_paid is not null then 50000 end,
         enrollment_paid_at = case when p_paid is not null then pg_temp.at(p_paid, 12) end
   where application_id = 'ZZTEST-OR-' || p_id;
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

create or replace function pg_temp.rep(p jsonb)
returns text language sql as $$ select format('select public.vsat_offer_report(%L::jsonb)', p::text) $$;
create or replace function pg_temp.ref(p jsonb)
returns text language sql as $$ select format('select public.vsat_offer_refund(%L::jsonb)', p::text) $$;

-- the test cells of one VSAT: "campus|offers|paid|refund_requested|refunded|refund_amount|lapsed|cancelled|pending|started|net_sum|net_n|paid_net_sum|paid_net_n"
create or replace function pg_temp.cells(r jsonb, d uuid)
returns text language sql as $$
  select coalesce(string_agg(concat_ws('|', c->>'campus', c->>'offers', c->>'paid', c->>'refund_requested', c->>'refunded', c->>'refund_amount',
                                       c->>'lapsed', c->>'cancelled', c->>'pending', c->>'payment_started',
                                       c->>'net_sum', c->>'net_n', c->>'paid_net_sum', c->>'paid_net_n'), ' ; ' order by c->>'campus'), '')
    from jsonb_array_elements(coalesce(r->'cells', '[]'::jsonb)) c where (c->>'exam_date_id')::uuid = d
$$;

create or replace function pg_temp.states(r jsonb)
returns text language sql as $$
  select coalesce(string_agg(replace(x->>'application_id', 'ZZTEST-OR-', '') || '=' || (x->>'state'), ',' order by x->>'application_id'), '')
    from jsonb_array_elements(coalesce(r->'list', '[]'::jsonb)) x where x->>'application_id' like 'ZZTEST-OR-%'
$$;

create or replace function pg_temp.cell(p_campus text, p_vals numeric[])
returns text language sql immutable as $$ select p_campus || '|' || array_to_string(p_vals, '|') $$;

create or replace function pg_temp.run_vsat_offer_report_refunds_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; adm_pune uuid; ivw uuid; usr uuid; d1 uuid; d2 uuid; r jsonb; fp numeric; fg numeric; exp1 text; got text;
  t date := (now() at time zone 'Asia/Kolkata')::date;
  pune text := 'Ajeenkya DY Patil University — Pune'; ggn text := 'Sushant University — Gurugram';
  nA numeric; nB numeric; nC numeric; nD numeric; nE numeric; nF numeric; nG numeric; nH numeric; nK numeric; nI numeric;
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zztest-or-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    adm_pune := pg_temp.mk_user('zztest-or-adm-pune@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (adm_pune, 'admissions', 'pune');
    ivw := pg_temp.mk_user('zztest-or-ivw@example.invalid');
    insert into public.vsat_team (user_id, role, campus) values (ivw, 'interviewer', null);
    usr := pg_temp.mk_user('zztest-or-user@example.invalid');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, enabled)
    values ('ZZTEST OR VSAT A', 'ZZTEST', date '2030-01-05', timestamptz '2030-01-05 10:00+05:30', timestamptz '2030-01-05 12:00+05:30', false) returning id into d1;
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, enabled)
    values ('ZZTEST OR VSAT B', 'ZZTEST', date '2030-01-12', timestamptz '2030-01-12 10:00+05:30', timestamptz '2030-01-12 12:00+05:30', false) returning id into d2;

    perform pg_temp.mk_offer('A', d1, pune, 'offer_sent',      35, t - 10, t + 5);
    perform pg_temp.mk_offer('B', d1, pune, 'enrolled',        10, t - 10, t - 3, t - 5, 'approved');
    perform pg_temp.mk_offer('C', d1, ggn,  'offer_sent',      40, t - 6,  t + 1, null, 'initiated');
    perform pg_temp.mk_offer('D', d1, ggn,  'offer_lapsed',    20, t - 12, t - 5);
    perform pg_temp.mk_offer('E', d1, pune, 'offer_cancelled', 25, t - 10, t - 3);
    insert into public.vsat_offer_events (application_id, attempt_no, kind, created_at) values ('ZZTEST-OR-E', 1, 'cancelled', pg_temp.at(t - 7, 15));
    perform pg_temp.mk_offer('F', d1, pune, 'enrolled',        30, t - 11, t - 4, t - 9, 'approved');
    perform pg_temp.mk_offer('G', d1, ggn,  'enrolled',         0, t - 8,  t - 1, t - 3, 'approved');
    perform pg_temp.mk_offer('H', d1, pune, 'offer_sent',      15, t - 2,  t + 5);
    perform pg_temp.mk_offer('K', d1, pune, 'enrolled',         5, t - 10, t - 3, t - 6, 'approved');
    perform pg_temp.mk_offer('U', d1, pune, 'offer_sent',      20, t - 5,  t + 2);
    update public.application_manager set offer_released_at = null where application_id = 'ZZTEST-OR-U';
    delete from public.vsat_offer_events where application_id = 'ZZTEST-OR-U';
    delete from public.vsat_stage_history where application_id = 'ZZTEST-OR-U';
    perform pg_temp.mk_offer('Z', d1, ggn,  'counselled',      15, t - 5,  t + 2);
    perform pg_temp.mk_offer('I', d2, ggn,  'offer_sent',       0, t - 3,  t + 4);

    -- ════ A. access ════
    r := pg_temp.call_as(null, pg_temp.rep('{}'), true);
    t_name := t_name || text 'A anon cannot open the report'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(usr, pg_temp.rep('{}'));
    t_name := t_name || text 'A a user with no VSAT role cannot open the report'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(ivw, pg_temp.rep('{}'));
    t_name := t_name || text 'A an interviewer cannot open the report'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(null, pg_temp.ref('{"application_id":"ZZTEST-OR-F","action":"request"}'), true);
    t_name := t_name || text 'A anon cannot mark a refund'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(usr, pg_temp.ref('{"application_id":"ZZTEST-OR-F","action":"request"}'));
    t_name := t_name || text 'A a user with no VSAT role cannot mark a refund'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(ivw, pg_temp.ref('{"application_id":"ZZTEST-OR-F","action":"request"}'));
    t_name := t_name || text 'A an interviewer cannot mark a refund'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(adm_pune, pg_temp.ref('{"application_id":"ZZTEST-OR-G","action":"request"}'));
    t_name := t_name || text 'A Pune admissions cannot mark a refund for a Gurugram student'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(adm, 'select to_jsonb(count(*)) from public.vsat_offer_refunds');
    t_name := t_name || text 'A even an admin cannot read the refund table directly'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(adm, 'select to_jsonb(count(*)) from public.vsat_offer_refund_events');
    t_name := t_name || text 'A even an admin cannot read the refund log directly'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');

    -- ════ R. refund actions ════
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-A","action":"request"}'));
    t_name := t_name || text 'R an offer that is not paid cannot get a refund'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'NOT_PAID');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-F","action":"request","note":"Parent asked"}'));
    t_name := t_name || text 'R admin requests a refund for F'; t_det := t_det || r::text; t_pass := t_pass || (r->>'refund_status' = 'requested' and r->>'refunded_at' is null);
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-F","action":"request"}'));
    t_name := t_name || text 'R a second request is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'ALREADY_REQUESTED');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-F","action":"complete","amount":60000}'));
    t_name := t_name || text 'R a refund above the seat fee paid is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'AMOUNT_TOO_HIGH');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-F","action":"complete"}'));
    t_name := t_name || text 'R completing with no amount refunds the seat fee paid (50000)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'refund_status' = 'completed' and (r->>'refund_amount')::numeric = 50000 and r->>'refunded_at' is not null);
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-F","action":"complete"}'));
    t_name := t_name || text 'R a completed refund cannot be completed again'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'ALREADY_REFUNDED');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-F","action":"withdraw"}'));
    t_name := t_name || text 'R a completed refund cannot be withdrawn'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'REFUND_DONE');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-F","action":"request"}'));
    t_name := t_name || text 'R a request after a completed refund is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'ALREADY_REFUNDED');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-G","action":"request"}'));
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-G","action":"withdraw"}'));
    t_name := t_name || text 'R a refund request can be withdrawn'; t_det := t_det || r::text;
    t_pass := t_pass || (r ? 'refund_status' and r->>'refund_status' is null and not exists (select 1 from public.vsat_offer_refunds where application_id = 'ZZTEST-OR-G'));
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-G","action":"withdraw"}'));
    t_name := t_name || text 'R withdrawing when there is no request is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'NO_REFUND');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-G","action":"request"}'));
    r := pg_temp.call_as(adm_pune, pg_temp.ref('{"application_id":"ZZTEST-OR-K","action":"request"}'));
    t_name := t_name || text 'R Pune admissions can request a refund for a Pune student'; t_det := t_det || r::text; t_pass := t_pass || (r->>'refund_status' = 'requested');
    t_name := t_name || text 'R every action is logged with who did it';
    got := (select string_agg(replace(e.application_id, 'ZZTEST-OR-', '') || ':' || e.action || ':' || case e.actor_id when adm then 'admin' when adm_pune then 'pune' else '?' end
                              || coalesce(':' || e.amount::text, ''), ',' order by e.id)
              from public.vsat_offer_refund_events e where e.application_id like 'ZZTEST-OR-%');
    exp1 := 'F:requested:admin,F:completed:admin:50000,G:requested:admin,G:withdrawn:admin,G:requested:admin,K:requested:pune';
    t_det := t_det || (coalesce(got, '(none)') || '  expected ' || exp1); t_pass := t_pass || (got = exp1);
    t_name := t_name || text 'R a refund changes no stage and no application field';
    got := (select string_agg(replace(vp.application_id, 'ZZTEST-OR-', '') || '=' || vp.stage || '/' || am.enrollment_stage, ',' order by vp.application_id)
              from public.vsat_pipeline vp join public.application_manager am using (application_id) where vp.application_id in ('ZZTEST-OR-F', 'ZZTEST-OR-G', 'ZZTEST-OR-K'));
    exp1 := 'F=enrolled/approved,G=enrolled/approved,K=enrolled/approved';
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);

    -- refund input checks
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-B","action":"withdraw"}'));
    t_name := t_name || text 'R withdraw with no refund at all is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'NO_REFUND');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-B","action":"request","amount":100}'));
    t_name := t_name || text 'R an amount is only accepted when completing'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: amount');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-B","action":"complete","amount":"5000"}'));
    t_name := t_name || text 'R an amount that is not a number is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: amount');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-B","action":"complete","amount":-5}'));
    t_name := t_name || text 'R a negative amount is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: amount');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-B","action":"delete"}'));
    t_name := t_name || text 'R an unknown action is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: action');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-B","action":"request","status":"completed"}'));
    t_name := t_name || text 'R an extra key (like status) is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' like 'UNKNOWN_KEY%');
    r := pg_temp.call_as(adm, pg_temp.ref(jsonb_build_object('application_id', 'ZZTEST-OR-B', 'action', 'request', 'note', repeat('x', 501))));
    t_name := t_name || text 'R a note over 500 characters is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: note');
    r := pg_temp.call_as(adm, pg_temp.ref('{"application_id":"ZZTEST-OR-NOPE","action":"request"}'));
    t_name := t_name || text 'R an unknown application is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'NOT_FOUND');
    r := pg_temp.call_as(adm, 'select public.vsat_offer_refund(''[]''::jsonb)');
    t_name := t_name || text 'R a request that is not an object is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_REQUEST');
    t_name := t_name || text 'R refused calls wrote nothing for B';
    got := (select count(*)::text from public.vsat_offer_refund_events where application_id = 'ZZTEST-OR-B') || '/'
        || (select count(*)::text from public.vsat_offer_refunds where application_id = 'ZZTEST-OR-B');
    t_det := t_det || got; t_pass := t_pass || (got = '0/0');

    -- ════ B. report as on today (the default) ════
    r := pg_temp.call_as(adm, pg_temp.rep('{}'));
    fp := (r->'fees'->>'pune')::numeric; fg := (r->'fees'->>'gurugram')::numeric;
    nA := round(fp * 0.65); nB := round(fp * 0.90); nE := round(fp * 0.75); nF := round(fp * 0.70); nH := round(fp * 0.85); nK := round(fp * 0.95);
    nC := round(fg * 0.60); nD := round(fg * 0.80); nG := round(fg); nI := round(fg);
    t_name := t_name || text 'B no as_on → today in India';
    t_det := t_det || (coalesce(r->>'as_on', 'null') || ' / ' || t::text); t_pass := t_pass || (r->>'as_on' = t::text and r->>'today' = t::text);
    t_name := t_name || text 'B today: every test offer gets its state (U undated and Z not an offer are left out)';
    got := pg_temp.states(r); exp1 := 'A=pending,B=paid,C=payment_started,D=lapsed,E=cancelled,F=refunded,G=refund_requested,H=pending,I=pending,K=refund_requested';
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);
    t_name := t_name || text 'B today: an offer with no release date is counted as undated';
    t_det := t_det || coalesce(r->>'undated', 'null'); t_pass := t_pass || (coalesce((r->>'undated')::int, 0) >= 1);
    t_name := t_name || text 'B today: VSAT A cells — refunded seats out of ARPU (Paid), refund requests still in';
    got := pg_temp.cells(r, d1);
    exp1 := pg_temp.cell('gurugram', array[3, 1, 1, 0, 0, 1, 0, 1, 1, nC + nD + nG, 3, nG, 1]) || ' ; '
         || pg_temp.cell('pune',     array[6, 3, 1, 1, 50000, 0, 1, 2, 0, nA + nB + nE + nF + nH + nK, 6, nB + nK, 2]);
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);
    t_name := t_name || text 'B today: VSAT B is its own cell';
    got := pg_temp.cells(r, d2); exp1 := pg_temp.cell('gurugram', array[1, 0, 0, 0, 0, 0, 0, 1, 0, nI, 1, 0, 0]);
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);
    t_name := t_name || text 'B the list carries the refund fields and the seat fee';
    t_det := t_det || coalesce((select x::text from jsonb_array_elements(r->'list') x where x->>'application_id' = 'ZZTEST-OR-F'), 'none');
    t_pass := t_pass || exists (select 1 from jsonb_array_elements(r->'list') x where x->>'application_id' = 'ZZTEST-OR-F'
                                and x->>'refund_status' = 'completed' and (x->>'refund_amount')::numeric = 50000 and (x->>'paid_now')::boolean
                                and (x->>'seat_fee')::numeric = 50000 and x->>'paid_at' is not null);

    -- ════ C. report as on T-4 ════
    r := pg_temp.call_as(adm, pg_temp.rep(jsonb_build_object('as_on', (t - 4)::text)));
    t_name := t_name || text 'C T-4: H not sent yet, F paid (refund came later), G pending (paid T-3), C pending (payment started only shows today)';
    got := pg_temp.states(r); exp1 := 'A=pending,B=paid,C=pending,D=lapsed,E=cancelled,F=paid,G=pending,K=paid';
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);
    t_name := t_name || text 'C T-4: VSAT A cells';
    got := pg_temp.cells(r, d1);
    exp1 := pg_temp.cell('gurugram', array[3, 0, 0, 0, 0, 1, 0, 2, 0, nC + nD + nG, 3, 0, 0]) || ' ; '
         || pg_temp.cell('pune',     array[5, 3, 0, 0, 0, 0, 1, 1, 0, nA + nB + nE + nF + nK, 5, nB + nF + nK, 3]);
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);
    t_name := t_name || text 'C T-4: VSAT B not sent yet → no cell';
    got := pg_temp.cells(r, d2); t_det := t_det || coalesce(nullif(got, ''), '(none)'); t_pass := t_pass || (got = '');

    -- ════ D. report as on T-8 ════
    r := pg_temp.call_as(adm, pg_temp.rep(jsonb_build_object('as_on', (t - 8)::text)));
    t_name := t_name || text 'D T-8: only F paid; B, E, D, K not yet paid / cancelled / lapsed; C and H not sent';
    got := pg_temp.states(r); exp1 := 'A=pending,B=pending,D=pending,E=pending,F=paid,G=pending,K=pending';
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);
    t_name := t_name || text 'D T-8: VSAT A cells';
    got := pg_temp.cells(r, d1);
    exp1 := pg_temp.cell('gurugram', array[2, 0, 0, 0, 0, 0, 0, 2, 0, nD + nG, 2, 0, 0]) || ' ; '
         || pg_temp.cell('pune',     array[5, 1, 0, 0, 0, 0, 0, 4, 0, nA + nB + nE + nF + nK, 5, nF, 1]);
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);

    -- ════ E. campus ════
    r := pg_temp.call_as(adm_pune, pg_temp.rep('{}'));
    t_name := t_name || text 'E Pune admissions see only Pune offers';
    got := pg_temp.states(r); exp1 := 'A=pending,B=paid,E=cancelled,F=refunded,H=pending,K=refund_requested';
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);
    r := pg_temp.call_as(adm, pg_temp.rep('{"campus":"gurugram"}'));
    t_name := t_name || text 'E campus filter gurugram: only C, D, G, I';
    got := pg_temp.states(r); exp1 := 'C=payment_started,D=lapsed,G=refund_requested,I=pending';
    t_det := t_det || (got || '  expected ' || exp1); t_pass := t_pass || (got = exp1);

    -- ════ F. bad report input ════
    r := pg_temp.call_as(adm, pg_temp.rep(jsonb_build_object('as_on', (t + 1)::text)));
    t_name := t_name || text 'F a future date is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: as_on');
    r := pg_temp.call_as(adm, pg_temp.rep('{"as_on":"2026-02-30"}'));
    t_name := t_name || text 'F an impossible date is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: as_on');
    r := pg_temp.call_as(adm, pg_temp.rep('{"as_on":"22-12-2026"}'));
    t_name := t_name || text 'F a date in the wrong format is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: as_on');
    r := pg_temp.call_as(adm, pg_temp.rep('{"as_on":"2023-12-31"}'));
    t_name := t_name || text 'F a date before 2024 is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: as_on');
    r := pg_temp.call_as(adm, pg_temp.rep('{"as_on":20261222}'));
    t_name := t_name || text 'F a date that is not text is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: as_on');
    r := pg_temp.call_as(adm, pg_temp.rep('{"campus":"delhi"}'));
    t_name := t_name || text 'F an unknown campus is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: campus');
    r := pg_temp.call_as(adm, pg_temp.rep('{"vsat":"x"}'));
    t_name := t_name || text 'F an unknown key is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' like 'UNKNOWN_KEY%');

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

select * from pg_temp.run_vsat_offer_report_refunds_tests();
