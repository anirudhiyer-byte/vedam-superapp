-- Tests for migration 0266 (STAGING ONLY): Source dropdown on VSAT Applications, the same as VSAT Leads
-- (lead_manager.lead_source, exact value; empty = 'none'). Filter alone / with others, the Source count ignores its own
-- filter while every other count follows it, bad input refused, Export CSV, rollback and re-apply.
--
-- How to run: paste into the staging SQL editor (or the Supabase MCP) AFTER 0266 is applied. Returns test | pass | detail.
-- Everything is rolled back at the end. The 0266 and rollback texts below are copies of the files (copy again if one
-- changes). Fake data only (@example.invalid, ZZTEST SRC names, sources ZZSRC-A / ZZSRC-B).

create or replace function pg_temp.mk_user(p_email text) returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data) values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- an application whose lead has lead_source p_src (null = no source), moved to p_stage (null = where it starts)
create or replace function pg_temp.mk_app(p_id text, p_src text, p_stage text) returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '-' || left(md5(random()::text), 6) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage, lead_source)
  values (u, 'ZZTEST SRC ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid', p_src)
  on conflict (lead_id) do update set lead_source = excluded.lead_source;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied)
  values (p_id, u, p_id, 'ZZTEST SRC ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune');
  if p_stage is not null then perform public.vsat__move(p_id, p_stage, 'active', 'zz test', 'system', null, null); end if;
  return p_id;
end $$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  set local role authenticated; execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role; perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.rpc(p_fn text, p jsonb) returns text language sql as $$ select format('select to_jsonb(public.%I(%L::jsonb))', p_fn, p::text) $$;
create or replace function pg_temp.q(p jsonb) returns jsonb language sql as $$
  select jsonb_build_object('search', jsonb_build_object('column', '_any', 'values', '["zztest src"]'::jsonb)) || coalesce(p, '{}'::jsonb) $$;
create or replace function pg_temp.ids(r jsonb) returns text language sql as $$
  select coalesce(string_agg(x->>'application_id', ',' order by x->>'application_id'), '') from jsonb_array_elements(coalesce(r->'rows', '[]'::jsonb)) x $$;
create or replace function pg_temp.fp() returns text language sql as $$
  select md5(pg_get_functiondef(p.oid)) || ' ' || coalesce(p.proacl::text, 'null') from pg_proc p
   where p.oid = 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure $$;

create or replace function pg_temp.run_vsat_0266_tests() returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; nobody uuid; r jsonb; with0266 text; without0266 text; s text; big jsonb;
  mig text := $zm$-- 0266 · VSAT Applications: Source dropdown, the same as VSAT Leads (owner's request, 22 Dec 2026) — STAGING FIRST
--
-- VSAT Leads filters and counts Source on the lead's lead_source (0159: exact stored value, empty = 'none'). VSAT
-- Applications had no Source. This gives vsat__grid the same: request key "sources" (up to 50 values, each up to 100
-- characters, blanks dropped) and a "source" count in the facets. Every caller goes through vsat__grid (list, Export CSV,
-- Send Communication), so one function changes.
--
-- How: the visible-rows step is renamed vis0 and carries k_source (the application's lead → lead_manager.lead_source); a
-- thin "vis" step applies the Source filter, so the table, the totals and every existing count follow it unchanged; the
-- new "source" count reads vis0 with all the other filters (not its own), exactly like the other dropdowns.
--
-- Like 0219 / 0261, this patches the text of whatever vsat__grid body is live (staging and production differ), only if
-- each text is found exactly once; otherwise nothing is applied. Every new piece carries a "0266" mark.
-- Grants unchanged (create or replace keeps them).
-- Rollback: supabase/rollback/0266_vsat_grid_source_down.sql
-- Tests:    supabase/tests/vsat_grid_source.test.sql

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  a text[] := array[
    $o$array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'search', 'columns', 'application_ids', 'limit', 'offset']);$o$,
    $o$foreach k in array array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'columns', 'application_ids'] loop$o$,
    $o$v_nodate boolean := false; /* 0261 */$o$,
    $o$  exception when others then raise exception 'BAD_VALUE: exam_date_ids' using errcode = '22023'; end;
