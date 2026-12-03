-- Growth → Season Dashboard · tests for migration 0198 (growth_season_source_paid) — STAGING ONLY
--
-- How to run: apply 0198 on staging, then paste this whole file into the staging SQL editor or run it through
-- the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names), dated in the year 2090 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.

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

-- one number ('leads' or 'paid') of one source in a result (null source = "No source")
create or replace function pg_temp.val(r jsonb, s text, f text)
returns bigint language sql immutable as $$
  select coalesce((select (e->>f)::bigint from jsonb_array_elements(r->'sources') e
                   where (e->>'source') is not distinct from s), 0)
$$;

create or replace function pg_temp.run_season_source_paid_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; staff uuid; r jsonb; c jsonb; d jsonb; camp uuid; ok boolean; n0 bigint; n1 bigint; s text;
  l uuid[] := '{}'; i int;
  jan jsonb := '{"from":"2090-01-01","to":"2090-01-31"}'::jsonb;
  long_src text := 'zz' || repeat('x', 148);
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.mk_user('zztest-sp-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    staff := pg_temp.mk_user('zztest-sp-staff@vedam.org');   -- @vedam.org but not an admin

    for i in 1..12 loop
      l := l || pg_temp.mk_user('zztest-sp-l' || i || '@example.invalid');
    end loop;
    delete from public.lead_manager where lead_id = any (l);
    -- January 2090 (IST) leads: zzmeta ×2 (one written "  ZZMeta "), zzgoogle ×2, blank ×1, null ×1, long ×1, <script> ×1
    -- l9 signs up in February (outside the leads window) but pays in January; l10 has no payment
    insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, created_at) values
      (l[1],  'ZZTEST A', 'zzp1@example.invalid',  'zzmeta',     '2090-01-05 12:00:00+05:30'),
      (l[2],  'ZZTEST B', 'zzp2@example.invalid',  '  ZZMeta ',  '2090-01-06 12:00:00+05:30'),
      (l[3],  'ZZTEST C', 'zzp3@example.invalid',  'zzgoogle',   '2090-01-07 12:00:00+05:30'),
      (l[4],  'ZZTEST D', 'zzp4@example.invalid',  'zzgoogle',   '2090-01-08 12:00:00+05:30'),
      (l[5],  'ZZTEST E', 'zzp5@example.invalid',  '   ',        '2090-01-09 12:00:00+05:30'),
      (l[6],  'ZZTEST F', 'zzp6@example.invalid',  null,         '2090-01-10 12:00:00+05:30'),
      (l[7],  'ZZTEST G', 'zzp7@example.invalid',  long_src,     '2090-01-11 12:00:00+05:30'),
      (l[8],  'ZZTEST H', 'zzp8@example.invalid',  '<script>alert(1)</script>', '2090-01-12 12:00:00+05:30'),
      (l[9],  'ZZTEST I', 'zzp9@example.invalid',  'zzmeta',     '2090-02-01 00:30:00+05:30'),
      (l[10], 'ZZTEST J', 'zzp10@example.invalid', 'zzmeta',     '2090-01-01 00:00:00+05:30'),
      (l[11], 'ZZTEST K', 'zzp11@example.invalid', 'zzgoogle',   '2090-01-13 12:00:00+05:30'),
      (l[12], 'ZZTEST L', 'zzp12@example.invalid', 'zzmeta',     '2090-01-14 12:00:00+05:30');
    update public.lead_manager set user_registration_date = created_at where lead_id = any (l);
    -- l4's application says a different source → the Paid list shows "zzyoutube" (a source with no leads)
    insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, created_at, primary_utm_source)
    values ('ZZSP-4', l[4], 'ZZSP-4', 'ZZTEST D', 'zzp4@example.invalid', '2090-01-08 13:00:00+05:30', '  ZZYouTube ');
    -- payments: January = l1 (zzmeta), l3 (zzgoogle), l4 (→ zzyoutube), l6 (no source), l8 (<script>), l9 (zzmeta, signed up in Feb)
    --           March  = l2 (not in January)
    insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount, currency) values
      (l[1], '2090-01-15 12:00:00+05:30', 'ZZSP-1', 'simulated', 500, 'INR'),
      (l[3], '2090-01-16 12:00:00+05:30', 'ZZSP-3', 'simulated', 500, 'INR'),
      (l[4], '2090-01-17 12:00:00+05:30', 'ZZSP-4', 'simulated', 500, 'INR'),
      (l[6], '2090-01-18 12:00:00+05:30', 'ZZSP-6', 'simulated', 500, 'INR'),
      (l[8], '2090-01-19 12:00:00+05:30', 'ZZSP-8', 'simulated', 500, 'INR'),
      (l[9], '2090-01-20 12:00:00+05:30', 'ZZSP-9', 'simulated', 500, 'INR'),
      (l[2], '2090-03-01 12:00:00+05:30', 'ZZSP-2', 'simulated', 500, 'INR');
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZTEST SourcePaid C', '2090-01-01', '2090-01-31') returning id into camp;

    -- ════ A. access ════
    r := pg_temp.call_as(null, pg_temp.rpc('growth_season_source_paid', jan), true);
    t_name := t_name || text 'A anon cannot call it (42501, no execute)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r->>'message' <> 'FORBIDDEN');
    r := pg_temp.call_as(staff, pg_temp.rpc('growth_season_source_paid', jan));
    t_name := t_name || text 'A a @vedam.org login that is not an admin is FORBIDDEN'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(l[1], pg_temp.rpc('growth_season_source_paid', jan));
    t_name := t_name || text 'A a signed-in non-admin is FORBIDDEN'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    ok := not has_function_privilege('anon', 'public.growth_season_source_paid(jsonb)', 'execute')
          and has_function_privilege('authenticated', 'public.growth_season_source_paid(jsonb)', 'execute')
          and not exists (select 1 from information_schema.routine_privileges
                          where routine_schema = 'public' and routine_name = 'growth_season_source_paid' and grantee = 'PUBLIC');
    t_name := t_name || text 'A grants: anon no, PUBLIC no, authenticated yes'; t_det := t_det || ok::text; t_pass := t_pass || ok;
    select p.prosecdef and p.provolatile = 's' and coalesce(array_to_string(p.proconfig, ','), '') = 'search_path=""'
      into ok from pg_proc p where p.oid = 'public.growth_season_source_paid(jsonb)'::regprocedure;
    t_name := t_name || text 'A security definer, stable, search_path empty'; t_det := t_det || ok::text; t_pass := t_pass || ok;

    -- ════ D. the numbers (January 2090) ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', jan));
    c := pg_temp.call_as(adm, pg_temp.rpc('growth_season_counts', jan));
    d := pg_temp.call_as(adm, pg_temp.rpc('growth_season_sources', jan));
    t_name := t_name || text 'D total paid = 6 and equals the Paid Applications card';
    t_det := t_det || (coalesce(r->>'total_paid', r::text) || ' / card ' || coalesce(c->>'paid', c::text));
    t_pass := t_pass || ((r->>'total_paid')::bigint = 6 and (r->>'total_paid')::bigint = (c->>'paid')::bigint);
    t_name := t_name || text 'D the paid of all sources adds up to the Paid card';
    t_det := t_det || (r->'sources')::text;
    t_pass := t_pass || ((select sum((e->>'paid')::bigint) from jsonb_array_elements(r->'sources') e) = (c->>'paid')::bigint);
    t_name := t_name || text 'D total leads = Total Leads card = the donut total';
    t_det := t_det || ((r->>'total_leads') || ' / ' || (c->>'leads') || ' / ' || (d->>'total'));
    t_pass := t_pass || ((r->>'total_leads')::bigint = (c->>'leads')::bigint and (r->>'total_leads')::bigint = (d->>'total')::bigint);
    select count(*) into n0 from jsonb_array_elements(d->'sources') e where pg_temp.val(r, e->>'source', 'leads') <> (e->>'leads')::bigint;
    t_name := t_name || text 'D leads of every source = the donut (growth_season_sources)'; t_det := t_det || (n0 || ' differ');
    t_pass := t_pass || (n0 = 0);
    s := (select string_agg(coalesce(e->>'source', '∅'), ',' order by o) from jsonb_array_elements(r->'sources') with ordinality q(e, o) where (e->>'leads')::bigint > 0);
    t_name := t_name || text 'D sources with leads come in the donut''s order';
    t_det := t_det || s;
    t_pass := t_pass || (s = (select string_agg(coalesce(e->>'source', '∅'), ',' order by o) from jsonb_array_elements(d->'sources') with ordinality q(e, o)));
    t_name := t_name || text 'D zzmeta: 4 leads, 2 paid (l1 + l9 who signed up in February)';
    t_det := t_det || (pg_temp.val(r, 'zzmeta', 'leads') || '/' || pg_temp.val(r, 'zzmeta', 'paid'));
    t_pass := t_pass || (pg_temp.val(r, 'zzmeta', 'leads') = 4 and pg_temp.val(r, 'zzmeta', 'paid') = 2);
    t_name := t_name || text 'D zzgoogle: 3 leads, 1 paid (l4 moves to its application''s source)';
    t_det := t_det || (pg_temp.val(r, 'zzgoogle', 'leads') || '/' || pg_temp.val(r, 'zzgoogle', 'paid'));
    t_pass := t_pass || (pg_temp.val(r, 'zzgoogle', 'leads') = 3 and pg_temp.val(r, 'zzgoogle', 'paid') = 1);
    t_name := t_name || text 'D zzyoutube: 0 leads, 1 paid (shown, like the Paid list''s campaign_source)';
    t_det := t_det || (pg_temp.val(r, 'zzyoutube', 'leads') || '/' || pg_temp.val(r, 'zzyoutube', 'paid'));
    t_pass := t_pass || (pg_temp.val(r, 'zzyoutube', 'leads') = 0 and pg_temp.val(r, 'zzyoutube', 'paid') = 1);
    t_name := t_name || text 'D No source: 2 leads, 1 paid';
    t_det := t_det || (pg_temp.val(r, null, 'leads') || '/' || pg_temp.val(r, null, 'paid'));
    t_pass := t_pass || (pg_temp.val(r, null, 'leads') = 2 and pg_temp.val(r, null, 'paid') = 1);
    t_name := t_name || text 'D paid_outside_window = 1 (l9) and paid_source_differs = 1 (l4)';
    t_det := t_det || ((r->>'paid_outside_window') || ' / ' || (r->>'paid_source_differs'));
    t_pass := t_pass || ((r->>'paid_outside_window')::int = 1 and (r->>'paid_source_differs')::int = 1);
    t_name := t_name || text 'D rest is empty when everything fits'; t_det := t_det || (r->'rest')::text;
    t_pass := t_pass || ((r#>>'{rest,sources}')::int = 0 and (r#>>'{rest,leads}')::bigint = 0);
    t_name := t_name || text 'D window echoed like the cards (from, to, not locked)'; t_det := t_det || ((r->>'from') || '..' || (r->>'to') || ' ' || (r->>'locked'));
    t_pass := t_pass || (r->>'from' = '2090-01-01' and r->>'to' = '2090-01-31' and r->>'locked' = 'false');
    t_name := t_name || text 'D no names, emails or ids in the answer'; t_det := t_det || length(r::text)::text;
    t_pass := t_pass || (position('@' in r::text) = 0 and position('ZZTEST' in r::text) = 0
                     and r::text !~ '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}');

    -- ════ B. break-it: odd source values ════
    t_name := t_name || text 'B a 150-character source comes back cut to 100 characters (same as the donut)';
    s := (select e->>'source' from jsonb_array_elements(r->'sources') e where e->>'source' like 'zzxxx%');
    t_det := t_det || coalesce(length(s)::text, 'missing'); t_pass := t_pass || (length(s) = 100 and pg_temp.val(r, s, 'leads') = 1);
    t_name := t_name || text 'B a <script> source is returned as plain text data (1 lead, 1 paid)';
    t_det := t_det || (pg_temp.val(r, '<script>alert(1)</script>', 'leads') || '/' || pg_temp.val(r, '<script>alert(1)</script>', 'paid'));
    t_pass := t_pass || (pg_temp.val(r, '<script>alert(1)</script>', 'leads') = 1 and pg_temp.val(r, '<script>alert(1)</script>', 'paid') = 1);

    -- ════ C. campaign window ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', jsonb_build_object('campaign_id', camp)));
    c := pg_temp.call_as(adm, pg_temp.rpc('growth_season_counts', jsonb_build_object('campaign_id', camp)));
    t_name := t_name || text 'C a campaign locks the window; paid = its Paid card, leads = its Total Leads card';
    t_det := t_det || (coalesce(r->>'total_paid', r::text) || '/' || coalesce(c->>'paid', c::text) || ' · ' || coalesce(r->>'total_leads', '') || '/' || coalesce(c->>'leads', ''));
    t_pass := t_pass || ((r->>'total_paid')::bigint = (c->>'paid')::bigint and (r->>'total_leads')::bigint = (c->>'leads')::bigint
                     and r->>'locked' = 'true' and r->>'campaign' = 'ZZTEST SourcePaid C'
                     and (select sum((e->>'paid')::bigint) from jsonb_array_elements(r->'sources') e) = (c->>'paid')::bigint);

    -- ════ E. empty window ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', '{"from":"2089-06-01","to":"2089-06-30"}'));
    t_name := t_name || text 'E an empty window: 0 leads, 0 paid, no sources';
    t_det := t_det || r::text;
    t_pass := t_pass || ((r->>'total_leads')::bigint = 0 and (r->>'total_paid')::bigint = 0 and jsonb_array_length(r->'sources') = 0
                     and (r->>'paid_outside_window')::int = 0);

    -- ════ I. input checks (same rules as the cards) ════
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', jan || '{"hack":1}'));
    t_name := t_name || text 'I unknown keys are refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: hack');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', '{"to":"2090-01-31"}'));
    t_name := t_name || text 'I missing From is REQUIRED'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'REQUIRED: from');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', '{"from":"2090-02-01","to":"2090-01-01"}'));
    t_name := t_name || text 'I From after To is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: to');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', '{"from":"2090-13-01","to":"2090-01-01"}'));
    t_name := t_name || text 'I an impossible date is BAD_VALUE'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: from');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', jsonb_build_object('campaign_id', camp, 'from', '2090-01-01')));
    t_name := t_name || text 'I a campaign together with dates is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: from');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', '{"campaign_id":"not-a-uuid"}'));
    t_name := t_name || text 'I a malformed campaign id is BAD_VALUE'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: campaign_id');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', jsonb_build_object('campaign_id', gen_random_uuid())));
    t_name := t_name || text 'I a random campaign id is NOT_FOUND'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'NOT_FOUND');
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', '{"from":"2090-01-01'' or 1=1 --","to":"2090-01-31"}'));
    t_name := t_name || text 'I SQL in a date is just a bad date'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: from');

    -- ════ R. reading writes nothing ════
    select count(*) into n0 from public.vsat_payments where payment_ref like 'ZZSP-%';
    select count(*) into n1 from public.lead_manager where registered_email like 'zzp%';
    r := pg_temp.call_as(adm, pg_temp.rpc('growth_season_source_paid', jan));
    t_name := t_name || text 'R calling it changes no data';
    t_det := t_det || (n0 || '/' || n1 || ' -> ' || (select count(*) from public.vsat_payments where payment_ref like 'ZZSP-%') || '/' || (select count(*) from public.lead_manager where registered_email like 'zzp%'));
    t_pass := t_pass || (n0 = (select count(*) from public.vsat_payments where payment_ref like 'ZZSP-%')
                     and n1 = (select count(*) from public.lead_manager where registered_email like 'zzp%') and n0 = 7 and n1 = 12);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(t_name, t_pass, t_det);
end $$;

select * from pg_temp.run_season_source_paid_tests();
