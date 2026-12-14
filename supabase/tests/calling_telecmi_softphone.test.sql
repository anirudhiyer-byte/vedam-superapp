-- calling_telecmi_softphone (migration 0236) · STAGING ONLY. Rolls itself back; one row per test (test | pass | detail).
-- Fake data only: ZZSOFT users / zzsoft-*@example.invalid.

create or replace function pg_temp.su(p_tag text, p_email text, p_role text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, p_email, 'ZZSOFT ' || p_tag) on conflict (id) do nothing;
  if p_role is not null then insert into public.user_roles (user_id, role) values (u, p_role::public.app_role); end if;
  return u;
end $$;

-- run one statement as a signed-in user (or anon); an exception comes back as { sqlstate, message }
create or replace function pg_temp.scall(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated; end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.run_calling_telecmi_softphone_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; cA uuid; cB uuid; cC uuid; usr uuid; r jsonb; s text;
  q text := 'select public.calling_telecmi_softphone()';
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    adm := pg_temp.su('admin', 'zzsoft-admin@example.invalid', 'admin');
    cA  := pg_temp.su('callerA', 'zzsoft-a@example.invalid', 'caller');
    cB  := pg_temp.su('callerB', 'zzsoft-b@example.invalid', 'caller');
    cC  := pg_temp.su('callerC', 'zzsoft-c@example.invalid', 'caller');
    usr := pg_temp.su('plain', 'zzsoft-plain@example.invalid', null);
    update public.app_flags set value = 'on' where key = 'telecmi_enabled';
    insert into public.calling_telecmi_agents (user_id, telecmi_user_id, call_mode, active) values
      (cA, 'ZZS_A', 'softphone', true), (cC, 'ZZS_C', 'mobile', false);

    r := pg_temp.scall(null, q, true);
    tn := tn || text 'anon cannot call it'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.scall(usr, q);
    tn := tn || text 'a signed-in user who is not a caller or admin is forbidden'; td := td || r::text; tp := tp || (r->>'message' = 'forbidden');
    r := pg_temp.scall(cA, q);
    tn := tn || text 'a mapped caller gets their own TeleCMI user and mode'; td := td || r::text;
    tp := tp || (r->>'ok' = 'true' and r->>'telecmi_user_id' = 'ZZS_A' and r->>'call_mode' = 'softphone');
    tn := tn || text 'the answer holds no password or secret field'; td := td || r::text;
    tp := tp || (select coalesce(bool_and(k in ('ok', 'telecmi_user_id', 'call_mode')), false) from jsonb_object_keys(r) k);
    r := pg_temp.scall(cB, q);
    tn := tn || text 'an unmapped caller gets no_agent (never another caller''s user)'; td := td || r::text; tp := tp || (r->>'error' = 'no_agent');
    r := pg_temp.scall(cC, q);
    tn := tn || text 'a caller whose mapping is not active gets no_agent'; td := td || r::text; tp := tp || (r->>'error' = 'no_agent');
    r := pg_temp.scall(adm, q);
    tn := tn || text 'an admin without a mapping gets no_agent'; td := td || r::text; tp := tp || (r->>'error' = 'no_agent');
    update public.app_flags set value = 'off' where key = 'telecmi_enabled';
    r := pg_temp.scall(cA, q);
    tn := tn || text 'flag off → disabled, no user id given out'; td := td || r::text; tp := tp || (r->>'error' = 'disabled' and r->>'telecmi_user_id' is null);

    select format('%s|%s|%s|%s', has_function_privilege('anon', p.oid, 'execute')::text, has_function_privilege('authenticated', p.oid, 'execute')::text,
                  p.prosecdef::text, coalesce(array_to_string(p.proconfig, ','), '-'))
      into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'calling_telecmi_softphone';
    tn := tn || text 'grants: not anon, authenticated, definer, empty search_path'; td := td || coalesce(s, 'missing');
    tp := tp || (s = 'false|true|true|search_path=""');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select test, pass, detail from pg_temp.run_calling_telecmi_softphone_tests();
