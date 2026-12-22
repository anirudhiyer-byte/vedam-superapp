-- Tests for migration 0274 (STAGING ONLY): "Slot" dropdown on VSAT Applications (Slot selected / No slot), with counts.
-- Filter alone / with others, the Slot count ignores its own filter while every other count follows it, Source's count
-- follows Slot, bad input refused, Export CSV, rollback and re-apply (back to the exact pre-0274 function).
--
-- How to run: paste into the staging SQL editor (or the Supabase MCP) AFTER 0274 is applied. Returns test | pass | detail.
-- Everything is rolled back at the end. The 0274 and rollback texts below are copies of the files (copy again if one
-- changes). Fake data only (@example.invalid, ZZTEST SLT names, source ZZSLT-A / ZZSLT-B).
--
-- Fixtures:  ZZSLT1  VSAT date picked                                   → selected
--            ZZSLT2  no date, never booked                              → no slot
--            ZZSLT3  no date, pipeline now at exam_taken                → selected (went further)
--            ZZSLT4  no date, was booked once, now back at applied      → selected (history)
--            ZZSLT5  no date, exam_given = true                         → selected
--            ZZSLT6  no date, never booked, source ZZSLT-B              → no slot

create or replace function pg_temp.mk_user(p_email text) returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data) values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.mk_app(p_id text, p_src text, p_date uuid) returns text language plpgsql as $$
declare u uuid := pg_temp.mk_user(lower(p_id) || '-' || left(md5(random()::text), 6) || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, lead_stage, lead_source)
  values (u, 'ZZTEST SLT ' || p_id, lower(p_id) || '@example.invalid', 'applicant_paid', p_src)
  on conflict (lead_id) do update set lead_source = excluded.lead_source;
  insert into public.application_manager (application_id, lead_id, application_no, registered_name, registered_email, campus_applied, exam_date_id)
  values (p_id, u, p_id, 'ZZTEST SLT ' || p_id, lower(p_id) || '@example.invalid', 'Ajeenkya DY Patil University — Pune', p_date);
  insert into public.vsat_pipeline (application_id, attempt_no, stage, status) values (p_id, 1, 'applied', 'active')
  on conflict (application_id) do nothing;   -- the application trigger may already have made the row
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
  select jsonb_build_object('search', jsonb_build_object('column', '_any', 'values', '["zztest slt"]'::jsonb)) || coalesce(p, '{}'::jsonb) $$;
create or replace function pg_temp.ids(r jsonb) returns text language sql as $$
  select coalesce(string_agg(x->>'application_id', ',' order by x->>'application_id'), '') from jsonb_array_elements(coalesce(r->'rows', '[]'::jsonb)) x $$;
create or replace function pg_temp.fp() returns text language sql as $$
  select md5(pg_get_functiondef(p.oid)) || ' ' || coalesce(p.proacl::text, 'null') from pg_proc p
   where p.oid = 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure $$;

create or replace function pg_temp.run_vsat_0274_tests() returns table (test text, pass boolean, detail text) language plpgsql as $tst$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; nobody uuid; d1 uuid; r jsonb; with0274 text; without0274 text; s text;
  mig text := $zm$-- 0274 · VSAT Applications: a "Slot" dropdown (owner's request, 22 Dec 2026) — STAGING FIRST
--
-- Why: the owner wants "Slot selected" (the Season Dashboard funnel's "VSAT Slot selected" step) as a dropdown inside
-- VSAT Applications, with counts, like Source (0266).
--
-- What: vsat__grid gets request key "slots" ('selected' | 'none'; anything else → BAD_VALUE: slots) and a "slot" count in
-- the facets ({selected: n, none: n}). Every caller goes through vsat__grid (list, Export CSV, Send Communication).
--   Slot selected = the application picked a VSAT date, gave the exam, blocked a seat, or its pipeline is / ever was in
--   booked or any stage after it (the same rule as the funnel, 0229 / 0230, for one application).
--   The rows step (vis0) carries k_slot; "vis" applies Source and Slot, so the table, the totals and every other count
--   follow both; Source's own count follows Slot, and Slot's own count follows every filter except Slot.
--
-- Like 0266, this patches the text of whatever vsat__grid body is live, only if each text is found exactly once;
-- otherwise nothing is applied. Every new piece carries a "0274" mark. Grants unchanged.
-- Cost: one indexed look-up per visible row (vsat_stage_history by application_id) when the history is needed.
-- Rollback: supabase/rollback/0274_vsat_grid_slot_down.sql (the exact reverse text swap). Order: 0274's rollback must run
--           before 0266's (0274 sits on 0266's lines), so supabase/tests/vsat_grid_source.test.sql (which rolls 0266 back
--           and forth) only runs on a database without 0274.
-- Tests:    supabase/tests/vsat_grid_slot.test.sql

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  a text[] := array[
    $o$'limit', 'offset', 'sources' /* 0266 */]);$o$,
    $o$'application_ids', 'sources' /* 0266 */] loop$o$,
    $o$v_srcs text[]; /* 0266 */$o$,
    $o$then raise exception 'BAD_VALUE: sources' using errcode = '22023'; end if; /* 0266 */
