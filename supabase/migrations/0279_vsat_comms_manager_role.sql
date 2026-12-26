-- 0279 · Comms manager role — only selected admins can change VSAT Stage communications.
-- STAGING FIRST; production only with the owner's OK. Nobody gets the role from this migration.
--
-- Why: any admin could switch VSAT emails ON/OFF, take a step out of test mode, change the master switch,
-- the test email or the email text (Admin → VSAT → Exam Center → Stage communications). Ma'am wants only a
-- few named admins to control these (27 Dec 2026).
--
-- What:
--   * app_role gets a 'comms_manager' value (same pattern as 'growth', 0237).
--   * is_comms_manager(): the signed-in user is an admin AND has a 'comms_manager' row in user_roles
--     (auth.uid() only — never a typed email).
--   * vsat_comm_step_update(): a non-admin still gets FORBIDDEN; an admin without the role now gets
--     COMMS_MANAGER_ONLY and nothing changes. The update itself is the same as 0091.
--   * vsat_comm_steps_get(): unchanged for reading (every admin can still SEE the panel), plus a
--     'can_edit' flag so the panel shows read-only to the others. The UI only hides; the database decides.
-- Not changed: the senders (offer / stage / interview jobs read the tables with the service role),
-- who can see the panel, is_admin(), user_roles, the tables and their RLS.
-- The WhatsApp "submit templates" route checks the same role (src/app/api/admin/vsat-comm/submit-templates).
--
-- Cost: one lookup on the unique (user_id, role) index per call: O(1).
--
-- Rollback: supabase/rollback/0279_vsat_comms_manager_role_down.sql (the enum value stays: Postgres cannot drop one).

alter type public.app_role add value if not exists 'comms_manager';

-- role::text, not the enum literal: the new value cannot be used in the same transaction that adds it
create or replace function public.is_comms_manager()
returns boolean language sql stable security definer set search_path to '' as $fn$
  select public.is_admin()
     and exists (select 1 from public.user_roles where user_id = auth.uid() and role::text = 'comms_manager');
$fn$;
revoke all on function public.is_comms_manager() from public, anon;
grant execute on function public.is_comms_manager() to authenticated;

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
    'settings', (select to_jsonb(g) from public.vsat_comm_settings g limit 1),
    'can_edit', public.is_comms_manager());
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
  -- 0279: only comms managers change anything here (steps, test mode, text, master switch, test email/phone)
  if not public.is_comms_manager() then
    return jsonb_build_object('ok', false, 'code', 'COMMS_MANAGER_ONLY');
  end if;

  -- global settings (test recipient + master switch) travel on the same call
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
