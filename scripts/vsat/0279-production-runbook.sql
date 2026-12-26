-- 0279 · production runbook (VSAT Stage communications: comms managers only)
-- Run each step in the PRODUCTION SQL editor, in order, only with the owner's OK. Steps 1 and 4 are read-only.
-- Staging (kyhakenhbgcissmaacws) has 0279 and passed every check on 27 Dec 2026:
--   30/30 in supabase/tests/vsat_comms_manager_role.test.sql; down -> same code + ACL as before (and the exact
--   production md5s below) -> up -> same as after the first up.
-- Do steps 2 and 3 together: between them no admin can change Stage communications (they can still see it).
-- No e-mail, phone or name of a real person belongs in this file: the list for step 3 comes from the owner.

-- ═══ STEP 1 · before (read-only) — STOP unless: get_md5 = 7911ab8aeeb0c403ed2a451d862e86d5,
--     update_md5 = 7fba174e88ccee12a4cf3664bcd05fa9, has_role_fn = false, and every listed e-mail shows is_admin = true ═══
select (select md5(pg_get_functiondef('public.vsat_comm_steps_get()'::regprocedure)))        as get_md5,
       (select md5(pg_get_functiondef('public.vsat_comm_step_update(jsonb)'::regprocedure)))  as update_md5,
       to_regprocedure('public.is_comms_manager()') is not null                                as has_role_fn;
select l.email, u.id is not null as account_found,
       exists (select 1 from public.user_roles r where r.user_id = u.id and r.role::text = 'admin') as is_admin
  from unnest(array['<email 1>', '<email 2>']::text[]) as l(email)      -- ← the owner's list
  left join auth.users u on lower(u.email) = lower(l.email);

-- ═══ STEP 2 · apply ═══
-- Paste and run the whole file supabase/migrations/0279_vsat_comms_manager_role.sql.

-- ═══ STEP 3 · give the role (admins only; running it twice adds nothing) ═══
insert into public.user_roles (user_id, role)
select u.id, 'comms_manager'::public.app_role
  from auth.users u
 where lower(u.email) in ('<email 1>', '<email 2>')                    -- ← the same list as step 1
   and exists (select 1 from public.user_roles a where a.user_id = u.id and a.role::text = 'admin')
on conflict do nothing;

-- ═══ STEP 4 · after (read-only) — expect: has_role_fn = true, the 3 functions not callable by anon,
--     and the comms_manager list = exactly the owner's list ═══
select to_regprocedure('public.is_comms_manager()') is not null as has_role_fn,
       (select string_agg(p.proname || ':' || has_function_privilege('anon', p.oid, 'execute')::text, ' ' order by p.proname)
          from pg_proc p where p.pronamespace = 'public'::regnamespace
           and p.proname in ('is_comms_manager', 'vsat_comm_step_update', 'vsat_comm_steps_get')) as anon_can_execute;
select u.email from public.user_roles r join auth.users u on u.id = r.user_id
 where r.role::text = 'comms_manager' order by 1;

-- ═══ ROLLBACK (if needed) ═══
-- Run supabase/rollback/0279_vsat_comms_manager_role_down.sql. Every admin can change Stage communications again;
-- the comms_manager rows are deleted (list them first with the last query of step 4).