$o$,
    $o$(select lm.lead_source from public.lead_manager lm where lm.lead_id = am.lead_id) k_source, /* 0266 */$o$,
    $o$select * from vis0 where v_srcs is null or vis0.k_source = any(v_srcs)$o$,
    $o$(v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css)) group by vis0.k_source) x),$o$];
  b text[] := array[
    $n$'limit', 'offset', 'sources' /* 0266 */, 'slots' /* 0274 */]);$n$,
    $n$'application_ids', 'sources' /* 0266 */, 'slots' /* 0274 */] loop$n$,
    $n$v_srcs text[]; /* 0266 */ v_slots text[]; /* 0274 */$n$,
    $n$then raise exception 'BAD_VALUE: sources' using errcode = '22023'; end if; /* 0266 */
  -- 0274: Slot, 'selected' | 'none' (the Season funnel's "VSAT Slot selected" rule)
  select array_agg(distinct x) into v_slots from jsonb_array_elements_text(coalesce(p->'slots', '[]'::jsonb)) x where btrim(x) <> ''; /* 0274 */
  if exists (select 1 from unnest(v_slots) as q0274(v) where q0274.v not in ('selected', 'none')) then raise exception 'BAD_VALUE: slots' using errcode = '22023'; end if; /* 0274 */
$n$,
    $n$(select lm.lead_source from public.lead_manager lm where lm.lead_id = am.lead_id) k_source, /* 0266 */
           (am.exam_date_id is not null or coalesce(am.exam_given, false) or am.enrollment_stage = 'approved'
            or vp.stage = any(array['booked', 'eligible', 'vsat_not_appeared', 'exam_taken', 'vsat_not_cleared', 'vsat_cleared', 'interview_scheduled', 'pi_not_appeared', 'interviewed', 'pi_not_cleared', 'pi_cleared', 'counselling_scheduled', 'counselling_not_appeared', 'counselled', 'offer_sent', 'offer_lapsed', 'offer_cancelled', 'seat_blocked', 'enrolled'])
            or exists (select 1 from public.vsat_stage_history h0274 where h0274.application_id = vp.application_id
                          and h0274.to_stage = any(array['booked', 'eligible', 'vsat_not_appeared', 'exam_taken', 'vsat_not_cleared', 'vsat_cleared', 'interview_scheduled', 'pi_not_appeared', 'interviewed', 'pi_not_cleared', 'pi_cleared', 'counselling_scheduled', 'counselling_not_appeared', 'counselled', 'offer_sent', 'offer_lapsed', 'offer_cancelled', 'seat_blocked', 'enrolled']))) k_slot, /* 0274 */$n$,
    $n$select * from vis0 where (v_srcs is null or vis0.k_source = any(v_srcs))
                         and (v_slots is null or (case when vis0.k_slot then 'selected' else 'none' end) = any(v_slots)) /* 0274 */$n$,
    $n$(v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css))
                           and (v_slots is null or (case when vis0.k_slot then 'selected' else 'none' end) = any(v_slots)) /* 0274 */ group by vis0.k_source) x),
           'slot', (select coalesce(jsonb_object_agg(x.k, x.n), '{}'::jsonb) from ( /* 0274 */
                        select case when vis0.k_slot then 'selected' else 'none' end k, count(*) n from vis0
                         where (v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css))
                           and (v_srcs is null or vis0.k_source = any(v_srcs)) group by 1) x),$n$];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('0274' in d) > 0 then raise notice '0274: vsat__grid already has the Slot filter (md5 %), left alone', m; return; end if;
  if position('/* 0266 */' in d) = 0 then raise exception '0274: vsat__grid (md5 %) has no 0266 Source filter; apply 0266 first', m; end if;
  for i in 1 .. array_length(a, 1) loop
    n := (length(d) - length(replace(d, a[i], ''))) / length(a[i]);
    if n <> 1 then raise exception '0274: vsat__grid (md5 %) — text % found % times (must be 1)', m, i, n; end if;
    d := replace(d, a[i], b[i]);
  end loop;
  if position('/* 0274 */' in d) = 0 then raise exception '0274: the patch did not take'; end if;
  execute d;
  raise notice '0274: vsat__grid md5 % → %', m, md5(pg_get_functiondef(fn));