$o$,
    $o$  with vis as materialized (
    select vp.application_id, vp.attempt_no, vp.stage, vp.status, vp.stage_changed_at, am.exam_date_id,$o$,
    $o$  ), base as materialized (
    select * from vis
$o$,
    $o$           'counsellor_name', (select$o$];
  b text[] := array[
    $n$array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'search', 'columns', 'application_ids', 'limit', 'offset', 'sources' /* 0266 */]);$n$,
    $n$foreach k in array array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'columns', 'application_ids', 'sources' /* 0266 */] loop$n$,
    $n$v_nodate boolean := false; /* 0261 */ v_srcs text[]; /* 0266 */$n$,
    $n$  exception when others then raise exception 'BAD_VALUE: exam_date_ids' using errcode = '22023'; end;
  -- 0266: Source, as on VSAT Leads (the lead's lead_source, exact value): up to 50 values of up to 100 characters
  select array_agg(x) into v_srcs from jsonb_array_elements_text(coalesce(p->'sources', '[]'::jsonb)) x where btrim(x) <> ''; /* 0266 */
  if coalesce(array_length(v_srcs, 1), 0) > 50 or exists (select 1 from unnest(v_srcs) as q0266(v) where char_length(q0266.v) > 100) then raise exception 'BAD_VALUE: sources' using errcode = '22023'; end if; /* 0266 */
$n$,
    $n$  with vis0 as materialized ( /* 0266 */
    select vp.application_id, vp.attempt_no, vp.stage, vp.status, vp.stage_changed_at, am.exam_date_id,
           (select lm.lead_source from public.lead_manager lm where lm.lead_id = am.lead_id) k_source, /* 0266 */$n$,
    $n$  ), vis as materialized ( /* 0266: the Source filter; every count below follows it, except Source's own */
    select * from vis0 where v_srcs is null or vis0.k_source = any(v_srcs)
  ), base as materialized (
    select * from vis
$n$,
    $n$           'source', (select coalesce(jsonb_object_agg(coalesce(x.k_source, 'none'), x.n), '{}'::jsonb) from ( /* 0266 */
                        select vis0.k_source, count(*) n from vis0
                         where (v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css)) group by vis0.k_source) x),
           'counsellor_name', (select$n$];
  want int[] := array[1, 1, 1, 1, 1, 1, 1];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('0266' in d) > 0 then raise notice '0266: vsat__grid already has the Source filter (md5 %), left alone', m; return; end if;
  for i in 1 .. array_length(a, 1) loop
    n := (length(d) - length(replace(d, a[i], ''))) / length(a[i]);
    if n <> want[i] then raise exception '0266: vsat__grid (md5 %) — text % found % times (must be %)', m, i, n, want[i]; end if;
    d := replace(d, a[i], b[i]);
  end loop;
  if position('/* 0266 */' in d) = 0 then raise exception '0266: the patch did not take'; end if;
  execute d;
  raise notice '0266: vsat__grid md5 % → %', m, md5(pg_get_functiondef(fn));
end $grid$;
$zm$;
  rb text := $zr$-- Rollback of 0266_vsat_grid_source.sql: takes out only the pieces 0266 put into vsat__grid (each marked "0266"), so
-- VSAT Applications has no Source filter or count again. After it, a request with "sources" is refused (UNKNOWN_KEY), as
-- before 0266; roll the app code back too (pipeline-panel.tsx Source dropdown).

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  a text[] := array[
    $n$array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'search', 'columns', 'application_ids', 'limit', 'offset', 'sources' /* 0266 */]);$n$,
    $n$foreach k in array array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'columns', 'application_ids', 'sources' /* 0266 */] loop$n$,
    $n$v_nodate boolean := false; /* 0261 */ v_srcs text[]; /* 0266 */$n$,
    $n$  exception when others then raise exception 'BAD_VALUE: exam_date_ids' using errcode = '22023'; end;
  -- 0266: Source, as on VSAT Leads (the lead's lead_source, exact value): up to 50 values of up to 100 characters
  select array_agg(x) into v_srcs from jsonb_array_elements_text(coalesce(p->'sources', '[]'::jsonb)) x where btrim(x) <> ''; /* 0266 */
  if coalesce(array_length(v_srcs, 1), 0) > 50 or exists (select 1 from unnest(v_srcs) as q0266(v) where char_length(q0266.v) > 100) then raise exception 'BAD_VALUE: sources' using errcode = '22023'; end if; /* 0266 */
$n$,
    $n$  with vis0 as materialized ( /* 0266 */
    select vp.application_id, vp.attempt_no, vp.stage, vp.status, vp.stage_changed_at, am.exam_date_id,
           (select lm.lead_source from public.lead_manager lm where lm.lead_id = am.lead_id) k_source, /* 0266 */$n$,
    $n$  ), vis as materialized ( /* 0266: the Source filter; every count below follows it, except Source's own */
    select * from vis0 where v_srcs is null or vis0.k_source = any(v_srcs)
  ), base as materialized (
    select * from vis
$n$,
    $n$           'source', (select coalesce(jsonb_object_agg(coalesce(x.k_source, 'none'), x.n), '{}'::jsonb) from ( /* 0266 */
                        select vis0.k_source, count(*) n from vis0
                         where (v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css)) group by vis0.k_source) x),
           'counsellor_name', (select$n$];
  b text[] := array[
    $o$array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'search', 'columns', 'application_ids', 'limit', 'offset']);$o$,
    $o$foreach k in array array['scope', 'stages', 'statuses', 'exam_date_ids', 'campuses', 'form_stages', 'payment_stages', 'interviewer_ids', 'counsellor_ids', 'filters', 'columns', 'application_ids'] loop$o$,
    $o$v_nodate boolean := false; /* 0261 */$o$,
    $o$  exception when others then raise exception 'BAD_VALUE: exam_date_ids' using errcode = '22023'; end;
