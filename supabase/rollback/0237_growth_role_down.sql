-- Rollback 0237 · remove the Growth role. Growth goes back to admins only.
-- NOTE: Postgres cannot drop an enum value, so app_role 'growth' is left in place
-- (harmless: nothing reads it once the rows and is_growth() below are gone).
-- The 'growth' rows are deleted, so people who had only Growth lose it. Give them admin back first if needed.

-- growth__admin() exactly as before 0237 (md5 of pg_get_functiondef: d2f7fc525114f782157b73f3f1769afe)
create or replace function public.growth__admin()
 returns void
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if not public.is_admin() then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
end $function$;

delete from public.user_roles where role::text = 'growth';
drop function if exists public.is_growth();
