-- VSAT grid · "Exam date" column — tests for migration 0200 (STAGING ONLY)
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP.
-- The last statement returns one row per test: test | pass | detail.
--
-- Nothing is left behind: all test data is created inside a block that is rolled back with a private error code at
-- the end. Fake data only (@example.invalid, ZZTEST names).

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

-- applicant in the pipeline (vsat_cleared) booked on p_date (null = no date)
create or replace function pg_temp.mk_app(p_id text, p_date uuid)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage) values (u, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid')
  on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id)
  values (p_id, u, p_id, 'ZZTEST ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune', p_date);
  perform public.vsat__move(p_id, 'vsat_cleared', 'active', 'zz test', 'system', null, null);
  return p_id;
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

-- every request is scoped to the test students by name, so real staging rows never count
create or replace function pg_temp.q(p jsonb)
returns jsonb language sql as $$
  select jsonb_build_object('search', jsonb_build_object('column', '_any', 'values', '["zztest exd"]'::jsonb)) || coalesce(p, '{}'::jsonb)
$$;

-- one returned row by application id
create or replace function pg_temp.row_of(r jsonb, p_id text)
returns jsonb language sql as $$ select x from jsonb_array_elements(coalesce(r->'rows', '[]'::jsonb)) x where x->>'application_id' = p_id $$;

create or replace function pg_temp.ids(r jsonb)
returns text[] language sql as $$ select coalesce(array_agg(x->>'application_id' order by x->>'application_id'), '{}') from jsonb_array_elements(coalesce(r->'rows', '[]'::jsonb)) x $$;

create or replace function pg_temp.run_vsat_grid_exam_date_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; d1 uuid; d2 uuid; s1 timestamptz := date_trunc('hour', now()) + interval '1 day'; s2 timestamptz := date_trunc('hour', now()) + interval '20 days';
  e1 text; e2 text; e3 text; r jsonb; c jsonb; s text; n int;
begin
  begin -- rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zztest-exd-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
    values ('ZZTEST VSAT-E1', 'zz-exd-1', (s1 at time zone 'Asia/Kolkata')::date, s1, s1 + interval '2 hours') returning id into d1;
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
    values ('ZZTEST VSAT-E2', 'zz-exd-2', (s2 at time zone 'Asia/Kolkata')::date, s2, s2 + interval '2 hours') returning id into d2;
    e1 := pg_temp.mk_app('EXD1', d1);
    e2 := pg_temp.mk_app('EXD2', d2);
    e3 := pg_temp.mk_app('EXD3', null);

    -- ════ A. the column is offered ════
    r := pg_temp.call_as(adm, 'select public.vsat_grid_columns()');
    select x into c from jsonb_array_elements(coalesce(r->'columns', '[]'::jsonb)) x where x->>'key' = 'exam_date';
    t_name := t_name || text 'A Columns list offers "exam_date": Exam group, date-time, virtual, open to every VSAT role';
    t_det := t_det || coalesce(c::text, 'missing');
    t_pass := t_pass || (c->>'group' = 'Exam' and c->>'type' = 'ts' and (c->>'virtual')::boolean and not (c->>'restricted')::boolean);
    select count(*) into n from public.vsat__grid_catalog() k where k.key = 'exam_date';
    t_name := t_name || text 'A exactly one catalogue row for exam_date';
    t_det := t_det || n::text; t_pass := t_pass || (n = 1);

    -- ════ B. values ════
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"columns":["vsat","exam_date"]}')));
    t_name := t_name || text 'B a student booked on a date gets that date''s start time, next to its VSAT name';
    t_det := t_det || coalesce(pg_temp.row_of(r, e1)::text, r::text);
    t_pass := t_pass || ((pg_temp.row_of(r, e1)->>'exam_date')::timestamptz = s1 and pg_temp.row_of(r, e1)->>'vsat' = 'ZZTEST VSAT-E1'
                          and (pg_temp.row_of(r, e2)->>'exam_date')::timestamptz = s2);
    t_name := t_name || text 'B a student with no date gets an empty exam date';
    t_det := t_det || coalesce(pg_temp.row_of(r, e3)::text, 'missing');
    t_pass := t_pass || (pg_temp.row_of(r, e3) is not null and coalesce(pg_temp.row_of(r, e3)->>'exam_date', '') = '');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"columns":["vsat"]}')));
    t_name := t_name || text 'B not asked for → not returned';
    t_det := t_det || coalesce(pg_temp.row_of(r, e1)::text, 'missing');
    t_pass := t_pass || (pg_temp.row_of(r, e1) is not null and not (pg_temp.row_of(r, e1) ? 'exam_date'));

    update public.application_manager set exam_date_id = d2 where application_id = e1;  -- staff move the student
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"columns":["vsat","exam_date"]}')));
    t_name := t_name || text 'B after a move to another date the column follows the booking';
    t_det := t_det || coalesce(pg_temp.row_of(r, e1)::text, 'missing');
    t_pass := t_pass || ((pg_temp.row_of(r, e1)->>'exam_date')::timestamptz = s2 and pg_temp.row_of(r, e1)->>'vsat' = 'ZZTEST VSAT-E2');

    -- ════ C. filter ════
    s := to_char(s2 at time zone 'UTC', 'YYYY-MM-DD');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q(jsonb_build_object('filters', jsonb_build_array(jsonb_build_object('column', 'exam_date', 'op', 'eq', 'v', s))))));
    t_name := t_name || text 'C filter exam date = that day → only the students booked on it';
    t_det := t_det || (pg_temp.ids(r)::text || ' total=' || coalesce(r->>'total', r::text));
    t_pass := t_pass || (pg_temp.ids(r) = array[e1, e2] and (r->>'total')::int = 2);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"filters":[{"column":"exam_date","op":"isnull"}]}')));
    t_name := t_name || text 'C filter "is empty" → the student with no date';
    t_det := t_det || pg_temp.ids(r)::text;
    t_pass := t_pass || (pg_temp.ids(r) = array[e3]);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"filters":[{"column":"exam_date","op":"eq","v":"x'' or 1=1 --"}]}')));
    t_name := t_name || text 'C a bad filter value is refused (no SQL injection)';
    t_det := t_det || r::text;
    t_pass := t_pass || (r ? 'sqlstate');

    -- ════ D. CSV export ════
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_export', pg_temp.q('{"purpose":"csv","columns":["vsat","exam_date"]}')));
    t_name := t_name || text 'D the CSV export carries the exam date when chosen';
    t_det := t_det || left(coalesce(pg_temp.row_of(r, e2)::text, r::text), 300);
    t_pass := t_pass || ((pg_temp.row_of(r, e2)->>'exam_date')::timestamptz = s2);

    -- ════ S. access ════
    r := pg_temp.call_as(null, pg_temp.rpc('vsat_grid_list', '{}'::jsonb), true);
    t_name := t_name || text 'S signed out cannot list';
    t_det := t_det || r::text; t_pass := t_pass || (r ? 'sqlstate');
    t_name := t_name || text 'S the three changed functions stay private (no browser role can run them), search_path empty';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('vsat__grid', 'vsat__grid_catalog', 'vsat__grid_virt_expr')
       and (p.proconfig is distinct from array['search_path=""']
            or has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'));
    select count(*) into n from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('vsat__grid', 'vsat__grid_catalog', 'vsat__grid_virt_expr');
    t_det := t_det || (coalesce(s, 'ok') || ' n=' || n); t_pass := t_pass || (s is null and n = 3);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_vsat_grid_exam_date_tests();
