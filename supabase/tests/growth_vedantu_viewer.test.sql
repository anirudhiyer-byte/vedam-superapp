-- Growth → Vedantu viewer · tests for migration 0264 (STAGING ONLY)
--
-- How to run: apply 0264 on staging first, then paste this whole file into the staging SQL editor
-- or run it through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything is created inside a block that is rolled back at the end (ZDONE): nothing stays.
-- Fake data only (@example.invalid, ZZTEST names). It refuses to run unless app_flags.environment = 'staging'.
--
-- Fixture: a Vedantu viewer, an admin, a Growth member and a plain signed-in user (no role); two ZZTEST Vedantu rows
-- (one live with a secret note and a custom column value, one in the trash) and one custom column.

create or replace function pg_temp.vv_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- runs p_sql as a browser would (role authenticated with p_uid, or anon); returns the result or {sqlstate, message}
create or replace function pg_temp.vv_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.run_vv_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  viewer uuid; adm uuid; grow uuid; plain uuid; burst uuid; r jsonb; r2 jsonb; live_id uuid; trash_id uuid;
  fn record; bad text := ''; n_fn int := 0; i int; n int;
  keys_row constant text := 'actual_views,campaign,channel,cpa,enrollments,enrollments_all,expected_views,id,leads,leads_all,live_date,live_link,payments,payments_all,utm_link,video_spend';
  q constant text := 'select public.growth_vd_viewer_list(''{}''::jsonb)';
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;

    viewer := pg_temp.vv_user('zztest-vv-viewer@example.invalid');
    adm    := pg_temp.vv_user('zztest-vv-admin@example.invalid');
    grow   := pg_temp.vv_user('zztest-vv-growth@example.invalid');
    plain  := pg_temp.vv_user('zztest-vv-plain@example.invalid');
    burst  := pg_temp.vv_user('zztest-vv-burst@example.invalid');
    insert into public.user_roles (user_id, role) values (viewer, 'vedantu_viewer'), (burst, 'vedantu_viewer'), (adm, 'admin'), (grow, 'growth');

    insert into public.growth_vd_rows (channel, live_link, utm_link, live_date, expected_views, actual_views, video_spend, cpa, notes, extra)
      values ('ZZTEST VV Channel', 'https://example.invalid/v1', 'https://example.invalid/?utm_source=zztestvv1', '2095-01-10',
              1000, 1200, 5000, 100, 'ZZSECRET internal note', '{"x_zzvv_secret":"ZZSECRET custom value"}'::jsonb)
      returning id into live_id;
    insert into public.growth_vd_rows (channel, utm_link, live_date, deleted_at)
      values ('ZZTEST VV Trashed', 'https://example.invalid/?utm_source=zztestvv2', '2095-01-11', now())
      returning id into trash_id;
    insert into public.growth_vd_columns (col_key, label, col_type, is_standard, display_order)
      values ('x_zzvv_secret', 'ZZ Secret', 'text', false, 99);

    -- ════ A. who may call it ════
    r := pg_temp.vv_call(null, q, true);
    t_name := t_name || text 'A anon cannot call growth_vd_viewer_list'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.vv_call(plain, q);
    t_name := t_name || text 'A a signed-in user without the role is FORBIDDEN'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.vv_call(grow, q);
    t_name := t_name || text 'A a Growth member (not Vedantu, not admin) is FORBIDDEN'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.vv_call(viewer, q);
    t_name := t_name || text 'A the Vedantu viewer gets rows and columns'; t_det := t_det || left(r::text, 200);
    t_pass := t_pass || (jsonb_typeof(r->'rows') = 'array' and jsonb_typeof(r->'columns') = 'array' and jsonb_array_length(r->'rows') >= 1);
    r2 := pg_temp.vv_call(adm, q);
    t_name := t_name || text 'A an admin gets the same answer (preview of what Vedantu sees)'; t_det := t_det || left(r2::text, 120);
    t_pass := t_pass || (r2 = r);

    r := pg_temp.vv_call(viewer, 'select jsonb_build_object(''v'', public.is_vedantu_viewer(), ''a'', public.is_admin(), ''g'', public.is_growth())');
    t_name := t_name || text 'A the viewer is a Vedantu viewer and NOT admin, NOT growth'; t_det := t_det || r::text;
    t_pass := t_pass || (r = '{"a": false, "g": false, "v": true}'::jsonb);
    r := pg_temp.vv_call(plain, 'select to_jsonb(public.is_vedantu_viewer())');
    t_name := t_name || text 'A a user without the role is not a Vedantu viewer'; t_det := t_det || r::text; t_pass := t_pass || (r = 'false'::jsonb);

    -- ════ B. every other Growth function refuses the viewer (writes, the drill, other pages) ════
    for fn in
      select p.proname, p.oid, pg_get_function_identity_arguments(p.oid) args
        from pg_proc p
       where p.pronamespace = 'public'::regnamespace and p.proname like 'growth\_%' and p.proname not like 'growth\_\_%'
         and p.proname <> 'growth_vd_viewer_list' and has_function_privilege('authenticated', p.oid, 'execute')
       order by p.proname
    loop
      n_fn := n_fn + 1;
      r := pg_temp.vv_call(viewer, case when fn.args = '' then format('select to_jsonb(x) from public.%I() x', fn.proname)
                                       else format('select to_jsonb(x) from public.%I(''{}''::jsonb) x', fn.proname) end);
      if r->>'sqlstate' is distinct from '42501' then bad := bad || format('%s → %s; ', fn.proname, left(r::text, 80)); end if;
    end loop;
    t_name := t_name || text 'B every other browser-callable growth_* function answers 42501 to the viewer';
    t_det := t_det || format('%s functions checked; %s', n_fn, coalesce(nullif(bad, ''), 'all refused'));
    t_pass := t_pass || (bad = '' and n_fn >= 50);
    r := pg_temp.vv_call(viewer, 'select to_jsonb(count(*)) from public.growth_vd_rows');
    t_name := t_name || text 'B the viewer cannot read the Vedantu table directly'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');
    r := pg_temp.vv_call(viewer, 'select to_jsonb(count(*)) from public.growth_vd_view_log');
    t_name := t_name || text 'B the viewer cannot read the view log'; t_det := t_det || r::text; t_pass := t_pass || (r->>'sqlstate' = '42501');

    -- ════ C. only the allow-listed fields ════
    r := pg_temp.vv_call(viewer, q);
    t_name := t_name || text 'C every row has exactly the 16 allowed fields (no notes, extra, created_by, deleted_at, utm_key)';
    t_det := t_det || coalesce((select string_agg(distinct k, ',') from jsonb_array_elements(r->'rows') e, jsonb_object_keys(e) k), 'none');
    t_pass := t_pass || (select bool_and((select string_agg(k, ',' order by k) from jsonb_object_keys(e) k) = keys_row) from jsonb_array_elements(r->'rows') e);
    t_name := t_name || text 'C the secret note and the custom value appear nowhere in the answer';
    t_det := t_det || (position('ZZSECRET' in r::text) > 0)::text; t_pass := t_pass || (position('ZZSECRET' in r::text) = 0);
    t_name := t_name || text 'C trashed rows are not shown';
    t_det := t_det || (select count(*)::text from jsonb_array_elements(r->'rows') e where e->>'id' = trash_id::text);
    t_pass := t_pass || not exists (select 1 from jsonb_array_elements(r->'rows') e where e->>'id' = trash_id::text);
    t_name := t_name || text 'C columns: only key / label / type; no Notes, no custom column, no hidden column (Serial No)';
    t_det := t_det || (select string_agg(e->>'key', ',') from jsonb_array_elements(r->'columns') e);
    t_pass := t_pass || ((select bool_and((select string_agg(k, ',' order by k) from jsonb_object_keys(e) k) = 'key,label,type') from jsonb_array_elements(r->'columns') e)
                         and not exists (select 1 from jsonb_array_elements(r->'columns') e where e->>'key' in ('notes', 'x_zzvv_secret', 'serial_no'))
                         and exists (select 1 from jsonb_array_elements(r->'columns') e where e->>'key' = 'video_spend'));
    update public.growth_vd_columns set is_hidden = true where col_key = 'expected_views' and deleted_at is null;
    r2 := pg_temp.vv_call(viewer, q);
    t_name := t_name || text 'C a column the admins hide is hidden for Vedantu too';
    t_det := t_det || (select string_agg(e->>'key', ',') from jsonb_array_elements(r2->'columns') e);
    t_pass := t_pass || not exists (select 1 from jsonb_array_elements(r2->'columns') e where e->>'key' = 'expected_views');

    -- ════ D. the same numbers as the admin Listing ════
    r2 := pg_temp.vv_call(adm, 'select public.growth_vd_list(''{"view":"active"}''::jsonb)');
    select count(*) into n
      from jsonb_array_elements(r->'rows') v
      join jsonb_array_elements(r2->'rows') a on a->>'id' = v->>'id'
     where (select bool_and(v->k = a->k) from unnest(string_to_array(keys_row, ',')) k);
    t_name := t_name || text 'D every viewer row equals the admin Listing row, field by field (counts, spend, CPA, campaign)';
    t_det := t_det || format('viewer %s rows, admin %s rows, equal %s', jsonb_array_length(r->'rows'), jsonb_array_length(r2->'rows'), n);
    t_pass := t_pass || (n = jsonb_array_length(r->'rows') and n = jsonb_array_length(r2->'rows'));
    t_name := t_name || text 'D the ZZTEST live row is there with its spend and CPA';
    t_det := t_det || coalesce((select e::text from jsonb_array_elements(r->'rows') e where e->>'id' = live_id::text), 'missing');
    t_pass := t_pass || exists (select 1 from jsonb_array_elements(r->'rows') e
                                 where e->>'id' = live_id::text and (e->>'video_spend')::numeric = 5000 and (e->>'cpa')::numeric = 100);

    -- ════ E. request checks, log and limit ════
    r := pg_temp.vv_call(viewer, 'select public.growth_vd_viewer_list(''{"view":"trash"}''::jsonb)');
    t_name := t_name || text 'E unknown keys are refused (no way to ask for the trash)'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'UNKNOWN_KEY: view');
    r := pg_temp.vv_call(viewer, 'select public.growth_vd_viewer_list(''[]''::jsonb)');
    t_name := t_name || text 'E a non-object request is refused'; t_det := t_det || r::text; t_pass := t_pass || (r->>'message' = 'BAD_REQUEST');
    r := pg_temp.vv_call(viewer, 'select public.growth_vd_viewer_list(null)');
    t_name := t_name || text 'E no request body works'; t_det := t_det || left(r::text, 80); t_pass := t_pass || (jsonb_typeof(r->'rows') = 'array');
    select count(*) into n from public.growth_vd_view_log where user_id = viewer;
    t_name := t_name || text 'E each successful call of the viewer is logged , refused ones are not (4: two reads in A and C, the hidden-column read, the empty body)';
    t_det := t_det || n::text; t_pass := t_pass || (n = 4);
    select count(*) into n from public.growth_vd_view_log where user_id in (plain, grow);
    t_name := t_name || text 'E refused callers leave no log row'; t_det := t_det || n::text; t_pass := t_pass || (n = 0);
    for i in 1..60 loop r := pg_temp.vv_call(burst, q); end loop;
    r2 := pg_temp.vv_call(burst, q);
    t_name := t_name || text 'E 60 calls a minute work, the 61st is RATE_LIMITED';
    t_det := t_det || format('60th: %s · 61st: %s', left(r::text, 40), r2::text);
    t_pass := t_pass || (jsonb_typeof(r->'rows') = 'array' and r2->>'message' = 'RATE_LIMITED');
    insert into public.growth_vd_view_log (user_id, created_at) values (viewer, now() - interval '91 days'), (viewer, now() - interval '89 days');
    n := public.growth__vd_view_log_cleanup();
    t_name := t_name || text 'E the daily cleanup deletes only log rows older than 90 days';
    t_det := t_det || format('deleted %s, left for viewer %s', n, (select count(*) from public.growth_vd_view_log where user_id = viewer));
    t_pass := t_pass || (n >= 1 and (select count(*) from public.growth_vd_view_log where user_id = viewer) = 5);

    -- ════ F. a new account is not a lead ════
    t_name := t_name || text 'F signing up (a new auth user) makes no lead row, so the Vedantu person never counts as a lead';
    t_det := t_det || (select count(*)::text from public.lead_manager where lead_id = viewer);
    t_pass := t_pass || not exists (select 1 from public.lead_manager where lead_id = viewer);

    -- ════ G. grants and fingerprint ════
    t_name := t_name || text 'G grants: anon none; authenticated runs only the list and is_vedantu_viewer; cleanup and table closed';
    t_det := t_det || text 'see test';
    t_pass := t_pass || (not has_function_privilege('anon', 'public.growth_vd_viewer_list(jsonb)', 'execute')
                     and has_function_privilege('authenticated', 'public.growth_vd_viewer_list(jsonb)', 'execute')
                     and not has_function_privilege('anon', 'public.is_vedantu_viewer()', 'execute')
                     and has_function_privilege('authenticated', 'public.is_vedantu_viewer()', 'execute')
                     and not has_function_privilege('authenticated', 'public.growth__vd_view_log_cleanup()', 'execute')
                     and not has_table_privilege('authenticated', 'public.growth_vd_view_log', 'select')
                     and not has_table_privilege('anon', 'public.growth_vd_view_log', 'select')
                     and (select relrowsecurity from pg_class where oid = 'public.growth_vd_view_log'::regclass));
    t_name := t_name || text 'G the 3 new functions are SECURITY DEFINER with search_path empty';
    t_det := t_det || text 'see test';
    t_pass := t_pass || ((select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace
                           and p.proname in ('growth_vd_viewer_list', 'is_vedantu_viewer', 'growth__vd_view_log_cleanup')
                           and p.prosecdef and p.proconfig @> array['search_path=""']) = 3);
    t_name := t_name || text 'G growth_vd_viewer_list prosrc md5 = 0264 file';
    t_det := t_det || (select md5(p.prosrc) from pg_proc p where p.oid = 'public.growth_vd_viewer_list(jsonb)'::regprocedure);
    t_pass := t_pass || ((select md5(p.prosrc) from pg_proc p where p.oid = 'public.growth_vd_viewer_list(jsonb)'::regprocedure) = '95796fa41c6aa5195623530ff24cd9e7');

    raise exception 'ZDONE';
  exception when others then
    if sqlerrm <> 'ZDONE' then
      t_name := t_name || text 'Z the test itself crashed'; t_pass := t_pass || false; t_det := t_det || (sqlstate || ' ' || sqlerrm);
    end if;
  end;
  return query select u.n, u.p, u.d from unnest(t_name, t_pass, t_det) u(n, p, d);
end $$;

select * from pg_temp.run_vv_tests();
