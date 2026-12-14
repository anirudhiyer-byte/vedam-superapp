-- growth_role (migration 0237) · STAGING ONLY. Rolls itself back; one row per test (test | pass | detail).
-- Fake data only: ZZGROW users / zzgrow-*@example.invalid.

create or replace function pg_temp.gu(p_tag text, p_email text, p_role text default null)
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (u, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (u, p_email, 'ZZGROW ' || p_tag) on conflict (id) do nothing;
  if p_role is not null then insert into public.user_roles (user_id, role) values (u, p_role::public.app_role); end if;
  return u;
end $$;

-- run one statement as a signed-in user (or anon); an exception comes back as { sqlstate, message }
create or replace function pg_temp.gcall(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then perform set_config('request.jwt.claims', '{"role":"anon"}', true); set local role anon;
  else perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true); set local role authenticated; end if;
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.run_growth_role_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; gro uuid; cal uuid; usr uuid; r jsonb; s text;
  forb constant text := 'FORBIDDEN';
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    adm := pg_temp.gu('admin',  'zzgrow-admin@example.invalid',  'admin');
    gro := pg_temp.gu('growth', 'zzgrow-growth@example.invalid', 'growth');
    cal := pg_temp.gu('caller', 'zzgrow-caller@example.invalid', 'caller');
    usr := pg_temp.gu('plain',  'zzgrow-plain@example.invalid',  null);

    -- is_growth()
    r := pg_temp.gcall(null, 'select to_jsonb(public.is_growth())', true);
    tn := tn || text 'anon cannot call is_growth'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.gcall(gro, 'select to_jsonb(public.is_growth())');
    tn := tn || text 'is_growth is true for a growth user'; td := td || r::text; tp := tp || (r = 'true'::jsonb);
    r := pg_temp.gcall(adm, 'select to_jsonb(public.is_growth())');
    tn := tn || text 'is_growth is false for an admin (admin is a separate role)'; td := td || r::text; tp := tp || (r = 'false'::jsonb);
    r := pg_temp.gcall(cal, 'select to_jsonb(public.is_growth())');
    tn := tn || text 'is_growth is false for a caller'; td := td || r::text; tp := tp || (r = 'false'::jsonb);
    r := pg_temp.gcall(usr, 'select to_jsonb(public.is_growth())');
    tn := tn || text 'is_growth is false for a plain user'; td := td || r::text; tp := tp || (r = 'false'::jsonb);
    r := pg_temp.gcall(gro, 'select to_jsonb(public.is_admin())');
    tn := tn || text 'a growth user is not an admin'; td := td || r::text; tp := tp || (r = 'false'::jsonb);

    -- Growth functions: admin and growth in, everyone else out
    r := pg_temp.gcall(gro, 'select to_jsonb(public.growth_campaigns_list())');
    tn := tn || text 'growth user can read Campaigns'; td := td || left(r::text, 200); tp := tp || (r->>'sqlstate' is null);
    r := pg_temp.gcall(gro, 'select to_jsonb(public.growth_mkt_meta())');
    tn := tn || text 'growth user can read marketing meta'; td := td || left(r::text, 200); tp := tp || (r->>'sqlstate' is null);
    r := pg_temp.gcall(gro, 'select to_jsonb(public.growth_infl_youtube_targets())');
    tn := tn || text 'growth user passes the influencer sync guard'; td := td || left(r::text, 200); tp := tp || (r->>'sqlstate' is null);
    r := pg_temp.gcall(gro, $q$select to_jsonb(public.growth_campaign_delete('{"id":"00000000-0000-0000-0000-000000000000"}'::jsonb))$q$);
    tn := tn || text 'growth user passes the guard on a write (no FORBIDDEN)'; td := td || left(r::text, 200); tp := tp || (coalesce(r->>'message', '') <> forb);
    r := pg_temp.gcall(adm, 'select to_jsonb(public.growth_campaigns_list())');
    tn := tn || text 'admin can still read Campaigns'; td := td || left(r::text, 200); tp := tp || (r->>'sqlstate' is null);
    r := pg_temp.gcall(usr, 'select to_jsonb(public.growth_campaigns_list())');
    tn := tn || text 'plain user is FORBIDDEN on Growth'; td := td || r::text; tp := tp || (r->>'message' = forb and r->>'sqlstate' = '42501');
    r := pg_temp.gcall(cal, 'select to_jsonb(public.growth_campaigns_list())');
    tn := tn || text 'caller is FORBIDDEN on Growth'; td := td || r::text; tp := tp || (r->>'message' = forb);
    r := pg_temp.gcall(null, 'select to_jsonb(public.growth_campaigns_list())', true);
    tn := tn || text 'anon cannot call a Growth function'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');

    -- no wider access than Growth
    r := pg_temp.gcall(gro, $q$select to_jsonb(public.calling_add_caller('{"email":"zzgrow-plain@example.invalid"}'::jsonb))$q$);
    tn := tn || text 'growth user cannot add callers (Calling stays admin/caller)'; td := td || r::text; tp := tp || (r->>'sqlstate' is not null);
    tn := tn || text 'and the plain user did not become a caller'; td := td || text '-';
    tp := tp || (not exists (select 1 from public.user_roles where user_id = usr and role::text = 'caller'));
    r := pg_temp.gcall(gro, format($q$select to_jsonb(public.vsat_team_add('{"user_id":"%s","role":"interviewer"}'::jsonb))$q$, usr));
    tn := tn || text 'growth user cannot change the VSAT team'; td := td || r::text; tp := tp || (r->>'sqlstate' is not null);
    r := pg_temp.gcall(gro, 'select to_jsonb(public.growth__admin())');
    tn := tn || text 'growth__admin itself is not callable from a browser'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');

    -- grants
    select format('%s|%s|%s|%s', has_function_privilege('anon', p.oid, 'execute')::text, has_function_privilege('authenticated', p.oid, 'execute')::text,
                  p.prosecdef::text, coalesce(array_to_string(p.proconfig, ','), '-'))
      into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'is_growth';
    tn := tn || text 'is_growth grants: not anon, authenticated, definer, empty search_path'; td := td || coalesce(s, 'missing');
    tp := tp || (s = 'false|true|true|search_path=""');
    select format('%s|%s|%s', has_function_privilege('anon', p.oid, 'execute')::text, has_function_privilege('authenticated', p.oid, 'execute')::text,
                  coalesce(array_to_string(p.proconfig, ','), '-'))
      into s from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'growth__admin';
    tn := tn || text 'growth__admin grants unchanged: not anon, not authenticated, empty search_path'; td := td || coalesce(s, 'missing');
    tp := tp || (s = 'false|false|search_path=""');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select test, pass, detail from pg_temp.run_growth_role_tests();
