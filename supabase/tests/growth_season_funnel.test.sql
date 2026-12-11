-- Growth → Season Dashboard · VSAT funnel · tests for migration 0229 — STAGING ONLY
--
-- How to run: apply 0229 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names), dated 2095 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
-- Every count is checked as a difference from a baseline taken before the fake rows are made.
-- A result is written "leads/paid/slot/attempted/pi_selected/pi_appeared/couns_selected/couns_appeared/seat_blocked".
--
-- Fake students (window = March 2095; "hist" = rows in vsat_stage_history):
--   F1  lead only                                           → leads
--   F2  paid, no application                                → paid
--   F3  paid, exam date                                     → slot
--   F4  + exam given                                        → attempted
--   F5  + hist vsat_cleared                                 → selected for PI
--   F6  + hist vsat_cleared, interview_scheduled (absent)   → selected for PI, did not appear
--   F7  + hist interviewed (vsat_cleared skipped)           → appeared for PI (and selected)
--   F8  + hist vsat_cleared, pi_not_appeared                → selected for PI, did not appear
--   F9  + current pipeline stage pi_cleared                 → selected for counselling
--   F10 + hist pi_cleared, counselling_scheduled (absent)   → selected for counselling, did not appear
--   F11 + hist counselled                                   → appeared for counselling
--   F12 + hist counselled, enrollment approved              → seat blocked
--   F13 lead in March, paid in February, exam given, hist counselled → a March lead; February's funnel from Paid on
--   F14 lead in February, paid in March, hist counselled    → in the March funnel from Paid on
--   F15 + hist counselled twice, interviewed                → counted once
--   F16 staff (@vedam.org), paid, hist counselled           → not counted anywhere
--   F17 + hist vsat_not_cleared                             → attempted, not selected for PI
--   F18 paid, application with no exam date, exam not given, hist interviewed → counts in every step down to Appeared for PI
-- March:    16/15/14/13/11/8/6/4/1, seat blocked after refund = null
-- February: 1/1/1/1/1/1/1/1/0 (F14 is February's lead, F13 February's paid student)

create or replace function pg_temp.sf_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- a fake lead registered p_reg
create or replace function pg_temp.sf_lead(p_n int, p_reg timestamptz, p_email text default null)
returns uuid language plpgsql as $$
declare u uuid := pg_temp.sf_user('zztest-sf-' || p_n || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, utm_medium, utm_campaign, created_at, user_registration_date)
  values (u, 'ZZTEST SF ' || p_n, coalesce(p_email, 'zzsf-' || p_n || '@example.invalid'), 'whatsapp', 'zzmed', 'zz sf', p_reg, p_reg)
  on conflict (lead_id) do update set registered_email = excluded.registered_email, created_at = excluded.created_at,
    user_registration_date = excluded.user_registration_date;
  return u;
end $$;

create or replace function pg_temp.sf_pay(p_uid uuid, p_n int, p_at timestamptz)
returns void language sql as $$
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_uid, p_at, 'ZZ0229-' || p_n, 'simulated', 'ZZ0229-' || p_n, 500, 'INR');
$$;

-- an application: with an exam date (slot), exam given, enrollment approved
create or replace function pg_temp.sf_app(p_uid uuid, p_n int, p_slot boolean, p_given boolean, p_enrolled boolean default false)
returns void language plpgsql as $$
begin
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, primary_utm_source)
  values ('ZZ0229-' || p_n, p_uid, 'ZZ0229-' || p_n, 'ZZTEST 0229 ' || p_n, 'zztest-0229-' || p_n || '@example.invalid', 'whatsapp');
  if p_slot then
    update public.application_manager set exam_date_id = (select id from public.vsat_exam_dates order by exam_date limit 1)
     where application_id = 'ZZ0229-' || p_n;
  end if;
  if p_given then
    update public.application_manager set exam_given = true where application_id = 'ZZ0229-' || p_n;
  end if;
  if p_enrolled then
    update public.application_manager set enrollment_stage = 'approved', enrollment_paid_at = '2095-03-20 12:00+05:30'
     where application_id = 'ZZ0229-' || p_n;
  end if;
