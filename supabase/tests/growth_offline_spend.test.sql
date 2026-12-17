-- Growth → School Connect → Spend, and Online / Offline spend · tests for migration 0255 — STAGING ONLY
--
-- How to run: apply 0255 on staging, then paste this whole file into the staging SQL editor or run it through the
-- Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST notes), dated 2017 so real rows never mix in.
-- It refuses to run unless app_flags.environment = 'staging'.
-- Spend amounts are checked as a difference from a baseline (Consultants spend has no date and is always added).
-- "Wrote nothing" is checked as no change from the row count taken at the start: staging may already hold entries
-- (deleted ones stay in the table), so the table is not expected to be empty (owner approved, 17 Dec 2026).
--
-- Fake entries (saved through the RPC as an admin):
--   E1 School Connect  2017-03-10 .. 03-12  ₹30,000   (₹10,000 a day)
--   E2 Education Fair  2017-03-15 (one day) ₹1,000
--   E3 School Connect  2017-03-25 .. 04-03  ₹10,000   (10 days: 7 in March, 3 in April)
--   E4 Education Fair  2017-03-20 .. 03-22  ₹100      (₹33.333… a day → 33.33 for one day)
--   E5 School Connect  2017-03-05           ₹5,000    then deleted (Trash) → never counted
--   March: school_connect 30,000 + 7,000 = 37,000 · education_fair 1,000 + 100 = 1,100 → offline +38,100

create or replace function pg_temp.os_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.os_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.os_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

-- the private helper's answer for a window as { channel: amount }
create or replace function pg_temp.os_by(p_from date, p_to date)
returns jsonb language sql as $$
  select coalesce(jsonb_object_agg(s.channel, s.amount), '{}'::jsonb) from public.growth__offline_spend(p_from, p_to) s
$$;

