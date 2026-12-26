-- Rollback 0279 · remove the comms manager role. Stage communications goes back to every admin.
-- NOTE: Postgres cannot drop an enum value, so app_role 'comms_manager' is left in place
-- (harmless: nothing reads it once the rows and is_comms_manager() below are gone).
-- The 'comms_manager' rows are deleted: write down who had it (step 0 below) if you may re-apply 0279.
--
-- step 0 (read-only, optional): select u.email from public.user_roles r join auth.users u on u.id = r.user_id where r.role::text = 'comms_manager';

-- both functions exactly as 0091 (production md5 of pg_get_functiondef before 0279:
--   vsat_comm_steps_get 7911ab8aeeb0c403ed2a451d862e86d5 · vsat_comm_step_update 7fba174e88ccee12a4cf3664bcd05fa9)
create or replace function public.vsat_comm_steps_get()
returns jsonb
language plpgsql
security definer
set search_path to ''
as $fn$
declare v_rows jsonb;
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN');
  end if;
  select coalesce(jsonb_agg(to_jsonb(s) order by s.sort), '[]'::jsonb) into v_rows
  from public.vsat_comm_steps s;
  return jsonb_build_object('ok', true, 'steps', v_rows,
    'settings', (select to_jsonb(g) from public.vsat_comm_settings g limit 1));
end;
$fn$;
revoke all on function public.vsat_comm_steps_get() from public, anon;
grant execute on function public.vsat_comm_steps_get() to authenticated;

create or replace function public.vsat_comm_step_update(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $fn$
declare
  v_key text := p->>'step_key';
  v_admin text := coalesce((select email from auth.users where id = auth.uid()), auth.uid()::text);
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'code', 'FORBIDDEN');
  end if;

  update public.vsat_comm_settings g set
    master     = coalesce((p->>'master')::boolean, g.master),
    test_email = coalesce(p->>'test_email', g.test_email),
    test_phone = coalesce(p->>'test_phone', g.test_phone),
    updated_at = now(),
    updated_by = v_admin
  where g.id = true and (p ? 'master' or p ? 'test_email' or p ? 'test_phone');

  if v_key is not null then
    update public.vsat_comm_steps s set
      enabled       = coalesce((p->>'enabled')::boolean, s.enabled),
      test_mode     = coalesce((p->>'test_mode')::boolean, s.test_mode),
      email_enabled = coalesce((p->>'email_enabled')::boolean, s.email_enabled),
      email_subject = coalesce(p->>'email_subject', s.email_subject),
      email_body    = coalesce(p->>'email_body', s.email_body),
      wa_enabled    = coalesce((p->>'wa_enabled')::boolean, s.wa_enabled),
      wa_template_id = case when p ? 'wa_template_id' then nullif(p->>'wa_template_id','') else s.wa_template_id end,
      wa_waba_id    = case when p ? 'wa_waba_id' then nullif(p->>'wa_waba_id','') else s.wa_waba_id end,
      updated_at    = now(),
      updated_by    = v_admin
    where s.step_key = v_key;
    if not found then
      return jsonb_build_object('ok', false, 'code', 'NOT_FOUND');
    end if;
  end if;

  return public.vsat_comm_steps_get();
end;
$fn$;
revoke all on function public.vsat_comm_step_update(jsonb) from public, anon;
grant execute on function public.vsat_comm_step_update(jsonb) to authenticated;

delete from public.user_roles where role::text = 'comms_manager';
drop function if exists public.is_comms_manager();
