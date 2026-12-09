-- Growth → School Connect · tests for migration 0211 (Elevate-paid students count under their Elevate UTM) — STAGING ONLY
--
-- How to run: paste this whole file into the staging SQL editor or run it through the Supabase MCP. The last statement
-- returns one row per test: test | pass | detail. Before 0211 the B tests fail (that is the bug); after 0211 all pass.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names, phones 90000000xx), dated March 2091 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
--
-- March 2091: one VSAT (1–31 Mar), two Listing rows on channel "ZZTEST SC 0211":
--   A = school connect/zzsch-a/zzbdm      B = school connect/zzsch-b/zzbdm
-- Students (first touch = the profile's first UTM; push = an Elevate partner_leads row):
--   u1  first touch A (5 Mar)  · push A, Elevate-paid                 → A, sign-up 5 Mar (unchanged)
--   u2  first touch whatsapp (15 Jan) · push A (12 Mar), Elevate-paid → A, sign-up 12 Mar (NEW, the bug)
--   u3  first touch whatsapp · push B, NOT paid                       → nowhere (rule is for paid only)
--   u4  first touch whatsapp · push B, paid by the student (not Elevate) → nowhere
--   u5  first touch whatsapp · push B (2 Mar) then push A (20 Mar, prepaid), Elevate-paid → B, sign-up 2 Mar (first push)
--   u6  first touch whatsapp, @vedam.org email · push A, Elevate-paid → nowhere (internal)
--   u7  first touch whatsapp · push "consultant" (not School Connect), Elevate-paid → nowhere
--   u8  first touch A (6 Mar), no Elevate, paid by the student       → A (unchanged)
--   u9  first touch B (7 Mar) · push A, Elevate-paid                  → A only (Elevate key wins, one key per student)
--   u10 first touch whatsapp · push spelled "schoolconnect" (15 Mar), Elevate-paid → A (0197 spelling rule kept)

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

-- the profile's first touch (the compose trigger fills utm_primary) and account day
create or replace function pg_temp.touch(p_uid uuid, p_src text, p_med text, p_camp text, p_at timestamptz)
returns void language sql as $$
  update public.profiles set utm_source = p_src, utm_medium = p_med, utm_campaign = p_camp, created_at = p_at where id = p_uid;
$$;

create or replace function pg_temp.push(p_uid uuid, p_n int, p_src text, p_med text, p_camp text, p_at timestamptz, p_prepaid boolean)
returns void language sql as $$
  insert into public.partner_leads (partner, external_id, name, email, phone, utm_source, utm_medium, utm_campaign,
                                    prepaid, prepaid_amount, status, claimed_by, claimed_at, created_at)
  values ('elevate', 'ZZ0211-' || p_n, 'ZZTEST push ' || p_n, 'zz0211-' || p_n || '@example.invalid', '90000000' || lpad(p_n::text, 2, '0'),
          p_src, p_med, p_camp, p_prepaid, case when p_prepaid then 250 end, 'claimed', p_uid, p_at, p_at);
$$;

create or replace function pg_temp.pay(p_uid uuid, p_n int, p_provider text, p_at timestamptz)
returns void language sql as $$
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, provider_event_id, amount, currency)
  values (p_uid, p_at, 'ZZ0211-' || p_n, p_provider, 'ZZ0211-' || p_n, 250, 'INR');
$$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_anon boolean default false)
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
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- one number of one Listing row in a growth_sc_list result
create or replace function pg_temp.cell(r jsonb, p_id uuid, p_col text)
returns bigint language sql immutable as $$
  select (e->>p_col)::bigint from jsonb_array_elements(r->'rows') e where e->>'id' = p_id::text
$$;