end $grid$;
$zm$;
  rb text := $zr$-- Rollback of 0274 (VSAT Applications Slot dropdown): the exact reverse of the 0274 text swap, only if each 0274 text
-- is found exactly once; otherwise nothing is changed. Afterwards vsat__grid is byte-for-byte what it was before 0274.

do $grid$
declare
  fn regprocedure := 'public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure;
  d text; m text; i int; n int;
  a text[] := array[
    $n$'limit', 'offset', 'sources' /* 0266 */, 'slots' /* 0274 */]);$n$,
    $n$'application_ids', 'sources' /* 0266 */, 'slots' /* 0274 */] loop$n$,
    $n$v_srcs text[]; /* 0266 */ v_slots text[]; /* 0274 */$n$,
    $n$then raise exception 'BAD_VALUE: sources' using errcode = '22023'; end if; /* 0266 */
  -- 0274: Slot, 'selected' | 'none' (the Season funnel's "VSAT Slot selected" rule)
  select array_agg(distinct x) into v_slots from jsonb_array_elements_text(coalesce(p->'slots', '[]'::jsonb)) x where btrim(x) <> ''; /* 0274 */
  if exists (select 1 from unnest(v_slots) as q0274(v) where q0274.v not in ('selected', 'none')) then raise exception 'BAD_VALUE: slots' using errcode = '22023'; end if; /* 0274 */
$n$,
    $n$(select lm.lead_source from public.lead_manager lm where lm.lead_id = am.lead_id) k_source, /* 0266 */
           (am.exam_date_id is not null or coalesce(am.exam_given, false) or am.enrollment_stage = 'approved'
            or vp.stage = any(array['booked', 'eligible', 'vsat_not_appeared', 'exam_taken', 'vsat_not_cleared', 'vsat_cleared', 'interview_scheduled', 'pi_not_appeared', 'interviewed', 'pi_not_cleared', 'pi_cleared', 'counselling_scheduled', 'counselling_not_appeared', 'counselled', 'offer_sent', 'offer_lapsed', 'offer_cancelled', 'seat_blocked', 'enrolled'])
            or exists (select 1 from public.vsat_stage_history h0274 where h0274.application_id = vp.application_id
                          and h0274.to_stage = any(array['booked', 'eligible', 'vsat_not_appeared', 'exam_taken', 'vsat_not_cleared', 'vsat_cleared', 'interview_scheduled', 'pi_not_appeared', 'interviewed', 'pi_not_cleared', 'pi_cleared', 'counselling_scheduled', 'counselling_not_appeared', 'counselled', 'offer_sent', 'offer_lapsed', 'offer_cancelled', 'seat_blocked', 'enrolled']))) k_slot, /* 0274 */$n$,
    $n$select * from vis0 where (v_srcs is null or vis0.k_source = any(v_srcs))
                         and (v_slots is null or (case when vis0.k_slot then 'selected' else 'none' end) = any(v_slots)) /* 0274 */$n$,
    $n$(v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css))
                           and (v_slots is null or (case when vis0.k_slot then 'selected' else 'none' end) = any(v_slots)) /* 0274 */ group by vis0.k_source) x),
           'slot', (select coalesce(jsonb_object_agg(x.k, x.n), '{}'::jsonb) from ( /* 0274 */
                        select case when vis0.k_slot then 'selected' else 'none' end k, count(*) n from vis0
                         where (v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css))
                           and (v_srcs is null or vis0.k_source = any(v_srcs)) group by 1) x),$n$];
  b text[] := array[
    $o$'limit', 'offset', 'sources' /* 0266 */]);$o$,
    $o$'application_ids', 'sources' /* 0266 */] loop$o$,
    $o$v_srcs text[]; /* 0266 */$o$,
    $o$then raise exception 'BAD_VALUE: sources' using errcode = '22023'; end if; /* 0266 */
