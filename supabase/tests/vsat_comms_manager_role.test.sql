-- vsat_comms_manager_role (migration 0279) · STAGING ONLY. Rolls itself back; one row per test (test | pass | detail).
-- Fake data only: ZZCOMMS users / zzcomms-*@example.invalid. Real steps are changed inside the block and rolled back.

create or replace function pg_temp.cu(p_tag text, p_roles text[] default '{}')
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid(); r text;
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, 'zzcomms-' || p_tag || '@example.invalid', 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, 'zzcomms-' || p_tag || '@example.invalid', 'ZZCOMMS ' || p_tag)
    on conflict (id) do nothing;
  foreach r in array p_roles loop
    insert into public.user_roles (user_id, role) values (u, r::public.app_role);
  end loop;
  return u;
end $$;

-- run one statement as a signed-in user (or anon); an exception comes back as { sqlstate, message }
create or replace function pg_temp.ccall(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated; end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.run_comms_manager_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  mgr uuid; adm uuid; only_role uuid; usr uuid; r jsonb; s text;
  k constant text := 'offer_lapsed';
  before_step jsonb; before_set jsonb;
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    mgr       := pg_temp.cu('manager',   array['admin', 'comms_manager']);
    adm       := pg_temp.cu('admin',     array['admin']);
    only_role := pg_temp.cu('role-only', array['comms_manager']);   -- has the role but is not an admin
    usr       := pg_temp.cu('plain');
    select to_jsonb(c) - 'updated_at' into before_step from public.vsat_comm_steps c where c.step_key = k;
    select to_jsonb(g) - 'updated_at' into before_set  from public.vsat_comm_settings g where g.id;

    -- is_comms_manager()
    r := pg_temp.ccall(null, 'select to_jsonb(public.is_comms_manager())', true);
    tn := tn || text 'anon cannot call is_comms_manager'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.ccall(mgr, 'select to_jsonb(public.is_comms_manager())');
    tn := tn || text 'is_comms_manager is true for admin + comms_manager'; td := td || r::text; tp := tp || (r = 'true'::jsonb);
    r := pg_temp.ccall(adm, 'select to_jsonb(public.is_comms_manager())');
    tn := tn || text 'is_comms_manager is false for a plain admin'; td := td || r::text; tp := tp || (r = 'false'::jsonb);
    r := pg_temp.ccall(only_role, 'select to_jsonb(public.is_comms_manager())');
    tn := tn || text 'is_comms_manager is false for the role without admin'; td := td || r::text; tp := tp || (r = 'false'::jsonb);
    r := pg_temp.ccall(usr, 'select to_jsonb(public.is_comms_manager())');
    tn := tn || text 'is_comms_manager is false for a plain user'; td := td || r::text; tp := tp || (r = 'false'::jsonb);

    -- reading: every admin still sees the panel; can_edit tells the UI who may change it
    r := pg_temp.ccall(mgr, 'select public.vsat_comm_steps_get()');
    tn := tn || text 'manager reads the panel with can_edit = true'; td := td || left(r::text, 120);
    tp := tp || ((r->>'ok')::boolean and (r->>'can_edit')::boolean and jsonb_array_length(r->'steps') > 0);
    r := pg_temp.ccall(adm, 'select public.vsat_comm_steps_get()');
    tn := tn || text 'plain admin still reads the panel, can_edit = false'; td := td || left(r::text, 120);
    tp := tp || ((r->>'ok')::boolean and not (r->>'can_edit')::boolean and jsonb_array_length(r->'steps') > 0 and r->'settings' is not null);
    r := pg_temp.ccall(only_role, 'select public.vsat_comm_steps_get()');
    tn := tn || text 'role without admin cannot read (FORBIDDEN)'; td := td || r::text; tp := tp || (r->>'code' = 'FORBIDDEN');
    r := pg_temp.ccall(usr, 'select public.vsat_comm_steps_get()');
    tn := tn || text 'plain user cannot read (FORBIDDEN)'; td := td || r::text; tp := tp || (r->>'code' = 'FORBIDDEN');

    -- writing: plain admin refused, nothing changes
    r := pg_temp.ccall(adm, format($q$select public.vsat_comm_step_update('{"step_key":"%s","enabled":true,"test_mode":false,"email_subject":"ZZCOMMS hacked"}'::jsonb)$q$, k));
    tn := tn || text 'plain admin cannot change a step (COMMS_MANAGER_ONLY)'; td := td || r::text; tp := tp || (r->>'code' = 'COMMS_MANAGER_ONLY');
    r := pg_temp.ccall(adm, $q$select public.vsat_comm_step_update('{"master":false,"test_email":"zzcomms-evil@example.invalid"}'::jsonb)$q$);
    tn := tn || text 'plain admin cannot change master / test email'; td := td || r::text; tp := tp || (r->>'code' = 'COMMS_MANAGER_ONLY');
    r := pg_temp.ccall(adm, format($q$select public.vsat_comm_step_update('{"step_key":"%s","enabled":true,"can_edit":true,"role":"comms_manager","is_comms_manager":true}'::jsonb)$q$, k));
    tn := tn || text 'typed can_edit / role in the request is ignored'; td := td || r::text; tp := tp || (r->>'code' = 'COMMS_MANAGER_ONLY');
    tn := tn || text 'and the admin did not get the role'; td := td || text '-';
    tp := tp || (not exists (select 1 from public.user_roles where user_id = adm and role::text = 'comms_manager'));
    tn := tn || text 'step unchanged after the refused calls'; td := td || text '-';
    tp := tp || ((select to_jsonb(c) - 'updated_at' from public.vsat_comm_steps c where c.step_key = k) = before_step);
    tn := tn || text 'settings unchanged after the refused calls'; td := td || text '-';
    tp := tp || ((select to_jsonb(g) - 'updated_at' from public.vsat_comm_settings g where g.id) = before_set);

    -- direct table writes from a browser are still blocked (RLS on, no policies / no grant)
    r := pg_temp.ccall(adm, format($q$with u as (update public.vsat_comm_steps set enabled = not enabled where step_key = '%s' returning 1) select to_jsonb(count(*)) from u$q$, k));
    tn := tn || text 'admin cannot update the steps table directly'; td := td || r::text; tp := tp || (r->>'sqlstate' is not null or r = '0'::jsonb);
    r := pg_temp.ccall(mgr, $q$with u as (update public.vsat_comm_settings set master = not master returning 1) select to_jsonb(count(*)) from u$q$);
    tn := tn || text 'even a manager cannot update the settings table directly'; td := td || r::text; tp := tp || (r->>'sqlstate' is not null or r = '0'::jsonb);
    tn := tn || text 'tables unchanged after the direct tries'; td := td || text '-';
    tp := tp || ((select to_jsonb(c) - 'updated_at' from public.vsat_comm_steps c where c.step_key = k) = before_step
             and (select to_jsonb(g) - 'updated_at' from public.vsat_comm_settings g where g.id) = before_set);

    -- other callers
    r := pg_temp.ccall(only_role, format($q$select public.vsat_comm_step_update('{"step_key":"%s","enabled":true}'::jsonb)$q$, k));
    tn := tn || text 'role without admin cannot change (FORBIDDEN)'; td := td || r::text; tp := tp || (r->>'code' = 'FORBIDDEN');
    r := pg_temp.ccall(usr, format($q$select public.vsat_comm_step_update('{"step_key":"%s","enabled":true}'::jsonb)$q$, k));
    tn := tn || text 'plain user cannot change (FORBIDDEN)'; td := td || r::text; tp := tp || (r->>'code' = 'FORBIDDEN');
    r := pg_temp.ccall(null, format($q$select public.vsat_comm_step_update('{"step_key":"%s","enabled":true}'::jsonb)$q$, k), true);
    tn := tn || text 'anon cannot call vsat_comm_step_update'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.ccall(null, 'select public.vsat_comm_steps_get()', true);
    tn := tn || text 'anon cannot call vsat_comm_steps_get'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');

    -- manager: the same update as before 0279 works
    r := pg_temp.ccall(mgr, format($q$select public.vsat_comm_step_update('{"step_key":"%s","enabled":true,"test_mode":false,"email_subject":"ZZCOMMS subject"}'::jsonb)$q$, k));
    tn := tn || text 'manager can change a step (ok, returns the panel)'; td := td || left(r::text, 120);
    tp := tp || ((r->>'ok')::boolean and (r->>'can_edit')::boolean);
    select format('%s|%s|%s|%s', c.enabled::text, c.test_mode::text, c.email_subject, c.updated_by) into s from public.vsat_comm_steps c where c.step_key = k;
    tn := tn || text 'the step row has the manager''s values and name'; td := td || s;
    tp := tp || (s = 'true|false|ZZCOMMS subject|zzcomms-manager@example.invalid');
    r := pg_temp.ccall(mgr, $q$select public.vsat_comm_step_update('{"test_email":"zzcomms-test@example.invalid"}'::jsonb)$q$);
    tn := tn || text 'manager can change the test email'; td := td || left(r::text, 80);
    tp := tp || ((r->>'ok')::boolean and (select g.test_email from public.vsat_comm_settings g where g.id) = 'zzcomms-test@example.invalid');
    r := pg_temp.ccall(mgr, $q$select public.vsat_comm_step_update('{"step_key":"zz_no_such_step","enabled":true}'::jsonb)$q$);
    tn := tn || text 'unknown step still answers NOT_FOUND'; td := td || r::text; tp := tp || (r->>'code' = 'NOT_FOUND');

    -- losing the role takes effect at once
    delete from public.user_roles where user_id = mgr and role::text = 'comms_manager';
    r := pg_temp.ccall(mgr, format($q$select public.vsat_comm_step_update('{"step_key":"%s","enabled":false}'::jsonb)$q$, k));
    tn := tn || text 'after the role is removed the same admin is refused'; td := td || r::text; tp := tp || (r->>'code' = 'COMMS_MANAGER_ONLY');

    -- grants
    select format('%s|%s|%s|%s', has_function_privilege('anon', p.oid, 'execute')::text, has_function_privilege('authenticated', p.oid, 'execute')::text,
                  p.prosecdef::text, coalesce(array_to_string(p.proconfig, ','), '-'))
      into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'is_comms_manager';
    tn := tn || text 'is_comms_manager grants: not anon, authenticated, definer, empty search_path'; td := td || coalesce(s, 'missing');
    tp := tp || (s = 'false|true|true|search_path=""');
    select string_agg(format('%s:%s|%s|%s|%s', p.proname, has_function_privilege('anon', p.oid, 'execute')::text, has_function_privilege('authenticated', p.oid, 'execute')::text,
                  p.prosecdef::text, coalesce(array_to_string(p.proconfig, ','), '-')), ' ' order by p.proname)
      into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('vsat_comm_step_update', 'vsat_comm_steps_get');
    tn := tn || text 'comms functions: not anon, authenticated, definer, empty search_path'; td := td || coalesce(s, 'missing');
    tp := tp || (s = 'vsat_comm_step_update:false|true|true|search_path="" vsat_comm_steps_get:false|true|true|search_path=""');
    select string_agg(format('%s:rls=%s,policies=%s', c.relname, c.relrowsecurity::text, (select count(*) from pg_policy pol where pol.polrelid = c.oid)), ' ' order by c.relname)
      into s from pg_class c where c.relnamespace = 'public'::regnamespace and c.relname in ('vsat_comm_settings', 'vsat_comm_steps');
    tn := tn || text 'comms tables: RLS on, no policies'; td := td || coalesce(s, 'missing');
    tp := tp || (s = 'vsat_comm_settings:rls=true,policies=0 vsat_comm_steps:rls=true,policies=0');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select test, pass, detail from pg_temp.run_comms_manager_tests();