$o$,
    $o$  with vis as materialized (
    select vp.application_id, vp.attempt_no, vp.stage, vp.status, vp.stage_changed_at, am.exam_date_id,$o$,
    $o$  ), base as materialized (
    select * from vis
$o$,
    $o$           'counsellor_name', (select$o$];
  want int[] := array[1, 1, 1, 1, 1, 1, 1];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('0266' in d) = 0 then raise notice '0266 down: vsat__grid has no 0266 text (md5 %), left alone', m; return; end if;
  for i in 1 .. array_length(a, 1) loop
    n := (length(d) - length(replace(d, a[i], ''))) / length(a[i]);
    if n <> want[i] then raise exception '0266 down: vsat__grid (md5 %) — text % found % times (must be %)', m, i, n, want[i]; end if;
    d := replace(d, a[i], b[i]);
  end loop;
  if position('0266' in d) > 0 then raise exception '0266 down: a 0266 mark would be left behind'; end if;
  execute d;
  raise notice '0266 down: vsat__grid md5 % → %', m, md5(pg_get_functiondef(fn));
end $grid$;
$zr$;
begin
  begin
    s := pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure);
    t_name := t_name || text '0 0266 is applied on this database'; t_det := t_det || format('0266 marks: %s', (length(s) - length(replace(s, '0266', ''))) / 4);
    t_pass := t_pass || (position('/* 0266 */' in s) > 0);
    with0266 := pg_temp.fp();

    adm := pg_temp.mk_user('zz-src-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    nobody := pg_temp.mk_user('zz-src-none-' || left(md5(random()::text), 6) || '@example.invalid');
    perform pg_temp.mk_app('ZZSRC1', 'ZZSRC-A', 'application_fee_paid');
    perform pg_temp.mk_app('ZZSRC2', 'ZZSRC-A', null);
    perform pg_temp.mk_app('ZZSRC3', 'ZZSRC-B', 'application_fee_paid');
    perform pg_temp.mk_app('ZZSRC4', null, null);

    -- A. the filter
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"sources":["ZZSRC-A"]}')));
    t_name := t_name || text 'A1 one source → only its students'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 2 and pg_temp.ids(r) = 'ZZSRC1,ZZSRC2');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"sources":["ZZSRC-A","ZZSRC-B"]}')));
    t_name := t_name || text 'A2 two sources → either'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 3 and pg_temp.ids(r) = 'ZZSRC1,ZZSRC2,ZZSRC3');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{}')));
    t_name := t_name || text 'A3 no Source filter → everyone, unchanged (incl. no source)'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 4);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"sources":["ZZSRC-A"],"stages":["application_fee_paid"]}')));
    t_name := t_name || text 'A4 Source + Stage together'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 1 and pg_temp.ids(r) = 'ZZSRC1');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"sources":["zzsrc-a"]}')));
    t_name := t_name || text 'A5 exact value, as on VSAT Leads (zzsrc-a ≠ ZZSRC-A)'; t_det := t_det || left(r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 0);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"sources":["  "]}')));
    t_name := t_name || text 'A6 a blank value is dropped (no filter)'; t_det := t_det || left(r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 4);

    -- B. counts
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"sources":["ZZSRC-A"]}')));
    t_name := t_name || text 'B1 Source count ignores its own filter (A 2, B 1, none 1); Stage count follows it';
    t_det := t_det || left((r->'facets'->'source')::text || ' stage ' || (r->'facets'->'stage')::text, 200);
    t_pass := t_pass || ((r->'facets'->'source'->>'ZZSRC-A')::int = 2 and (r->'facets'->'source'->>'ZZSRC-B')::int = 1 and (r->'facets'->'source'->>'none')::int = 1
                         and (select sum(v::int) from jsonb_each_text(r->'facets'->'stage') e(k, v)) = 2);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"stages":["application_fee_paid"]}')));
    t_name := t_name || text 'B2 Source count follows the other filters (Stage Fee paid → A 1, B 1)'; t_det := t_det || left((r->'facets'->'source')::text, 200);
    t_pass := t_pass || ((r->'facets'->'source'->>'ZZSRC-A')::int = 1 and (r->'facets'->'source'->>'ZZSRC-B')::int = 1 and not (r->'facets'->'source') ? 'none');

    -- C. bad input and access
    select jsonb_build_object('sources', jsonb_agg('s' || g)) into big from generate_series(1, 51) g;
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', big));
    t_name := t_name || text 'C1 more than 50 sources refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: sources');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', jsonb_build_object('sources', jsonb_build_array(repeat('x', 101)))));
    t_name := t_name || text 'C2 a value over 100 characters refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: sources');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', '{"sources":"ZZSRC-A"}'));
    t_name := t_name || text 'C3 sources must be a list'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: sources');
    r := pg_temp.call_as(nobody, pg_temp.rpc('vsat_grid_list', '{"sources":["ZZSRC-A"]}'));
    t_name := t_name || text 'C4 a user with no VSAT role is still refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', '{"source":["ZZSRC-A"]}'));
    t_name := t_name || text 'C5 unknown keys still refused (source ≠ sources)'; t_det := t_det || r::text; t_pass := t_pass || (r ? 'message' and r->>'message' <> '');

    -- D. Export CSV
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_export', pg_temp.q('{"sources":["ZZSRC-B"],"purpose":"csv","columns":["registered_name"]}')));
    t_name := t_name || text 'D1 Export CSV follows the Source filter'; t_det := t_det || left(r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 1 and pg_temp.ids(r) = 'ZZSRC3');

    -- E. rollback and re-apply
    execute rb; without0266 := pg_temp.fp();
    t_name := t_name || text 'E1 rollback takes every 0266 piece out'; t_det := t_det || without0266;
    t_pass := t_pass || (position('0266' in pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure)) = 0);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"sources":["ZZSRC-A"]}')));
    t_name := t_name || text 'E2 …so "sources" is refused again (as before 0266)'; t_det := t_det || r::text; t_pass := t_pass || (r ? 'message');
    execute rb;
    t_name := t_name || text 'E3 rollback twice changes nothing'; t_det := t_det || pg_temp.fp(); t_pass := t_pass || (pg_temp.fp() = without0266);
    execute mig;
    t_name := t_name || text 'E4 0266 again → same function and grants as before the rollback'; t_det := t_det || pg_temp.fp(); t_pass := t_pass || (pg_temp.fp() = with0266);
    execute mig;
    t_name := t_name || text 'E5 0266 twice changes nothing'; t_det := t_det || pg_temp.fp(); t_pass := t_pass || (pg_temp.fp() = with0266);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 220) as detail from pg_temp.run_vsat_0266_tests();
