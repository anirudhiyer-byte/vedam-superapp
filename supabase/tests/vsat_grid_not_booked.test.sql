-- Tests for migration 0261 (STAGING ONLY): "Not booked" in the VSAT dropdown — exam_date_ids may carry 'none'
-- (= no VSAT slot yet), alone or with real VSAT ids; everything else about the VSAT filter is unchanged; the rollback
-- takes out only 0261's text.
--
-- How to run: paste this whole file into the staging SQL editor, or run it through the Supabase MCP, AFTER 0261 is applied.
-- The last statement returns one row per test: test | pass | detail. Everything is rolled back at the end (private error
-- code). The texts of 0261 and its rollback below are copied from the files when this file was made (copy them again
-- when one changes). Fake data only (@example.invalid, ZZTEST NBK names).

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

-- an application with or without a VSAT slot, moved to p_stage (null = left where it starts)
create or replace function pg_temp.mk_app(p_id text, p_date uuid, p_stage text)
returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '-' || left(md5(random()::text), 6) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage)
  values (u, 'ZZTEST NBK ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid') on conflict (lead_id) do nothing;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id)
  values (p_id, u, p_id, 'ZZTEST NBK ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune', p_date);
  if p_stage is not null then perform public.vsat__move(p_id, p_stage, 'active', 'zz test', 'system', null, null); end if;
  return p_id;
end $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  set local role authenticated;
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

-- every request is scoped to the test students by name, so real staging rows never count
create or replace function pg_temp.q(p jsonb)
returns jsonb language sql as $$
  select jsonb_build_object('search', jsonb_build_object('column', '_any', 'values', '["zztest nbk"]'::jsonb)) || coalesce(p, '{}'::jsonb)
$$;

create or replace function pg_temp.ids(r jsonb)
returns text language sql as $$
  select coalesce(string_agg(x->>'application_id', ',' order by x->>'application_id'), '') from jsonb_array_elements(coalesce(r->'rows', '[]'::jsonb)) x
$$;

create or replace function pg_temp.fp()
returns text language sql as $$
  select md5(pg_get_functiondef(p.oid)) || ' ' || coalesce(p.proacl::text, 'null')
    from pg_proc p where p.oid = 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure
$$;