end $$;

create or replace function pg_temp.sf_hist(p_n int, p_stage text, p_status text default 'active')
returns void language sql as $$
  insert into public.vsat_stage_history (application_id, attempt_no, from_stage, to_stage, from_status, to_status, reason, source)
  values ('ZZ0229-' || p_n, 1, null, p_stage, null, p_status, 'ZZTEST 0229', 'manual');
$$;

create or replace function pg_temp.sf_call(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then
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
  return jsonb_build_object('sqlstate', sqlstate, 'message', left(sqlerrm, 200));
end $$;

create or replace function pg_temp.sf_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- "a/b/c/…": each step of answer a minus the same step of answer b (the refund step is left out)
create or replace function pg_temp.sf_sig(a jsonb, b jsonb)
returns text language sql as $$
  select string_agg(((x.e->>'n')::bigint - (y.e->>'n')::bigint)::text, '/' order by x.i)
    from jsonb_array_elements(a->'steps') with ordinality x(e, i)
    join jsonb_array_elements(b->'steps') with ordinality y(e, i) on y.i = x.i
   where x.e->>'step' <> 'seat_blocked_after_refund'
$$;

create or replace function pg_temp.run_season_funnel_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; usr uuid; r jsonb; r0 jsonb; f0 jsonb; q jsonb; k jsonb; s text; ok boolean; n bigint;
  l uuid[] := '{}'; i int;
  mar jsonb := '{"from":"2095-03-01","to":"2095-03-31"}'::jsonb;
  feb jsonb := '{"from":"2095-02-01","to":"2095-02-28"}'::jsonb;
  m1 timestamptz := '2095-03-05 12:00+05:30'; f1 timestamptz := '2095-02-10 12:00+05:30';
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.sf_user('zztest-sf-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.sf_user('zztest-sf-user@example.invalid');

    -- A · security
    r := pg_temp.sf_call(null, pg_temp.sf_rpc('growth_season_funnel', mar), true);
    tn := tn || text 'A anon cannot call growth_season_funnel (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.sf_call(usr, pg_temp.sf_rpc('growth_season_funnel', mar));
    tn := tn || text 'A a signed-in non-admin gets FORBIDDEN'; td := td || r::text; tp := tp || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.sf_call(adm, 'select to_jsonb(count(*)) from public.growth__season_funnel(date ''2095-03-01'', date ''2095-03-31'', null)');
    tn := tn || text 'A the private helper is not callable, even by an admin (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    select count(*) into n from pg_proc p
     where p.oid in ('public.growth_season_funnel(jsonb)'::regprocedure, 'public.growth__season_funnel(date, date, date)'::regprocedure)
       and p.prosecdef and p.proconfig = array['search_path=""'];
    tn := tn || text 'A both functions: SECURITY DEFINER, search_path empty'; td := td || n::text; tp := tp || (n = 2);
    ok := has_function_privilege('authenticated', 'public.growth_season_funnel(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_season_funnel(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth__season_funnel(date, date, date)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__season_funnel(date, date, date)', 'execute')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name in ('growth_season_funnel', 'growth__season_funnel') and grantee = 'PUBLIC');
    tn := tn || text 'A grants: the RPC is for authenticated only, the helper for no browser role, nothing for PUBLIC'; td := td || ok::text; tp := tp || ok;

    -- B · bad requests
    r := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', mar || '{"evil":1}'));
    tn := tn || text 'B an unknown key is refused'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: evil');
    r := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', '{}'));
    tn := tn || text 'B no dates → REQUIRED: from'; td := td || r::text; tp := tp || (r->>'message' = 'REQUIRED: from');
    r := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', '{"from":"2095-03-31","to":"2095-03-01"}'));
    tn := tn || text 'B From after To → BAD_VALUE: to'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: to');
    r := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', jsonb_build_object('from', '2095-03-01''; drop table public.lead_manager; --', 'to', '2095-03-31')));
    tn := tn || text 'B SQL text in a date is refused as a bad value'; td := td || r::text;
    tp := tp || (r->>'message' = 'BAD_VALUE: from' and to_regclass('public.lead_manager') is not null);
    r := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', '{"campaign_id":"not-a-uuid"}'));
    tn := tn || text 'B a campaign id that is not a uuid → BAD_VALUE: campaign_id'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: campaign_id');
    r := pg_temp.sf_call(adm, 'select public.growth_season_funnel(null::jsonb)');
    tn := tn || text 'B a null request → BAD_REQUEST'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_REQUEST');

    -- C · shape (baseline, before the fake rows)
    r0 := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', mar));
    f0 := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', feb));
    s := (select string_agg(e->>'step', ',' order by x.ord) from jsonb_array_elements(r0->'steps') with ordinality x(e, ord));
    tn := tn || text 'C the answer always has the 10 steps, in order'; td := td || coalesce(s, r0::text);
    tp := tp || (s = 'leads,paid,slot,attempted,pi_selected,pi_appeared,couns_selected,couns_appeared,seat_blocked,seat_blocked_after_refund');

    -- the fake students
    for i in 1..18 loop
      l := l || pg_temp.sf_lead(i, case when i = 14 then f1 else m1 end, case when i = 16 then 'zzsf-16@VEDAM.org' end);
    end loop;
    for i in 2..18 loop
      if i <> 13 then perform pg_temp.sf_pay(l[i], i, m1); end if;
    end loop;
    perform pg_temp.sf_pay(l[13], 13, f1);
    perform pg_temp.sf_app(l[3], 3, true, false);
    for i in 4..17 loop
      perform pg_temp.sf_app(l[i], i, true, true, i = 12);
    end loop;
    perform pg_temp.sf_hist(5, 'vsat_cleared');
    perform pg_temp.sf_hist(6, 'vsat_cleared'); perform pg_temp.sf_hist(6, 'interview_scheduled', 'absent');
    perform pg_temp.sf_hist(7, 'interviewed');
    perform pg_temp.sf_hist(8, 'vsat_cleared'); perform pg_temp.sf_hist(8, 'pi_not_appeared');
    update public.vsat_pipeline set stage = 'pi_cleared', status = 'active' where application_id = 'ZZ0229-9';
    perform pg_temp.sf_hist(10, 'pi_cleared'); perform pg_temp.sf_hist(10, 'counselling_scheduled', 'absent');
    perform pg_temp.sf_hist(11, 'counselled');
    perform pg_temp.sf_hist(12, 'counselled');
    perform pg_temp.sf_hist(13, 'counselled');
    perform pg_temp.sf_hist(14, 'counselled');
    perform pg_temp.sf_hist(15, 'counselled'); perform pg_temp.sf_hist(15, 'counselled'); perform pg_temp.sf_hist(15, 'interviewed');
    perform pg_temp.sf_hist(16, 'counselled');
    perform pg_temp.sf_hist(17, 'vsat_not_cleared');
    perform pg_temp.sf_app(l[18], 18, false, false);
    perform pg_temp.sf_hist(18, 'interviewed');

    -- D · the steps
    r := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', mar));
    s := pg_temp.sf_sig(r, r0);
    tn := tn || text 'D March: 16/15/14/13/11/8/6/4/1'; td := td || coalesce(s, r::text); tp := tp || (s = '16/15/14/13/11/8/6/4/1');
    tn := tn || text 'D seat blocked after refund is null (no refund data)'; td := td || coalesce((r->'steps'->9)::text, r::text);
    tp := tp || (r->'steps'->9->>'step' = 'seat_blocked_after_refund' and jsonb_typeof(r->'steps'->9->'n') = 'null');
    q := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', feb));
    s := pg_temp.sf_sig(q, f0);
    tn := tn || text 'D February: only F14 registered then; only F13 paid then (slot, exam, reached counselling)'; td := td || coalesce(s, q::text);
    tp := tp || (s = '1/1/1/1/1/1/1/1/0');

    -- E · the funnel's first steps are the cards
    k := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_counts', mar));
    s := format('%s=%s %s=%s', r->'steps'->0->>'n', k->>'leads', r->'steps'->1->>'n', k->>'paid');
    tn := tn || text 'E Leads and Paid equal the Total Leads and Paid Applications cards'; td := td || s;
    tp := tp || ((r->'steps'->0->>'n')::bigint = (k->>'leads')::bigint and (r->'steps'->1->>'n')::bigint = (k->>'paid')::bigint);
    tn := tn || text 'E the answer echoes the window and holds counts only'; td := td || (r - 'steps')::text;
    tp := tp || (r->>'from' = '2095-03-01' and r->>'to' = '2095-03-31' and (r->>'locked')::boolean = false
                 and (select array_agg(x order by x) from jsonb_object_keys(r) x) = array['campaign', 'from', 'locked', 'steps', 'to']
                 and (select bool_and((select array_agg(y order by y) from jsonb_object_keys(e) y) = array['n', 'step']) from jsonb_array_elements(r->'steps') e));
    q := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', mar));
    tn := tn || text 'E asking twice gives the same answer'; td := td || (q = r)::text; tp := tp || (q = r);
    ok := (select bool_and(coalesce((x.e->>'n')::bigint <= (y.e->>'n')::bigint, true))
             from jsonb_array_elements(r->'steps') with ordinality x(e, i)
             join jsonb_array_elements(r->'steps') with ordinality y(e, i) on y.i = x.i - 1
            where x.i between 3 and 9);
    tn := tn || text 'E from Paid down, no step is larger than the step above it'; td := td || coalesce(ok::text, r::text); tp := tp || coalesce(ok, false);

    -- F · live changes
    update public.application_manager set enrollment_stage = 'not_initiated' where application_id = 'ZZ0229-12';
    q := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', mar));
    s := pg_temp.sf_sig(q, r0);
    tn := tn || text 'F enrollment no longer approved: seat blocked goes down by one, nothing else moves'; td := td || coalesce(s, q::text);
    tp := tp || (s = '16/15/14/13/11/8/6/4/0');
    delete from public.vsat_payments where payment_ref = 'ZZ0229-11';
    q := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', mar));
    s := pg_temp.sf_sig(q, r0);
    tn := tn || text 'F F11 has no payment any more: it leaves every step from Paid down'; td := td || coalesce(s, q::text);
    tp := tp || (s = '16/14/13/12/10/7/5/3/0');

    -- G · read only
    select (select count(*) from public.lead_manager) + (select count(*) from public.vsat_payments) + (select count(*) from public.application_manager)
         + (select count(*) from public.vsat_pipeline) + (select count(*) from public.vsat_stage_history) into n;
    perform pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_funnel', mar));
    tn := tn || text 'G reading changes no row'; td := td || n::text;
    tp := tp || (n = (select count(*) from public.lead_manager) + (select count(*) from public.vsat_payments) + (select count(*) from public.application_manager)
                    + (select count(*) from public.vsat_pipeline) + (select count(*) from public.vsat_stage_history));
    k := pg_temp.sf_call(adm, pg_temp.sf_rpc('growth_season_counts', mar));
    tn := tn || text 'G growth_season_counts still answers with its own keys only'; td := td || k::text;
    tp := tp || (k ? 'leads' and k ? 'paid' and k ? 'enrolled' and not k ? 'steps');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_season_funnel_tests();