$o$,
    $o$(select lm.lead_source from public.lead_manager lm where lm.lead_id = am.lead_id) k_source, /* 0266 */$o$,
    $o$select * from vis0 where v_srcs is null or vis0.k_source = any(v_srcs)$o$,
    $o$(v_stages is null or vis0.stage = any(v_stages)) and (v_statuses is null or vis0.status = any(v_statuses))
                           and ((v_dates is null and not v_nodate) or vis0.exam_date_id = any(v_dates) or (v_nodate and vis0.exam_date_id is null)) and (v_campuses is null or vis0.campus = any(v_campuses))
                           and (v_form is null or vis0.form_stage = any(v_form)) and (v_pay is null or vis0.pay_stage = any(v_pay))
                           and (v_ivs is null or vis0.iv_id = any(v_ivs)) and (v_css is null or vis0.cs_id = any(v_css)) group by vis0.k_source) x),$o$];
begin
  d := pg_get_functiondef(fn);
  m := md5(d);
  if position('0274' in d) = 0 then raise notice '0274 down: vsat__grid has no Slot filter (md5 %), left alone', m; return; end if;
  for i in 1 .. array_length(a, 1) loop
    n := (length(d) - length(replace(d, a[i], ''))) / length(a[i]);
    if n <> 1 then raise exception '0274 down: vsat__grid (md5 %) — text % found % times (must be 1)', m, i, n; end if;
    d := replace(d, a[i], b[i]);
  end loop;
  if position('0274' in d) > 0 then raise exception '0274 down: a 0274 piece is still there'; end if;
  execute d;
  raise notice '0274 down: vsat__grid md5 % → %', m, md5(pg_get_functiondef(fn));
