-- Growth → Season Dashboard · VSAT funnel for Online and for Offline · tests for migration 0230 — STAGING ONLY
--
-- How to run: apply 0230 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names), dated 2095 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
-- Every count is checked as a difference from a baseline taken before the fake rows are made.
-- A result is written "leads/paid/slot/attempted/pi_selected/pi_appeared/couns_selected/couns_appeared/seat_blocked".
--
-- Fake students (window = March 2095; side = the 0226 rule):
--   M1 whatsapp lead, not paid                                              → Online lead
--   M2 whatsapp, paid, application whatsapp, exam date + given, reached counselled  → Online down to Appeared for Counselling
--   M3 schoolconnect, paid, application schoolconnect, exam date + given, enrolled  → Offline down to Seat Blocked
--   M4 whatsapp lead, paid through Elevate (partner payment), exam date             → Offline at every step (proof, 0226 rule)
--   M5 consultant lead, not paid                                            → Offline lead
--   M6 educationfair, paid, no application                                  → Offline lead and paid, nothing below
--   M7 whatsapp lead, paid with a BDM coupon, exam date + given, reached interviewed → Offline at every step (proof, 0226 rule)
--   M8 staff (@vedam.org) schoolconnect, paid                               → not counted anywhere
--   M9 schoolconnect lead in February, paid in March, application without exam date → Offline paid in March, not a March lead
-- Online:  2/1/1/1/1/1/1/1/0
-- Offline: 5/5/3/2/2/2/1/1/1
-- Both:    7/6/4/3/3/3/2/2/1 (= Online + Offline)

create or replace function pg_temp.fm_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.fm_lead(p_n int, p_src text, p_reg timestamptz, p_email text default null)
returns uuid language plpgsql as $$
declare u uuid := pg_temp.fm_user('zztest-fm-' || p_n || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, utm_medium, utm_campaign, created_at, user_registration_date)
  values (u, 'ZZTEST FM ' || p_n, coalesce(p_email, 'zzfm-' || p_n || '@example.invalid'), p_src, 'zzmed', 'zz fm', p_reg, p_reg)
  on conflict (lead_id) do update set registered_email = excluded.registered_email, utm_source = excluded.utm_source,
    utm_medium = excluded.utm_medium, utm_campaign = excluded.utm_campaign, created_at = excluded.created_at,
    user_registration_date = excluded.user_registration_date;
  return u;
end $$;

create or replace function pg_temp.fm_pay(p_uid uuid, p_n int, p_provider text)
returns void language sql as $$
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_uid, '2095-03-06 12:00+05:30', 'ZZ0230-' || p_n, p_provider, 'ZZ0230-' || p_n, 500, 'INR');
$$;

create or replace function pg_temp.fm_app(p_uid uuid, p_n int, p_src text, p_slot boolean, p_given boolean, p_enrolled boolean default false)
returns void language plpgsql as $$
begin
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, primary_utm_source)
  values ('ZZ0230-' || p_n, p_uid, 'ZZ0230-' || p_n, 'ZZTEST 0230 ' || p_n, 'zztest-0230-' || p_n || '@example.invalid', p_src);
  if p_slot then
    update public.application_manager set exam_date_id = (select id from public.vsat_exam_dates order by exam_date limit 1)
     where application_id = 'ZZ0230-' || p_n;
  end if;
  if p_given then
    update public.application_manager set exam_given = true where application_id = 'ZZ0230-' || p_n;
  end if;
  if p_enrolled then
    update public.application_manager set enrollment_stage = 'approved', enrollment_paid_at = '2095-03-20 12:00+05:30'
     where application_id = 'ZZ0230-' || p_n;
  end if;
end $$;

create or replace function pg_temp.fm_hist(p_n int, p_stage text)
returns void language sql as $$
  insert into public.vsat_stage_history (application_id, attempt_no, from_stage, to_stage, from_status, to_status, reason, source)
  values ('ZZ0230-' || p_n, 1, null, p_stage, null, 'active', 'ZZTEST 0230', 'manual');
$$;

create or replace function pg_temp.fm_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.fm_rpc(p jsonb)
returns text language sql as $$ select format('select public.growth_season_funnel(%L::jsonb)', p::text) $$;

-- "a/b/c/…": each step of answer a minus the same step of answer b (the refund step is left out)
create or replace function pg_temp.fm_sig(a jsonb, b jsonb)
returns text language sql as $$
  select string_agg(((x.e->>'n')::bigint - coalesce((y.e->>'n')::bigint, 0))::text, '/' order by x.i)
    from jsonb_array_elements(a->'steps') with ordinality x(e, i)
    left join jsonb_array_elements(b->'steps') with ordinality y(e, i) on y.i = x.i
   where x.e->>'step' <> 'seat_blocked_after_refund'
