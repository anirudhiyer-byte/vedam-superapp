-- Growth → School Connect · "schoolconnect" = "school connect" (migration 0197) · STAGING ONLY
--
-- How to run: apply 0197 on staging, then paste this whole file into the staging SQL editor (or the Supabase MCP) in ONE call.
-- Returns one row per test: test | pass | detail. Everything is rolled back at the end (ZDONE).
-- Fake data only (ZZTEST names, zzal* schools, ZZAL campaigns in 2092). Refuses to run unless app_flags.environment = 'staging'.
-- growth_schoolconnect.test.sql (0146) must still pass as well.

create or replace function pg_temp.gal_signup(p_tag text, p_primary text, p_signup timestamptz, p_lead boolean default false)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid(); v_email text := 'zztest-al-' || p_tag || '@example.invalid';
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (u, v_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name, utm_primary, utm_source, utm_medium, utm_campaign, created_at)
  values (u, v_email, 'ZZTEST ' || p_tag, p_primary, split_part(p_primary, '/', 1),
          nullif(split_part(p_primary, '/', 2), ''), nullif(split_part(p_primary, '/', 3), ''), p_signup)
  on conflict (id) do update set email = excluded.email, utm_primary = excluded.utm_primary, utm_source = excluded.utm_source,
    utm_medium = excluded.utm_medium, utm_campaign = excluded.utm_campaign, created_at = excluded.created_at;
  if p_lead then
    insert into public.lead_manager (lead_id, registered_name, registered_email, created_at, user_registration_date)
    values (u, 'ZZTEST AL ' || p_tag, v_email, p_signup, p_signup) on conflict (lead_id) do nothing;
  end if;
  return u;
end $$;

create or replace function pg_temp.gal_call(p_uid uuid, p_sql text, p_anon boolean default false)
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

create or replace function pg_temp.gal_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

create or replace function pg_temp.gal_row(p_res jsonb, p_id uuid)
returns jsonb language sql as $$ select x from jsonb_array_elements(p_res->'rows') x where x->>'id' = p_id::text $$;