end $grid$;
$zr$;
begin
  begin
    s := pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure);
    t_name := t_name || text '0 0274 is applied on this database'; t_det := t_det || format('0274 marks: %s', (length(s) - length(replace(s, '0274', ''))) / 4);
    t_pass := t_pass || (position('/* 0274 */' in s) > 0);
    with0274 := pg_temp.fp();

    adm := pg_temp.mk_user('zz-slt-adm-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    nobody := pg_temp.mk_user('zz-slt-none-' || left(md5(random()::text), 6) || '@example.invalid');
    insert into public.vsat_exam_dates (label, wheebox_test_id, exam_date, start_at, end_at, enabled)
    values ('ZZTEST SLT VSAT', 'ZZTEST', date '2031-03-25', timestamptz '2031-03-25 15:00+05:30', timestamptz '2031-03-25 17:00+05:30', false)
    returning id into d1;
    perform pg_temp.mk_app('ZZSLT1', 'ZZSLT-A', d1);
    update public.vsat_pipeline set stage = 'booked' where application_id = 'ZZSLT1';
    perform pg_temp.mk_app('ZZSLT2', 'ZZSLT-A', null);
    perform pg_temp.mk_app('ZZSLT3', 'ZZSLT-A', null);
    update public.vsat_pipeline set stage = 'exam_taken' where application_id = 'ZZSLT3';
    perform pg_temp.mk_app('ZZSLT4', 'ZZSLT-A', null);
    insert into public.vsat_stage_history (application_id, attempt_no, from_stage, to_stage, from_status, to_status, reason, source)
    values ('ZZSLT4', 1, 'applied', 'booked', 'active', 'active', 'zz test', 'system');
    update public.vsat_pipeline set stage = 'applied' where application_id = 'ZZSLT4';
    perform pg_temp.mk_app('ZZSLT5', 'ZZSLT-A', null);
    update public.application_manager set exam_given = true where application_id = 'ZZSLT5';
    update public.vsat_pipeline set stage = 'applied' where application_id = 'ZZSLT5';  -- keep it at applied: only exam_given says "slot"
    perform pg_temp.mk_app('ZZSLT6', 'ZZSLT-B', null);

    -- A. the filter
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"slots":["selected"]}')));
    t_name := t_name || text 'A1 Slot selected → date picked, went further, booked once, exam given'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 4 and pg_temp.ids(r) = 'ZZSLT1,ZZSLT3,ZZSLT4,ZZSLT5');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"slots":["none"]}')));
    t_name := t_name || text 'A2 No slot → never booked'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 2 and pg_temp.ids(r) = 'ZZSLT2,ZZSLT6');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"slots":["selected","none"]}')));
    t_name := t_name || text 'A3 both → everyone'; t_det := t_det || left(r::text, 120); t_pass := t_pass || ((r->>'total')::int = 6);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{}')));
    t_name := t_name || text 'A4 no Slot filter → everyone, unchanged'; t_det := t_det || left(r::text, 120); t_pass := t_pass || ((r->>'total')::int = 6);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"slots":["none"],"sources":["ZZSLT-B"]}')));
    t_name := t_name || text 'A5 Slot + Source together'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 1 and pg_temp.ids(r) = 'ZZSLT6');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"slots":["selected"],"stages":["applied"]}')));
    t_name := t_name || text 'A6 Slot + Stage together (selected and still at applied: 4, 5)'; t_det := t_det || left(pg_temp.ids(r) || ' ' || r::text, 200);
    t_pass := t_pass || (pg_temp.ids(r) = 'ZZSLT4,ZZSLT5');

    -- B. counts
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"slots":["selected"]}')));
    t_name := t_name || text 'B1 Slot count ignores its own filter (selected 4, none 2); Source count follows it (A 4)';
    t_det := t_det || left((r->'facets'->'slot')::text || ' source ' || (r->'facets'->'source')::text, 200);
    t_pass := t_pass || ((r->'facets'->'slot'->>'selected')::int = 4 and (r->'facets'->'slot'->>'none')::int = 2
                         and (r->'facets'->'source'->>'ZZSLT-A')::int = 4 and not (r->'facets'->'source') ? 'ZZSLT-B');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"slots":["none"]}')));
    t_name := t_name || text 'B2 Stage count follows Slot (No slot → only applied, 2)';
    t_det := t_det || left((r->'facets'->'stage')::text, 200);
    t_pass := t_pass || ((select sum(v::int) from jsonb_each_text(r->'facets'->'stage') e(k, v)) = 2);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"sources":["ZZSLT-B"]}')));
    t_name := t_name || text 'B3 Slot count follows the other filters (Source B → none 1, no selected)'; t_det := t_det || left((r->'facets'->'slot')::text, 200);
    t_pass := t_pass || ((r->'facets'->'slot'->>'none')::int = 1 and not (r->'facets'->'slot') ? 'selected');

    -- C. bad input and access
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', '{"slots":["booked"]}'));
    t_name := t_name || text 'C1 an unknown slot value is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: slots');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', '{"slots":"selected"}'));
    t_name := t_name || text 'C2 slots must be a list'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_VALUE: slots');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"slots":["  "]}')));
    t_name := t_name || text 'C3 a blank value is dropped (no filter)'; t_det := t_det || left(r::text, 120); t_pass := t_pass || ((r->>'total')::int = 6);
    r := pg_temp.call_as(nobody, pg_temp.rpc('vsat_grid_list', '{"slots":["selected"]}'));
    t_name := t_name || text 'C4 a user with no VSAT role is still refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', '{"slot":["selected"]}'));
    t_name := t_name || text 'C5 unknown keys still refused (slot ≠ slots)'; t_det := t_det || r::text; t_pass := t_pass || (r ? 'message' and r->>'message' <> '');

    -- D. Export CSV
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_export', pg_temp.q('{"slots":["none"],"purpose":"csv","columns":["registered_name"]}')));
    t_name := t_name || text 'D1 Export CSV follows the Slot filter'; t_det := t_det || left(r::text, 200);
    t_pass := t_pass || ((r->>'total')::int = 2 and pg_temp.ids(r) = 'ZZSLT2,ZZSLT6');

    -- E. rollback and re-apply
    execute rb; without0274 := pg_temp.fp();
    t_name := t_name || text 'E1 rollback takes every 0274 piece out'; t_det := t_det || without0274;
    t_pass := t_pass || (position('0274' in pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure)) = 0
                         and position('/* 0266 */' in pg_get_functiondef('public.vsat__grid(jsonb, integer, boolean, boolean)'::regprocedure)) > 0);
    r := pg_temp.call_as(adm, pg_temp.rpc('vsat_grid_list', pg_temp.q('{"slots":["selected"]}')));
    t_name := t_name || text 'E2 …so "slots" is refused again (as before 0274)'; t_det := t_det || r::text; t_pass := t_pass || (r ? 'message');
    execute rb;
    t_name := t_name || text 'E3 rollback twice changes nothing'; t_det := t_det || pg_temp.fp(); t_pass := t_pass || (pg_temp.fp() = without0274);
    execute mig;
    t_name := t_name || text 'E4 0274 again → same function and grants as before the rollback'; t_det := t_det || pg_temp.fp(); t_pass := t_pass || (pg_temp.fp() = with0274);
    execute mig;
    t_name := t_name || text 'E5 0274 twice changes nothing'; t_det := t_det || pg_temp.fp(); t_pass := t_pass || (pg_temp.fp() = with0274);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $tst$;

select test, coalesce(pass, false) as pass, left(detail, 220) as detail from pg_temp.run_vsat_0274_tests();