create or replace function pg_temp.run_offline_spend_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; usr uuid; r jsonb; q jsonb; r0 jsonb; s text; ok boolean; n bigint; n2 bigint; n0 bigint;
  e1 uuid; e2 uuid; e3 uuid; e4 uuid; e5 uuid; fn text;
  mar jsonb := '{"from":"2017-03-01","to":"2017-03-31"}'::jsonb;
  good jsonb := '{"channel":"school_connect","date_from":"2017-03-10","date_to":"2017-03-12","amount":30000,"note":"ZZTEST E1"}'::jsonb;
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    adm := pg_temp.os_user('zztest-os-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.os_user('zztest-os-user@example.invalid');
    select count(*) into n0 from public.growth_offline_spend;   -- rows already there (live or deleted) before any request

    -- ════ A. security ════
    foreach fn in array array['growth_offline_spend_list', 'growth_offline_spend_save', 'growth_offline_spend_delete'] loop
      r := pg_temp.os_call(null, pg_temp.os_rpc(fn, case when fn = 'growth_offline_spend_save' then good
                                                       when fn = 'growth_offline_spend_delete' then jsonb_build_object('id', gen_random_uuid())
                                                       else '{}'::jsonb end), true);
      tn := tn || ('A anon cannot call ' || fn || ' (42501)'); td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
      r := pg_temp.os_call(usr, pg_temp.os_rpc(fn, case when fn = 'growth_offline_spend_save' then good
                                                    when fn = 'growth_offline_spend_delete' then jsonb_build_object('id', gen_random_uuid())
                                                    else '{}'::jsonb end));
      tn := tn || ('A a signed-in non-admin gets FORBIDDEN from ' || fn); td := td || r::text; tp := tp || (r->>'message' = 'FORBIDDEN');
    end loop;
    select count(*) into n from public.growth_offline_spend;
    tn := tn || text 'A the refused saves wrote nothing'; td := td || format('%s rows, %s before', n, n0); tp := tp || (n = n0);
    r := pg_temp.os_call(adm, 'select to_jsonb(count(*)) from public.growth_offline_spend');
    tn := tn || text 'A the table cannot be read from the browser, even by an admin (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.os_call(adm, 'insert into public.growth_offline_spend (channel, date_from, date_to, amount) values (''school_connect'', ''2017-03-01'', ''2017-03-01'', 1) returning to_jsonb(id)');
    tn := tn || text 'A the table cannot be written from the browser, even by an admin (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.os_call(adm, 'select to_jsonb(count(*)) from public.growth__offline_spend(date ''2017-03-01'', date ''2017-03-31'')');
    tn := tn || text 'A the private helper is not callable, even by an admin (42501)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    ok := (select relrowsecurity from pg_class where oid = 'public.growth_offline_spend'::regclass)
      and not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'growth_offline_spend');
    tn := tn || text 'A RLS on, no policies'; td := td || ok::text; tp := tp || ok;
    select count(*) into n from pg_proc p
     where p.oid in ('public.growth_offline_spend_list(jsonb)'::regprocedure, 'public.growth_offline_spend_save(jsonb)'::regprocedure,
                     'public.growth_offline_spend_delete(jsonb)'::regprocedure, 'public.growth__offline_spend(date, date)'::regprocedure,
                     'public.growth_season_spend(jsonb)'::regprocedure)
       and p.prosecdef and p.proconfig = array['search_path=""'];
    tn := tn || text 'A the five functions: SECURITY DEFINER, search_path empty'; td := td || n::text; tp := tp || (n = 5);
    ok := has_function_privilege('authenticated', 'public.growth_offline_spend_list(jsonb)', 'execute')
      and has_function_privilege('authenticated', 'public.growth_offline_spend_save(jsonb)', 'execute')
      and has_function_privilege('authenticated', 'public.growth_offline_spend_delete(jsonb)', 'execute')
      and has_function_privilege('authenticated', 'public.growth_season_spend(jsonb)', 'execute')
      and not has_function_privilege('anon', 'public.growth_offline_spend_save(jsonb)', 'execute')
      and not has_function_privilege('authenticated', 'public.growth__offline_spend(date, date)', 'execute')
      and not has_table_privilege('authenticated', 'public.growth_offline_spend', 'select')
      and not has_table_privilege('anon', 'public.growth_offline_spend', 'select')
      and not exists (select 1 from information_schema.routine_privileges
                       where routine_schema = 'public' and routine_name like '%offline_spend%' and grantee = 'PUBLIC');
    tn := tn || text 'A grants: the RPCs for authenticated only, the helper and the table for no browser role, nothing for PUBLIC'; td := td || ok::text; tp := tp || ok;
    ok := exists (select 1 from pg_trigger where tgrelid = 'public.growth_offline_spend'::regclass and tgname = 'trg_audit_growth_offline_spend' and not tgisinternal);
    tn := tn || text 'A the audit trigger is attached'; td := td || ok::text; tp := tp || ok;

    -- ════ B. bad requests are refused with a clean code, nothing is written ════
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"evil":1}'));
    tn := tn || text 'B an unknown key is refused'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: evil');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || jsonb_build_object('created_by', usr)));
    tn := tn || text 'B created_by sent by the browser is refused, not used'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: created_by');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"deleted_at":"2017-01-01"}'));
    tn := tn || text 'B deleted_at sent by the browser is refused'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: deleted_at');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good - 'channel'));
    tn := tn || text 'B no channel → REQUIRED: channel'; td := td || r::text; tp := tp || (r->>'message' = 'REQUIRED: channel');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"channel":"ads"}'));
    tn := tn || text 'B a channel other than School Connect / Education Fair → BAD_VALUE: channel'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: channel');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"channel":["school_connect"]}'));
    tn := tn || text 'B a channel that is not text → BAD_VALUE: channel'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: channel');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good - 'date_from'));
    tn := tn || text 'B no From date → REQUIRED: date_from'; td := td || r::text; tp := tp || (r->>'message' = 'REQUIRED: date_from');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"date_from":"2017-02-30"}'));
    tn := tn || text 'B an impossible date → BAD_VALUE: date_from'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: date_from');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"date_to":"2017-03-09"}'));
    tn := tn || text 'B To before From → BAD_VALUE: date_to'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: date_to');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"date_from":"2016-01-01","date_to":"2017-03-12"}'));
    tn := tn || text 'B a period longer than 366 days → BAD_VALUE: date_to'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: date_to');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good - 'amount'));
    tn := tn || text 'B no amount → REQUIRED: amount'; td := td || r::text; tp := tp || (r->>'message' = 'REQUIRED: amount');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"amount":-1}'));
    tn := tn || text 'B a negative amount → BAD_VALUE: amount'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: amount');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"amount":1000000001}'));
    tn := tn || text 'B an amount over ₹100 crore → BAD_VALUE: amount'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: amount');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"amount":"NaN"}'));
    tn := tn || text 'B NaN as an amount → BAD_VALUE: amount'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: amount');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"amount":"abc"}'));
    tn := tn || text 'B text as an amount → BAD_VALUE: amount'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: amount');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || jsonb_build_object('note', repeat('x', 301))));
    tn := tn || text 'B a note over 300 characters → BAD_VALUE: note'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: note');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || '{"id":"not-a-uuid"}'));
    tn := tn || text 'B an id that is not a uuid → BAD_VALUE: id'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_VALUE: id');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || jsonb_build_object('id', gen_random_uuid())));
    tn := tn || text 'B changing an entry that does not exist → NOT_FOUND'; td := td || r::text; tp := tp || (r->>'message' = 'NOT_FOUND');
    r := pg_temp.os_call(adm, 'select public.growth_offline_spend_save(null::jsonb)');
    tn := tn || text 'B a null request → BAD_REQUEST'; td := td || r::text; tp := tp || (r->>'message' = 'BAD_REQUEST');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_delete', '{}'));
    tn := tn || text 'B delete with no id → REQUIRED: id'; td := td || r::text; tp := tp || (r->>'message' = 'REQUIRED: id');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_list', '{"from":"2017-03-01"}'));
    tn := tn || text 'B list takes no keys'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: from');
    select count(*) into n from public.growth_offline_spend;
    tn := tn || text 'B none of the refused requests wrote a row'; td := td || format('%s rows, %s before', n, n0); tp := tp || (n = n0);

    -- ════ baseline ════
    r0 := pg_temp.os_call(adm, pg_temp.os_rpc('growth_season_spend', mar));
    tn := tn || text 'C with no entry: manual 0 / 0, spend = online + offline';
    td := td || (r0 - 'by_channel')::text;
    tp := tp || ((r0->'manual'->>'school_connect')::numeric = 0 and (r0->'manual'->>'education_fair')::numeric = 0
                 and (r0->>'spend')::numeric = (r0->'by_mode'->>'online')::numeric + (r0->'by_mode'->>'offline')::numeric);

    -- ════ D. add, list, change, delete ════
    n2 := (select count(*) from public.audit_log where table_name = 'growth_offline_spend');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good));
    e1 := (r->>'id')::uuid;
    tn := tn || text 'D an admin adds E1 and gets its id back'; td := td || r::text; tp := tp || (e1 is not null);
    e2 := (pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', '{"channel":"education_fair","date_from":"15-03-2017","amount":"1,000","note":"  ZZTEST E2  "}'))->>'id')::uuid;
    e3 := (pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', '{"channel":"school_connect","date_from":"2017-03-25","date_to":"2017-04-03","amount":10000}'))->>'id')::uuid;
    e4 := (pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', '{"channel":"education_fair","date_from":"2017-03-20","date_to":"2017-03-22","amount":100}'))->>'id')::uuid;
    e5 := (pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', '{"channel":"school_connect","date_from":"2017-03-05","amount":5000,"note":"x''); drop table public.growth_offline_spend; --"}'))->>'id')::uuid;
    tn := tn || text 'D four more entries saved (E2 in DD-MM-YYYY with "1,000"; E5 with SQL text in the note)';
    td := td || concat_ws(',', e2, e3, e4, e5); tp := tp || (e2 is not null and e3 is not null and e4 is not null and e5 is not null
                                                          and to_regclass('public.growth_offline_spend') is not null);
    select count(*) into n from public.growth_offline_spend
     where id = e2 and date_from = '2017-03-15' and date_to = '2017-03-15' and amount = 1000 and note = 'ZZTEST E2';
    tn := tn || text 'D one day: To = From; amount and note cleaned (1,000 → 1000, spaces trimmed)'; td := td || n::text; tp := tp || (n = 1);
    select count(*) into n from public.growth_offline_spend where created_by = adm and updated_by = adm;
    tn := tn || text 'D created_by / updated_by = the signed-in admin (from the login, never the request)'; td := td || n::text; tp := tp || (n = 5);
    n := (select count(*) from public.audit_log where table_name = 'growth_offline_spend') - n2;
    tn := tn || text 'D every save is in the audit log'; td := td || n::text; tp := tp || (n = 5);

    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_delete', jsonb_build_object('id', e5)));
    tn := tn || text 'D an admin deletes E5'; td := td || r::text; tp := tp || ((r->>'deleted')::int = 1);
    select count(*) into n from public.growth_offline_spend where id = e5 and deleted_at is not null and deleted_by = adm;
    tn := tn || text 'D a delete is soft: the row stays, marked deleted, by whom'; td := td || n::text; tp := tp || (n = 1);
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_delete', jsonb_build_object('id', e5)));
    tn := tn || text 'D deleting it again → NOT_FOUND'; td := td || r::text; tp := tp || (r->>'message' = 'NOT_FOUND');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || jsonb_build_object('id', e5)));
    tn := tn || text 'D a deleted entry cannot be changed → NOT_FOUND'; td := td || r::text; tp := tp || (r->>'message' = 'NOT_FOUND');

    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_list', '{}'));
    s := (select string_agg(e->>'id', ',' order by ord) from jsonb_array_elements(r->'rows') with ordinality x(e, ord)
           where (e->>'id')::uuid in (e1, e2, e3, e4, e5));
    tn := tn || text 'D list: live entries only (E5 gone), newest From date first'; td := td || coalesce(s, r::text);
    tp := tp || (s = concat_ws(',', e3, e4, e2, e1));
    ok := (select bool_and(e ?& array['id', 'channel', 'date_from', 'date_to', 'amount', 'note', 'updated_at']
                           and not e ? 'created_by' and not e ? 'deleted_at') from jsonb_array_elements(r->'rows') e);
    tn := tn || text 'D list rows carry only the fields the page needs (no user ids)'; td := td || ok::text; tp := tp || coalesce(ok, false);

    -- ════ E. the day split ════
    s := (select format('%s/%s', o->>'school_connect', o->>'education_fair') from pg_temp.os_by('2017-03-11', '2017-03-22') o);
    tn := tn || text 'E 11–22 Mar: E1 2 of 3 days (20,000) · E2 1,000 + E4 100'; td := td || s; tp := tp || (s = '20000.00/1100.00');
    s := (select format('%s/%s', o->>'school_connect', o->>'education_fair') from pg_temp.os_by('2017-03-01', '2017-03-31') o);
    tn := tn || text 'E March: E1 30,000 + E3 7 of 10 days 7,000 · E2 1,000 + E4 100; deleted E5 not counted'; td := td || s; tp := tp || (s = '37000.00/1100.00');
    s := (select format('%s/%s', o->>'school_connect', o->>'education_fair') from pg_temp.os_by('2017-04-01', '2017-04-30') o);
    tn := tn || text 'E April: E3 3 of 10 days = 3,000'; td := td || s; tp := tp || (s = '3000.00/0');
    s := (select format('%s/%s', o->>'school_connect', o->>'education_fair') from pg_temp.os_by('2017-03-21', '2017-03-21') o);
    tn := tn || text 'E one day inside a 3-day ₹100 entry → 33.33 (rounded to the paisa)'; td := td || s; tp := tp || (s = '0/33.33');
    s := (select format('%s/%s', o->>'school_connect', o->>'education_fair') from pg_temp.os_by('2017-03-12', '2017-03-12') o);
    tn := tn || text 'E the last day of an entry counts (E1 on 03-12 = 10,000)'; td := td || s; tp := tp || (s = '10000.00/0');
    s := (select format('%s/%s', o->>'school_connect', o->>'education_fair') from pg_temp.os_by('2017-06-01', '2017-06-30') o);
    tn := tn || text 'E a window with no entry → 0 / 0, both channels still listed'; td := td || s; tp := tp || (s = '0/0');

    -- ════ F. the Season Dashboard spend ════
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_season_spend', mar));
    s := format('%s/%s/%s', (r->>'spend')::numeric - (r0->>'spend')::numeric,
                (r->'by_mode'->>'online')::numeric - (r0->'by_mode'->>'online')::numeric,
                (r->'by_mode'->>'offline')::numeric - (r0->'by_mode'->>'offline')::numeric);
    tn := tn || text 'F March: spend +38,100, all of it Offline'; td := td || s;
    tp := tp || ((r->>'spend')::numeric - (r0->>'spend')::numeric = 38100
                 and (r->'by_mode'->>'online')::numeric = (r0->'by_mode'->>'online')::numeric
                 and (r->'by_mode'->>'offline')::numeric - (r0->'by_mode'->>'offline')::numeric = 38100);
    tn := tn || text 'F manual = school_connect 37,000 · education_fair 1,100'; td := td || (r->'manual')::text;
    tp := tp || ((r->'manual'->>'school_connect')::numeric = 37000 and (r->'manual'->>'education_fair')::numeric = 1100
                 and (select count(*) from jsonb_object_keys(r->'manual')) = 2);
    ok := (r->>'spend')::numeric = (r->'by_mode'->>'online')::numeric + (r->'by_mode'->>'offline')::numeric
      and (r->>'spend')::numeric = (select sum(v::numeric) from jsonb_each_text(r->'by_channel') e(k, v))
                                 + (select sum(v::numeric) from jsonb_each_text(r->'manual') e(k, v))
      and (r->'by_mode'->>'online')::numeric = coalesce((r->'by_channel'->>'ads')::numeric, 0) + coalesce((r->'by_channel'->>'influencers')::numeric, 0)
                                             + coalesce((r->'by_channel'->>'telegram')::numeric, 0) + coalesce((r->'by_channel'->>'vedantu')::numeric, 0)
      and (r->'by_mode'->>'offline')::numeric = coalesce((r->'by_channel'->>'consultants')::numeric, 0) + 38100;
    tn := tn || text 'F spend = online + offline = by_channel + manual; online = ads+influencers+telegram+vedantu; offline = consultants+manual';
    td := td || (r - 'from' - 'to' - 'locked' - 'campaign')::text; tp := tp || ok;
    s := (select string_agg(k, ',' order by k) from jsonb_object_keys(r->'by_channel') k);
    tn := tn || text 'F by_channel still has exactly the 5 channels of 0225 (old readers unchanged)'; td := td || s;
    tp := tp || (s = 'ads,consultants,influencers,telegram,vedantu' and r->'by_channel' = r0->'by_channel');
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_season_spend', mar || '{"manual":{"school_connect":1}}'));
    tn := tn || text 'F a manual spend sent by the browser is refused, not used'; td := td || r::text; tp := tp || (r->>'message' = 'UNKNOWN_KEY: manual');

    -- ════ G. a change moves the numbers ════
    r := pg_temp.os_call(adm, pg_temp.os_rpc('growth_offline_spend_save', good || jsonb_build_object('id', e1, 'channel', 'education_fair', 'amount', 3000)));
    s := (select format('%s/%s', o->>'school_connect', o->>'education_fair') from pg_temp.os_by('2017-03-01', '2017-03-31') o);
    tn := tn || text 'G E1 changed to Education Fair ₹3,000: March 7,000 / 4,100'; td := td || (s || ' ' || r::text); tp := tp || (s = '7000.00/4100.00');
    select count(*) into n from public.growth_offline_spend where id = e1 and created_by = adm and updated_at >= created_at;
    tn := tn || text 'G a change keeps the row (same id, same creator)'; td := td || n::text; tp := tp || (n = 1);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_offline_spend_tests();