create or replace function pg_temp.run_vsat_0261_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; nobody uuid; d1 uuid; a1 text; a2 text; a3 text; r jsonb; with0261 text; without0261 text; s text;
  mig text := $zm$-- 0261 · VSAT grid: "Not booked" in the VSAT dropdown (owner's request, 18 Dec 2026) — STAGING FIRST
--
-- The VSAT dropdown only lists real exam dates, so students with no VSAT slot yet could not be picked. The database already
-- counts them in the dropdown's facet under the key 'none' (null exam_date_id). This lets exam_date_ids carry that same
-- 'none' value (as interviewer_ids / counsellor_ids already do, 0140 / 0158):
--   exam_date_ids = ['none']            → only students with no VSAT slot
--   exam_date_ids = ['<uuid>', 'none']  → that VSAT or no slot
--   no exam_date_ids                    → everyone (unchanged)
-- Every caller goes through vsat__grid (vsat_grid_list, vsat_grid_export for CSV and comms), so one function changes.
--
-- Like 0219, this patches the text of whatever vsat__grid body is live (staging and production differ), and only if each
-- text is found the expected number of times; otherwise nothing is applied:
--   the declaration   v_form text[]; …                    once   → + v_nodate boolean
--   the parse line    select array_agg(x::uuid) into …    once   → 'none' sets v_nodate; other values must still be uuids
--   the filter        (v_dates is null or vis.exam_date_id = any(v_dates))   8 times (rows + 7 facets) → also null dates
-- New text carries a "0261" mark so the rollback takes out only what 0261 put in.
-- Grants unchanged (create or replace keeps them).
-- Rollback: supabase/rollback/0261_vsat_grid_not_booked_down.sql
-- Tests:    supabase/tests/vsat_grid_not_booked.test.sql

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  old_l text[] := array[
    $o$v_form text[]; v_pay text[]; v_ivs text[]; v_css text[];$o$,
    $o$select array_agg(x::uuid) into v_dates from jsonb_array_elements_text(coalesce(p->'exam_date_ids', '[]'::jsonb)) x;$o$,
    $o$(v_dates is null or vis.exam_date_id = any(v_dates))$o$];
  new_l text[] := array[
    $n$v_form text[]; v_pay text[]; v_ivs text[]; v_css text[]; v_nodate boolean := false; /* 0261 */$n$,
    $n$select array_agg(x::uuid) filter (where x <> 'none'), coalesce(bool_or(x = 'none'), false) /* 0261 */ into v_dates, v_nodate from jsonb_array_elements_text(coalesce(p->'exam_date_ids', '[]'::jsonb)) x;$n$,
    $n$((v_dates is null and not v_nodate) or vis.exam_date_id = any(v_dates) or (v_nodate and vis.exam_date_id is null)) /* 0261 */$n$];
  want int[] := array[1, 1, 8];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('/* 0261 */' in d) > 0 then
    raise notice '0261: vsat__grid already has the Not booked filter (md5 %), left alone', m;
    return;
  end if;
  for i in 1 .. 3 loop
    n := (length(d) - length(replace(d, old_l[i], ''))) / length(old_l[i]);
    if n <> want[i] then raise exception '0261: vsat__grid (md5 %) — text % found % times (must be %)', m, i, n, want[i]; end if;
    d := replace(d, old_l[i], new_l[i]);
  end loop;
  execute d;
  d := pg_get_functiondef(fn);
  for i in 1 .. 3 loop
    if position(old_l[i] in d) > 0 and i > 1 then raise exception '0261: vsat__grid still has the old text %', i; end if;
    if position(new_l[i] in d) = 0 then raise exception '0261: vsat__grid did not take change %', i; end if;
  end loop;
  raise notice '0261: vsat__grid patched (md5 % → %)', m, md5(d);
end $grid$;
$zm$;
  rb text := $zr$-- Rollback of 0261_vsat_grid_not_booked.sql: takes out only the three texts 0261 put into vsat__grid (marked "0261"),
-- so the VSAT filter accepts exam date ids only again. Nothing is changed if the 0261 texts are not there.
-- After the rollback, a request with exam_date_ids = ['none'] fails with BAD_VALUE: exam_date_ids (as before 0261);
-- roll the app code back too (src/lib/vsat/grid.ts vsatOptions, pipeline-panel.tsx).

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  new_l text[] := array[
    $n$v_form text[]; v_pay text[]; v_ivs text[]; v_css text[]; v_nodate boolean := false; /* 0261 */$n$,
    $n$select array_agg(x::uuid) filter (where x <> 'none'), coalesce(bool_or(x = 'none'), false) /* 0261 */ into v_dates, v_nodate from jsonb_array_elements_text(coalesce(p->'exam_date_ids', '[]'::jsonb)) x;$n$,
    $n$((v_dates is null and not v_nodate) or vis.exam_date_id = any(v_dates) or (v_nodate and vis.exam_date_id is null)) /* 0261 */$n$];
  old_l text[] := array[
    $o$v_form text[]; v_pay text[]; v_ivs text[]; v_css text[];$o$,
    $o$select array_agg(x::uuid) into v_dates from jsonb_array_elements_text(coalesce(p->'exam_date_ids', '[]'::jsonb)) x;$o$,
    $o$(v_dates is null or vis.exam_date_id = any(v_dates))$o$];
  want int[] := array[1, 1, 8];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('/* 0261 */' in d) = 0 then
    raise notice '0261 down: vsat__grid has no 0261 text (md5 %), left alone', m;
    return;
  end if;
  for i in 1 .. 3 loop
    n := (length(d) - length(replace(d, new_l[i], ''))) / length(new_l[i]);
    if n <> want[i] then raise exception '0261 down: vsat__grid (md5 %) — 0261 text % found % times (must be %)', m, i, n, want[i]; end if;
    d := replace(d, new_l[i], old_l[i]);
  end loop;
  if position('0261' in d) > 0 then raise exception '0261 down: a 0261 mark would be left behind'; end if;
  execute d;
  raise notice '0261 down: vsat__grid restored (md5 % → %)', m, md5(pg_get_functiondef(fn));
end $grid$;
$zr$;
begin
  begin
    -- 0. 0261 is applied (marks present), and the copies above are the files
    s := pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure);
    t_name := t_name || text '0 0261 is applied on this database (3 marked texts: 1 + 1 + 8)';
    t_det := t_det || format('marks: %s', (length(s) - length(replace(s, '/* 0261 */', ''))) / 10);
    t_pass := t_pass || ((length(s) - length(replace(s, '/* 0261 */', ''))) / 10 = 10);
    with0261 := pg_temp.fp();

    adm := pg_temp.mk_user('zz-nbk-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    nobody := pg_temp.mk_user('zz-nbk-none-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at)
    values ('ZZTEST VSAT-NBK', 'zz-nbk-1', current_date + 3, now() + interval '3 days', now() + interval '3 days 2 hours') returning id into d1;
    a1 := pg_temp.mk_app('ZZNBK1', d1, 'booked');                  -- booked on the test VSAT
    a2 := pg_temp.mk_app('ZZNBK2', null, 'application_fee_paid');  -- paid, no slot
    a3 := pg_temp.mk_app('ZZNBK3', null, null);                    -- applied, no slot

    -- A. the filter
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"exam_date_ids":["none"]}')));
    t_name := t_name || text 'A1 Not booked alone → only the two students with no VSAT slot'; t_det := t_det || left(coalesce(pg_temp.ids(r), '') || ' ' || r::text, 220);
    t_pass := t_pass || ((r->>'total')::int = 2 and pg_temp.ids(r) = 'ZZNBK2,ZZNBK3');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q(jsonb_build_object('exam_date_ids', jsonb_build_array(d1, 'none')))));
    t_name := t_name || text 'A2 a VSAT + Not booked → that VSAT or no slot (all three)'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 220);
    t_pass := t_pass || ((r->>'total')::int = 3);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q(jsonb_build_object('exam_date_ids', jsonb_build_array(d1)))));
    t_name := t_name || text 'A3 a VSAT alone → unchanged (only the booked student)'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 220);
    t_pass := t_pass || ((r->>'total')::int = 1 and pg_temp.ids(r) = 'ZZNBK1');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{}')));
    t_name := t_name || text 'A4 no VSAT filter → unchanged (all three)'; t_det := t_det || left(r::text, 220);
    t_pass := t_pass || ((r->>'total')::int = 3);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"exam_date_ids":["none"],"stages":["application_fee_paid"]}')));
    t_name := t_name || text 'A5 Not booked + Stage Fee paid → the paid student with no slot'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 220);
    t_pass := t_pass || ((r->>'total')::int = 1 and pg_temp.ids(r) = 'ZZNBK2');

    -- B. dropdown counts
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"exam_date_ids":["none"]}')));
    t_name := t_name || text 'B1 with Not booked chosen: VSAT counts still show every VSAT and none; Stage counts follow the filter';
    t_det := t_det || left((r->'facets')::text, 220);
    t_pass := t_pass || ((r->'facets'->'vsat'->>'none')::int = 2 and (r->'facets'->'vsat'->>(d1::text))::int = 1
                         and coalesce((r->'facets'->'stage'->>'booked')::int, 0) = 0 and (r->'facets'->'stage'->>'application_fee_paid')::int = 1
                         and (r->'facets'->'stage'->>'applied')::int = 1);

    -- C. bad input and access are unchanged
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', '{"exam_date_ids":["not-a-uuid"]}'));
    t_name := t_name || text 'C1 any other non-id value is still refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: exam_date_ids');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', '{"exam_date_ids":["None"]}'));
    t_name := t_name || text 'C2 the value is exact (None ≠ none)'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: exam_date_ids');
    r := pg_temp.call_as(nobody, pg_temp.rpc('vsat_grid_list', '{"exam_date_ids":["none"]}'));
    t_name := t_name || text 'C3 a user with no VSAT role is still refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');

    -- D. CSV export (same filter, audited)
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_export', pg_temp.q('{"exam_date_ids":["none"],"purpose":"csv","columns":["registered_name"]}')));
    t_name := t_name || text 'D1 Export CSV with Not booked → the two students with no slot'; t_det := t_det || left(r::text, 220);
    t_pass := t_pass || ((r->>'total')::int = 2 and pg_temp.ids(r) = 'ZZNBK2,ZZNBK3');

    -- E. rollback and re-apply
    execute rb;
    without0261 := pg_temp.fp();
    t_name := t_name || text 'E1 the rollback takes every 0261 text out'; t_det := t_det || without0261;
    t_pass := t_pass || (position('0261' in pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure)) = 0);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"exam_date_ids":["none"]}')));
    t_name := t_name || text 'E2 …so Not booked is refused again (as before 0261)'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: exam_date_ids');
    execute rb;
    t_name := t_name || text 'E3 running the rollback twice changes nothing'; t_det := t_det || pg_temp.fp(); t_pass := t_pass || (pg_temp.fp() = without0261);
    execute mig;
    t_name := t_name || text 'E4 0261 again → exactly the same function and grants as before the rollback'; t_det := t_det || pg_temp.fp(); t_pass := t_pass || (pg_temp.fp() = with0261);
    execute mig;
    t_name := t_name || text 'E5 running 0261 twice changes nothing'; t_det := t_det || pg_temp.fp(); t_pass := t_pass || (pg_temp.fp() = with0261);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 220) as detail from pg_temp.run_vsat_0261_tests();