create or replace function pg_temp.run_gal_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; usr uuid; r jsonb; x jsonb; s text; n int; c1 uuid; c2 uuid;
  rNo uuid; rSp uuid; rOther uuid; rId uuid;
  l_nospace text := 'https://one.invalid/apply?utm_source=schoolconnect&utm_medium=zzal-school-a&utm_campaign=zzal-bdm';
  l_space   text := 'https://one.invalid/apply?utm_source=school%20connect&utm_medium=zzal-school-a&utm_campaign=zzal-bdm';
  l_camel   text := 'https://one.invalid/apply?utm_source=SchoolConnect&utm_medium=zzal-school-b&utm_campaign=zzal-bdm';
  pub text[] := array['growth_sc_list','growth_sc_save','growth_sc_bulk_update','growth_sc_trash','growth_sc_purge',
                      'growth_sc_import','growth_sc_col_add','growth_sc_col_update','growth_sc_col_unhide_all',
                      'growth_sc_col_order','growth_sc_col_remove','growth_sc_perf_drill'];
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where app_flags.key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    adm := pg_temp.gal_signup('admin', 'direct', now());
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.gal_signup('user', 'direct', now());
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZAL Mar', '2092-03-01', '2092-03-31') returning id into c1;
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZAL Apr', '2092-04-01', '2092-04-30') returning id into c2;

    -- ════ A. security unchanged ════
    r := pg_temp.gal_call(null, pg_temp.gal_rpc('growth_sc_list', '{}'), true);
    tn := tn || text 'A anon still cannot call growth_sc_list'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.gal_call(usr, pg_temp.gal_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object('channel', 'ZZTEST hack', 'utm_link', l_nospace, 'live_date', '2092-03-05'))));
    tn := tn || text 'A a non-admin still gets FORBIDDEN'; td := td || r::text; tp := tp || (r->>'message' = 'FORBIDDEN');
    select count(*) into n from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = any (pub)
       and p.prosecdef and p.proconfig = array['search_path=""']
       and has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
       and not has_function_privilege('public', p.oid, 'execute');
    tn := tn || text 'A all 12 public RPCs keep SECURITY DEFINER, empty search_path, authenticated only'; td := td || n::text; tp := tp || (n = 12);
    select count(*) into n from pg_proc p where p.pronamespace = 'public'::regnamespace
       and p.proname in ('growth__sc_key_trg', 'growth__sc_utm_owner', 'growth__sc_save', 'growth__sc_signups')
       and p.proconfig = array['search_path=""']
       and not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
       and not has_function_privilege('public', p.oid, 'execute');
    tn := tn || text 'A the 4 changed private helpers keep empty search_path and no browser access'; td := td || n::text; tp := tp || (n = 4);
    r := pg_temp.gal_call(adm, 'select to_jsonb(count(*)) from public.growth__sc_signups(array[''school connect/zzal-school-a/zzal-bdm''])');
    tn := tn || text 'A growth__sc_signups is still not callable from the browser, even by an admin'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');

    -- ════ B. shared functions are NOT changed ════
    tn := tn || text 'B vsat__norm_utm still keeps "schoolconnect" as it is (other modules unchanged)';
    td := td || coalesce(public.vsat__norm_utm('SchoolConnect/A/B'), 'null'); tp := tp || (public.vsat__norm_utm('SchoolConnect/A/B') = 'schoolconnect/a/b');
    tn := tn || text 'B growth__utm_key still keeps "schoolconnect" as it is';
    td := td || coalesce(public.growth__utm_key(l_nospace), 'null'); tp := tp || (public.growth__utm_key(l_nospace) = 'schoolconnect/zzal-school-a/zzal-bdm');

    -- ════ C. stored key ════
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object('channel', 'ZZTEST No space', 'utm_link', l_nospace, 'live_date', '2092-03-05'))));
    rNo := (r->>'id')::uuid;
    select utm_key into s from public.growth_sc_rows where id = rNo;
    tn := tn || text 'C a row typed "schoolconnect" stores the key as "school connect/…"'; td := td || coalesce(s, r::text);
    tp := tp || (s = 'school connect/zzal-school-a/zzal-bdm');
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object('channel', 'ZZTEST Camel', 'utm_link', l_camel, 'live_date', '2092-03-06'))));
    rSp := (r->>'id')::uuid;
    select utm_key into s from public.growth_sc_rows where id = rSp;
    tn := tn || text 'C "SchoolConnect" (any case) is read the same way'; td := td || coalesce(s, r::text);
    tp := tp || (s = 'school connect/zzal-school-b/zzal-bdm');
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object('channel', 'ZZTEST Other',
           'utm_link', 'https://x.invalid/?utm_source=schoolconnectx&utm_medium=zzal-m&utm_campaign=zzal-c', 'live_date', '2092-03-07'))));
    rOther := (r->>'id')::uuid;
    select utm_key into s from public.growth_sc_rows where id = rOther;
    tn := tn || text 'C a different source that only starts with the same letters is not changed'; td := td || coalesce(s, r::text);
    tp := tp || (s = 'schoolconnectx/zzal-m/zzal-c');
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object('channel', 'ZZTEST Source only',
           'utm_link', 'https://x.invalid/?utm_source=schoolconnect', 'live_date', '2092-03-08'))));
    select utm_key into s from public.growth_sc_rows where id = (r->>'id')::uuid;
    tn := tn || text 'C a link with only utm_source=schoolconnect becomes "school connect"'; td := td || coalesce(s, r::text);
    tp := tp || (s = 'school connect');
    select count(*) into n from public.growth_sc_rows where utm_key ~ '^schoolconnect(/|$)';
    tn := tn || text 'C no row keeps a key that starts with "schoolconnect"'; td := td || n::text; tp := tp || (n = 0);

    -- ════ D. duplicate check sees both spellings ════
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object('channel', 'ZZTEST Space', 'utm_link', l_space, 'live_date', '2092-03-20'))));
    tn := tn || text 'D the same UTM with a space, in the same VSAT, is a duplicate'; td := td || r::text; tp := tp || (r->>'message' = 'DUPLICATE_UTM');
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object('channel', 'ZZTEST Space Apr', 'utm_link', l_space, 'live_date', '2092-04-03'))));
    tn := tn || text 'D the same UTM with a space in another VSAT is allowed (as before)'; td := td || r::text; tp := tp || (r->>'id' is not null);
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object('id', rNo, 'channel', 'ZZTEST No space', 'utm_link', l_nospace, 'live_date', '2092-03-05'))));
    tn := tn || text 'D editing a row keeps its own UTM (not a duplicate of itself)'; td := td || r::text; tp := tp || ((r->>'id')::uuid = rNo);

    -- ════ E. sign-ups match whichever spelling ════
    perform pg_temp.gal_signup('s1', 'school connect/zzal-school-a/zzal-bdm', '2092-03-10 12:00+05:30', true);  -- Elevate spelling, lead
    perform pg_temp.gal_signup('s2', 'schoolconnect/zzal-school-a/zzal-bdm',  '2092-03-11 12:00+05:30');        -- no space
    perform pg_temp.gal_signup('s3', 'SchoolConnect/ZZAL-School-A/ZZAL-BDM',  '2092-05-01 12:00+05:30');        -- other case, outside the window
    perform pg_temp.gal_signup('s4', 'schoolconnectx/zzal-school-a/zzal-bdm', '2092-03-12 12:00+05:30');        -- a different source: not counted
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_list', '{}'));
    x := pg_temp.gal_row(r, rNo);
    tn := tn || text 'E the "schoolconnect" row counts all 3 spellings: in-window 2 sign-ups / 1 lead, all-time 3';
    td := td || coalesce(format('%s/%s · %s/%s', x->>'signups', x->>'leads', x->>'signups_all', x->>'leads_all'), r::text);
    tp := tp || (x->>'signups' = '2' and x->>'leads' = '1' and x->>'signups_all' = '3' and x->>'leads_all' = '1');
    tn := tn || text 'E the list shows the stored key by the new rule'; td := td || coalesce(x->>'utm_key', 'null');
    tp := tp || (x->>'utm_key' = 'school connect/zzal-school-a/zzal-bdm');
    x := pg_temp.gal_row(r, rOther);
    tn := tn || text 'E the "schoolconnectx" row only counts its own source (none here)'; td := td || coalesce(x->>'signups_all', 'null');
    tp := tp || (x->>'signups_all' = '0');
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_perf_drill', jsonb_build_object('type', 'signups', 'scope', 'all_time', 'channel', 'ZZTEST No space')));
    tn := tn || text 'E the performance drill lists the same 3 sign-ups'; td := td || coalesce(r->>'total', r::text); tp := tp || ((r->>'total')::int = 3);
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_perf_drill', jsonb_build_object('type', 'signups', 'scope', 'in_window', 'channel', 'ZZTEST No space')));
    tn := tn || text 'E in-window drill = 2'; td := td || coalesce(r->>'total', r::text); tp := tp || ((r->>'total')::int = 2);

    -- ════ F. CSV import finds the row whichever spelling ════
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_import', jsonb_build_object('mode', 'upsert', 'rows', jsonb_build_array(
           jsonb_build_object('channel', 'ZZTEST No space', 'utm_link', l_space, 'live_date', '2092-03-05', 'notes', 'zz via space')))));
    tn := tn || text 'F upsert with the spaced link updates the "schoolconnect" row (no new row)'; td := td || r::text;
    tp := tp || (r->>'updated' = '1' and r->>'added' = '0' and (select notes = 'zz via space' from public.growth_sc_rows where id = rNo));
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_import', jsonb_build_object('mode', 'add', 'rows', jsonb_build_array(
           jsonb_build_object('channel', 'ZZTEST Dup add', 'utm_link', l_space, 'live_date', '2092-03-25')))));
    tn := tn || text 'F add mode: the spaced link in the same VSAT is refused as a duplicate'; td := td || r::text; tp := tp || (r->>'message' = 'IMPORT_FAILED');

    -- ════ G. trash / restore still use the same key ════
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_trash', jsonb_build_object('ids', jsonb_build_array(rNo), 'trash', true)));
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_save', jsonb_build_object('row', jsonb_build_object('channel', 'ZZTEST Space again', 'utm_link', l_space, 'live_date', '2092-03-21'))));
    rId := (r->>'id')::uuid;
    tn := tn || text 'G after trashing, the spaced link can be added in that VSAT'; td := td || r::text; tp := tp || (rId is not null);
    r := pg_temp.gal_call(adm, pg_temp.gal_rpc('growth_sc_trash', jsonb_build_object('ids', jsonb_build_array(rNo), 'trash', false)));
    tn := tn || text 'G restoring the "schoolconnect" row is then refused as a duplicate'; td := td || r::text; tp := tp || (r->>'message' = 'DUPLICATE_UTM');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_gal_tests();