$$;

-- true when, on every step, Online + Offline = both
create or replace function pg_temp.fm_adds_up(t jsonb, o jsonb, f jsonb)
returns boolean language sql as $$
  select bool_and(coalesce((a.e->>'n')::bigint = (b.e->>'n')::bigint + (c.e->>'n')::bigint, a.e->'n' = 'null' and b.e->'n' = 'null' and c.e->'n' = 'null'))
    from jsonb_array_elements(t->'steps') with ordinality a(e, i)
    join jsonb_array_elements(o->'steps') with ordinality b(e, i) on b.i = a.i
    join jsonb_array_elements(f->'steps') with ordinality c(e, i) on c.i = a.i
$$;

create or replace function pg_temp.run_season_funnel_modes_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; usr uuid; r jsonb; s text; ok boolean; n bigint; k jsonb; i int; l uuid[] := '{}';
  t0 jsonb; o0 jsonb; f0 jsonb; t1 jsonb; o1 jsonb; f1 jsonb; o jsonb; f jsonb; t jsonb;
  mar jsonb := '{"from":"2095-03-01","to":"2095-03-31"}'::jsonb;
  real_w jsonb := '{"from":"2026-11-01","to":"2026-12-11"}'::jsonb;
  srcs text[] := array['whatsapp', 'whatsapp', 'schoolconnect', 'whatsapp', 'consultant', 'educationfair', 'whatsapp', 'schoolconnect', 'schoolconnect'];
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.fm_user('zztest-fm-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.fm_user('zztest-fm-user@example.invalid');

    -- A · security
    r := pg_temp.fm_call(null, pg_temp.fm_rpc(mar || '{"mode":"online"}'), true);
    tn := tn || text 'A anon cannot call growth_season_funnel with a mode (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.fm_call(usr, pg_temp.fm_rpc(mar || '{"mode":"offline"}'));
    tn := tn || text 'A a signed-in non-admin gets FORBIDDEN'; td := td || r::text; tp := tp || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.fm_call(adm, 'select to_jsonb(count(*)) from public.growth__season_funnel(date ''2095-03-01'', date ''2095-03-31'', null, ''online'')');
    s := r::text;
    r := pg_temp.fm_call(adm, 'select to_jsonb(count(*)) from public.growth__season_mode_ids(date ''2095-03-01'', date ''2095-03-31'', null)');
    tn := tn || text 'A the private helpers (funnel with a mode, mode ids) are not callable, even by an admin (42501)'; td := td || (s || ' ' || r::text);
    tp := tp || (s::jsonb->>'sqlstate' = '42501' and r->>'sqlstate' = '42501');
    select count(*) into n from pg_proc p
     where p.oid in ('public.growth_season_funnel(jsonb)'::regprocedure, 'public.growth__season_funnel(date, date, date)'::regprocedure,
                     'public.growth__season_funnel(date, date, date, text)'::regprocedure, 'public.growth__season_mode_ids(date, date, date)'::regprocedure,
                     'public.growth__season_modes(date, date, date)'::regprocedure)
       and p.prosecdef and p.proconfig = array['search_path=""'];
    tn := tn || text 'A all five functions: SECURITY DEFINER, search_path empty'; td := td || n::text; tp := tp || (n = 5);
    ok := has_function_privilege('authenticated', 'public.growth_season_funnel(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_season_funnel(jsonb)', 'execute')
      and not exists (select 1 from unnest(array['public.growth__season_funnel(date, date, date)', 'public.growth__season_funnel(date, date, date, text)',
                                                 'public.growth__season_mode_ids(date, date, date)', 'public.growth__season_modes(date, date, date)']) f(sig)
                       cross join unnest(array['anon', 'authenticated']) g(role)
                       where has_function_privilege(g.role, f.sig, 'execute'))
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and grantee = 'PUBLIC'
                         and routine_name in ('growth_season_funnel', 'growth__season_funnel', 'growth__season_mode_ids', 'growth__season_modes'));
    tn := tn || text 'A grants: the RPC is for authenticated only, the helpers for no browser role, nothing for PUBLIC'; td := td || ok::text; tp := tp || ok;

    -- B · bad requests
    r := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"evil"}'));
    tn := tn || text 'B an unknown mode → BAD_VALUE: mode'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: mode');
    r := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"Online"}'));
    tn := tn || text 'B the mode is exact ("Online" → BAD_VALUE: mode)'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: mode');
    r := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":1}'));
    tn := tn || text 'B a mode that is not text → BAD_VALUE: mode'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: mode');
    r := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"online''; drop table public.lead_manager; --"}'));
    tn := tn || text 'B SQL text in the mode is refused'; td := td || r::text;
    tp := tp || (r->>'message' = 'BAD_VALUE: mode' and to_regclass('public.lead_manager') is not null);
    r := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"online","evil":1}'));
    tn := tn || text 'B an unknown key is still refused'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: evil');

    -- baselines, before the fake rows
    t0 := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar));
    o0 := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"online"}'));
    f0 := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"offline"}'));
    r := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":null}'));
    tn := tn || text 'B "mode": null is the same as no mode'; td := td || (r = t0)::text; tp := tp || (r = t0);

    -- C · shape
    ok := (select array_agg(x order by x) from jsonb_object_keys(o0) x) = array['campaign', 'from', 'locked', 'steps', 'to']
      and (select string_agg(e->>'step', ',' order by x.ord) from jsonb_array_elements(f0->'steps') with ordinality x(e, ord))
          = 'leads,paid,slot,attempted,pi_selected,pi_appeared,couns_selected,couns_appeared,seat_blocked,seat_blocked_after_refund'
      and jsonb_typeof(o0->'steps'->9->'n') = 'null' and jsonb_typeof(f0->'steps'->9->'n') = 'null';
    tn := tn || text 'C with a mode the answer has the same shape as without (10 steps, refund null)'; td := td || o0::text; tp := tp || ok;

    -- the fake students
    for i in 1..9 loop
      l := l || pg_temp.fm_lead(i, srcs[i], case when i = 9 then '2095-02-10 12:00+05:30'::timestamptz else '2095-03-05 12:00+05:30'::timestamptz end,
                                case when i = 8 then 'zzfm-8@VEDAM.org' end);
    end loop;
    insert into public.vsat_coupons (code, coupon_type, discount_type, amount, active, note, created_at)
    values ('ZZFMBDM1', 'vsat', 'flat', 500, true, 'Offline Connect - ZZ Tester', '2095-01-01 10:00+05:30');
    perform pg_temp.fm_pay(l[2], 2, 'simulated');
    perform pg_temp.fm_pay(l[3], 3, 'simulated');
    perform pg_temp.fm_pay(l[4], 4, 'partner');
    perform pg_temp.fm_pay(l[6], 6, 'simulated');
    perform pg_temp.fm_pay(l[7], 7, 'simulated');
    insert into public.vsat_payment_orders (cf_order_id, lead_id, base_amount, discount, discount_coupon, amount, status, kind, created_at)
    values ('ZZ0230-7', l[7], 1000, 500, 'zzfmbdm1', 500, 'paid', 'vsat_fee', '2095-03-06 11:00+05:30');
    perform pg_temp.fm_pay(l[8], 8, 'simulated');
    perform pg_temp.fm_pay(l[9], 9, 'simulated');
    perform pg_temp.fm_app(l[2], 2, 'whatsapp', true, true);
    perform pg_temp.fm_hist(2, 'counselled');
    perform pg_temp.fm_app(l[3], 3, 'schoolconnect', true, true, true);
    perform pg_temp.fm_app(l[4], 4, 'whatsapp', true, false);
    perform pg_temp.fm_app(l[7], 7, 'whatsapp', true, true);
    perform pg_temp.fm_hist(7, 'interviewed');
    perform pg_temp.fm_app(l[8], 8, 'schoolconnect', true, true, true);
    perform pg_temp.fm_app(l[9], 9, 'schoolconnect', false, false);

    -- D · the steps for each side
    t := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar));
    o := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"online"}'));
    f := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"offline"}'));
    s := pg_temp.fm_sig(o, o0);
    tn := tn || text 'D Online: 2/1/1/1/1/1/1/1/0'; td := td || coalesce(s, o::text); tp := tp || (s = '2/1/1/1/1/1/1/1/0');
    s := pg_temp.fm_sig(f, f0);
    tn := tn || text 'D Offline (by source, Elevate and BDM coupon): 5/5/3/2/2/2/1/1/1'; td := td || coalesce(s, f::text); tp := tp || (s = '5/5/3/2/2/2/1/1/1');
    s := pg_temp.fm_sig(t, t0);
    tn := tn || text 'D both: 7/6/4/3/3/3/2/2/1'; td := td || coalesce(s, t::text); tp := tp || (s = '7/6/4/3/3/3/2/2/1');

    -- E · Online + Offline = both; Leads and Paid = the Online vs Offline card
    tn := tn || text 'E March: Online + Offline = both, on every step'; td := td || pg_temp.fm_adds_up(t, o, f)::text; tp := tp || coalesce(pg_temp.fm_adds_up(t, o, f), false);
    t1 := pg_temp.fm_call(adm, pg_temp.fm_rpc(real_w));
    o1 := pg_temp.fm_call(adm, pg_temp.fm_rpc(real_w || '{"mode":"online"}'));
    f1 := pg_temp.fm_call(adm, pg_temp.fm_rpc(real_w || '{"mode":"offline"}'));
    tn := tn || text 'E 1 Nov – 11 Dec 2026 (real staging rows): Online + Offline = both, on every step'; td := td || pg_temp.fm_adds_up(t1, o1, f1)::text;
    tp := tp || coalesce(pg_temp.fm_adds_up(t1, o1, f1), false);
    k := pg_temp.fm_call(adm, format('select public.growth_season_modes(%L::jsonb)', mar::text));
    s := format('online %s/%s card %s/%s · offline %s/%s card %s/%s',
                o->'steps'->0->>'n', o->'steps'->1->>'n',
                (select sum((b->>'leads')::bigint) from jsonb_array_elements(k->'buckets') b where b->>'mode' = 'online'),
                (select sum((b->>'paid')::bigint) from jsonb_array_elements(k->'buckets') b where b->>'mode' = 'online'),
                f->'steps'->0->>'n', f->'steps'->1->>'n',
                (select sum((b->>'leads')::bigint) from jsonb_array_elements(k->'buckets') b where b->>'mode' = 'offline'),
                (select sum((b->>'paid')::bigint) from jsonb_array_elements(k->'buckets') b where b->>'mode' = 'offline'));
    tn := tn || text 'E Leads and Paid of each side equal the Online vs Offline card'; td := td || s;
    tp := tp || (s ~ '^online (\d+)/(\d+) card \1/\2 · offline (\d+)/(\d+) card \3/\4$');
    r := pg_temp.fm_call(adm, 'select to_jsonb(count(*)) from public.growth__season_funnel(date ''2095-03-01'', date ''2095-03-31'', null)');
    tn := tn || text 'E the 0229 helper is still private after 0230 (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"online"}'));
    tn := tn || text 'E asking twice gives the same answer'; td := td || (r = o)::text; tp := tp || (r = o);

    -- F · live changes
    update public.vsat_coupons set note = 'ZZ not offline' where code = 'ZZFMBDM1';
    o := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"online"}'));
    f := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"offline"}'));
    s := pg_temp.fm_sig(o, o0) || ' | ' || pg_temp.fm_sig(f, f0);
    tn := tn || text 'F the coupon is no longer a BDM coupon: M7 moves from Offline to Online, with all its steps'; td := td || coalesce(s, '');
    tp := tp || (s = '3/2/2/2/2/2/1/1/0 | 4/4/2/1/1/1/1/1/1');
    delete from public.vsat_payments where payment_ref = 'ZZ0230-6';            -- a simulated payment (partner payments cannot be deleted)
    f := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"offline"}'));
    t := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar));
    o := pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"online"}'));
    s := pg_temp.fm_sig(f, f0) || ' | ' || pg_temp.fm_sig(o, o0);
    tn := tn || text 'F M6 has no payment any more: Offline Paid goes down by one (its lead stays); Online does not change'; td := td || coalesce(s, '');
    tp := tp || (s = '4/3/2/1/1/1/1/1/1 | 3/2/2/2/2/2/1/1/0');
    tn := tn || text 'F after the changes, Online + Offline = both'; td := td || pg_temp.fm_adds_up(t, o, f)::text; tp := tp || coalesce(pg_temp.fm_adds_up(t, o, f), false);

    -- G · read only
    select (select count(*) from public.lead_manager) + (select count(*) from public.vsat_payments) + (select count(*) from public.application_manager)
         + (select count(*) from public.vsat_pipeline) + (select count(*) from public.vsat_stage_history) into n;
    perform pg_temp.fm_call(adm, pg_temp.fm_rpc(mar || '{"mode":"offline"}'));
    tn := tn || text 'G reading changes no row'; td := td || n::text;
    tp := tp || (n = (select count(*) from public.lead_manager) + (select count(*) from public.vsat_payments) + (select count(*) from public.application_manager)
                    + (select count(*) from public.vsat_pipeline) + (select count(*) from public.vsat_stage_history));

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_season_funnel_modes_tests();