create or replace function pg_temp.run_sc_partner_paid_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; u uuid[] := '{}'; i int; ra uuid; rb uuid; r jsonb; q jsonb; ok boolean; n0 bigint; n1 bigint; n2 bigint;
  ka text := 'school connect/zzsch-a/zzbdm'; kb text := 'school connect/zzsch-b/zzbdm';
  ch jsonb := '{"channel":"ZZTEST SC 0211"}'::jsonb;
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.mk_user('zztest-0211-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');

    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZTEST VSAT 0211', '2091-03-01', '2091-03-31');
    insert into public.growth_sc_rows (channel, utm_link, live_date, notes)
    values ('ZZTEST SC 0211', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzsch-a&utm_campaign=zzbdm', '2091-03-10', 'ZZTEST')
    returning id into ra;
    insert into public.growth_sc_rows (channel, utm_link, live_date, notes)
    values ('ZZTEST SC 0211', 'https://one.vedam.org/apply?utm_source=school%20connect&utm_medium=zzsch-b&utm_campaign=zzbdm', '2091-03-10', 'ZZTEST')
    returning id into rb;

    for i in 1..10 loop
      u := u || pg_temp.mk_user(case when i = 6 then 'zztest-0211-6@vedam.org' else 'zztest-0211-' || i || '@example.invalid' end);
    end loop;
    perform pg_temp.touch(u[1],  'school connect', 'zzsch-a', 'zzbdm', '2091-03-05 12:00+05:30');
    perform pg_temp.touch(u[2],  'whatsapp', 'zzgrp', 'zzwa', '2091-01-15 12:00+05:30');
    perform pg_temp.touch(u[3],  'whatsapp', 'zzgrp', 'zzwa', '2091-01-15 12:00+05:30');
    perform pg_temp.touch(u[4],  'whatsapp', 'zzgrp', 'zzwa', '2091-01-15 12:00+05:30');
    perform pg_temp.touch(u[5],  'whatsapp', 'zzgrp', 'zzwa', '2091-01-15 12:00+05:30');
    perform pg_temp.touch(u[6],  'whatsapp', 'zzgrp', 'zzwa', '2091-01-15 12:00+05:30');
    perform pg_temp.touch(u[7],  'whatsapp', 'zzgrp', 'zzwa', '2091-01-15 12:00+05:30');
    perform pg_temp.touch(u[8],  'school connect', 'zzsch-a', 'zzbdm', '2091-03-06 12:00+05:30');
    perform pg_temp.touch(u[9],  'school connect', 'zzsch-b', 'zzbdm', '2091-03-07 12:00+05:30');
    perform pg_temp.touch(u[10], 'whatsapp', 'zzgrp', 'zzwa', '2091-01-15 12:00+05:30');

    perform pg_temp.push(u[1],  1,  'school connect', 'zzsch-a', 'zzbdm', '2091-03-05 13:00+05:30', true);
    perform pg_temp.push(u[2],  2,  'school connect', 'zzsch-a', 'zzbdm', '2091-03-12 13:00+05:30', true);
    perform pg_temp.push(u[3],  3,  'school connect', 'zzsch-b', 'zzbdm', '2091-03-12 13:00+05:30', false);
    perform pg_temp.push(u[4],  4,  'school connect', 'zzsch-b', 'zzbdm', '2091-03-12 13:00+05:30', false);
    perform pg_temp.push(u[5],  51, 'school connect', 'zzsch-b', 'zzbdm', '2091-03-02 13:00+05:30', false);
    perform pg_temp.push(u[5],  52, 'school connect', 'zzsch-a', 'zzbdm', '2091-03-20 13:00+05:30', true);
    perform pg_temp.push(u[6],  6,  'school connect', 'zzsch-a', 'zzbdm', '2091-03-12 13:00+05:30', true);
    perform pg_temp.push(u[7],  7,  'consultant', 'zzcons', 'zzbdm', '2091-03-12 13:00+05:30', true);
    perform pg_temp.push(u[9],  9,  'school connect', 'zzsch-a', 'zzbdm', '2091-03-12 13:00+05:30', true);
    perform pg_temp.push(u[10], 10, 'schoolconnect', 'zzsch-a', 'zzbdm', '2091-03-15 13:00+05:30', true);

    perform pg_temp.pay(u[1],  1,  'partner',   '2091-03-05 13:00+05:30');
    perform pg_temp.pay(u[2],  2,  'partner',   '2091-03-12 13:00+05:30');
    perform pg_temp.pay(u[4],  4,  'simulated', '2091-03-13 13:00+05:30');
    perform pg_temp.pay(u[5],  5,  'partner',   '2091-03-20 13:00+05:30');
    perform pg_temp.pay(u[6],  6,  'partner',   '2091-03-12 13:00+05:30');
    perform pg_temp.pay(u[7],  7,  'partner',   '2091-03-12 13:00+05:30');
    perform pg_temp.pay(u[8],  8,  'simulated', '2091-03-14 13:00+05:30');
    perform pg_temp.pay(u[9],  9,  'partner',   '2091-03-12 13:00+05:30');
    perform pg_temp.pay(u[10], 10, 'partner',   '2091-03-15 13:00+05:30');

    -- ════ S. the setup itself is right (so the other tests mean something) ════
    ok := (select utm_key from public.growth_sc_rows where id = ra) = ka
      and (select utm_key from public.growth_sc_rows where id = rb) = kb
      and (select regexp_replace(public.vsat__norm_utm(utm_primary), '^schoolconnect(/|$)', 'school connect\1') from public.profiles where id = u[1]) = ka
      and (select public.vsat__norm_utm(utm_primary) from public.profiles where id = u[2]) not like 'school connect%';
    t_name := t_name || text 'S row keys and first touches are as planned'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ A. access and function settings (unchanged by 0211) ════
    ok := not has_function_privilege('anon', 'public.growth__sc_signups(text[])', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__sc_signups(text[])', 'execute')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name = 'growth__sc_signups' and grantee = 'PUBLIC');
    t_name := t_name || text 'A growth__sc_signups: no browser role can call it'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    select p2.prosecdef and coalesce(array_to_string(p2.proconfig, ','), '') = 'search_path=""' and p2.provolatile = 's' into ok
      from pg_proc p2 where p2.oid = 'public.growth__sc_signups(text[])'::regprocedure;
    t_name := t_name || text 'A growth__sc_signups: security definer, search_path empty, stable'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    r := pg_temp.call_as(null, pg_temp.rpc('growth_sc_list', '{}'::jsonb), true);
    t_name := t_name || text 'A anon cannot open the Listing (42501)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.call_as(u[2], pg_temp.rpc('growth_sc_list', '{}'::jsonb));
    q := pg_temp.call_as(u[2], pg_temp.rpc('growth_sc_perf_drill', ch || '{"type":"payments"}'));
    t_name := t_name || text 'A a signed-in student (not admin) is FORBIDDEN (Listing and drill)'; t_det := t_det || (r::text || ' / ' || q::text);
    t_pass := t_pass || (r->>'message' = 'FORBIDDEN' and q->>'message' = 'FORBIDDEN');

    -- ════ B. Elevate-paid students count under their Elevate UTM (the fix) ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_sc_list', '{}'::jsonb));
    t_name := t_name || text 'B row A all time: sign-ups 5 (u1 u2 u8 u9 u10), payments 5';
    t_det := t_det || (pg_temp.cell(r, ra, 'signups_all') || ' / ' || pg_temp.cell(r, ra, 'payments_all'));
    t_pass := t_pass || (pg_temp.cell(r, ra, 'signups_all') = 5 and pg_temp.cell(r, ra, 'payments_all') = 5);
    t_name := t_name || text 'B row A in window (Mar VSAT): sign-ups 5, payments 5 (u2 and u10 by their push day)';
    t_det := t_det || (pg_temp.cell(r, ra, 'signups') || ' / ' || pg_temp.cell(r, ra, 'payments'));
    t_pass := t_pass || (pg_temp.cell(r, ra, 'signups') = 5 and pg_temp.cell(r, ra, 'payments') = 5);
    t_name := t_name || text 'B row B: only u5 (first push B) — not u3 (unpaid), u4 (paid by student), u9 (moved to A)';
    t_det := t_det || (pg_temp.cell(r, rb, 'signups_all') || ' / ' || pg_temp.cell(r, rb, 'payments_all') || ' / win ' || pg_temp.cell(r, rb, 'signups'));
    t_pass := t_pass || (pg_temp.cell(r, rb, 'signups_all') = 1 and pg_temp.cell(r, rb, 'payments_all') = 1 and pg_temp.cell(r, rb, 'signups') = 1);

    select count(*) filter (where s.user_id = u[2] and s.k = ka and s.signup_d = '2091-03-12'),
           count(*) filter (where s.user_id = u[5] and s.k = kb and s.signup_d = '2091-03-02'),
           count(*) filter (where s.user_id = u[1] and s.k = ka and s.signup_d = '2091-03-05')
      into n0, n1, n2 from public.growth__sc_signups(array[ka, kb]) s;
    t_name := t_name || text 'B sign-up day: u2 = push day, u5 = first push day, u1 = account day (unchanged)';
    t_det := t_det || (n0 || '/' || n1 || '/' || n2); t_pass := t_pass || (n0 = 1 and n1 = 1 and n2 = 1);

    select count(*) into n0 from (select s.user_id from public.growth__sc_signups(array[ka, kb]) s group by s.user_id having count(*) > 1) d;
    select count(*) into n1 from public.growth__sc_signups(array[ka, kb]) s where s.user_id = any (array[u[3], u[4], u[6], u[7]]);
    t_name := t_name || text 'B each student once; u3 u4 u6 (internal) u7 (consultant) are not counted';
    t_det := t_det || (n0 || ' dup / ' || n1 || ' wrong'); t_pass := t_pass || (n0 = 0 and n1 = 0);

    -- ════ P. Performance (cards drill) shows the same people ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_sc_perf_drill', ch || '{"type":"payments","scope":"all_time"}'));
    q := pg_temp.call_as(adm, pg_temp.rpc('growth_sc_perf_drill', ch || '{"type":"signups","scope":"in_window"}'));
    t_name := t_name || text 'P drill: payments all time 6 (A 5 + B 1), sign-ups in window 6';
    t_det := t_det || ((r->>'total') || ' / ' || (q->>'total'));
    t_pass := t_pass || ((r->>'total')::int = 6 and (q->>'total')::int = 6);

    -- ════ I. input checks still in force ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_sc_perf_drill', ch || '{"type":"payments","hack":1}'));
    t_name := t_name || text 'I unknown keys are refused'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: hack');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_sc_perf_drill', '{"type":"payments'' or 1=1 --"}'::jsonb));
    t_name := t_name || text 'I SQL in a value is just a bad value'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'BAD_VALUE: type');

    -- ════ R. reading writes nothing ════
    select count(*) into n0 from public.vsat_payments where payment_ref like 'ZZ0211-%';
    select count(*) into n1 from public.partner_leads where external_id like 'ZZ0211-%';
    perform pg_temp.call_as(adm, pg_temp.rpc('growth_sc_list', '{}'::jsonb));
    perform pg_temp.call_as(adm, pg_temp.rpc('growth_sc_perf_drill', ch || '{"type":"signups"}'));
    t_name := t_name || text 'R calling them changes no data'; t_det := t_det || (n0 || '/' || n1);
    t_pass := t_pass || (n0 = 9 and n1 = 10
                     and n0 = (select count(*) from public.vsat_payments where payment_ref like 'ZZ0211-%')
                     and n1 = (select count(*) from public.partner_leads where external_id like 'ZZ0211-%'));

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(t_name, t_pass, t_det);
end $$;

select * from pg_temp.run_sc_partner_paid_tests();
