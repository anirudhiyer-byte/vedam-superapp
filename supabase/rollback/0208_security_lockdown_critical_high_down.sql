-- Rollback of 0208_security_lockdown_critical_high.sql
-- Restores the exact earlier function definitions and EXECUTE permissions saved in public.sec_0208_backup
-- by the up migration (on this same database), puts dblink back, then drops the backup table.
create extension if not exists dblink with schema public;

do $rb$
declare b record; a record;
begin
  if to_regclass('public.sec_0208_backup') is null then
    raise exception '0208 rollback: public.sec_0208_backup is missing, cannot restore exactly';
  end if;
  -- the saved definitions name some types without a schema (e.g. SETOF campaign_report)
  perform set_config('search_path', 'public, extensions', true);

  -- 1) earlier function definitions, byte for byte
  for b in select * from public.sec_0208_backup where kind = 'def' order by sig loop
    execute b.def;
  end loop;

  -- 2) earlier EXECUTE permissions, exactly
  for b in select * from public.sec_0208_backup where kind = 'acl' order by sig loop
    execute format('revoke execute on function %s from public, anon, authenticated, service_role', b.sig);
    if b.acl is null then
      execute format('grant execute on function %s to public', b.sig);  -- NULL = Postgres default (PUBLIC)
    else
      for a in select * from aclexplode(b.acl) x where x.privilege_type = 'EXECUTE' loop
        execute format('grant execute on function %s to %s', b.sig,
          case when a.grantee = 0 then 'public' else quote_ident((select r.rolname from pg_roles r where r.oid = a.grantee)) end);
      end loop;
    end if;
  end loop;
end $rb$;

drop table public.sec_0208_backup;
