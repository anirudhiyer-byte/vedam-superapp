-- 0236 · Calling × TeleCMI — the caller's own browser softphone (web call).
-- STAGING FIRST; production only with the owner's OK. Nothing here switches calling on.
--
-- Why: a click-to-call in web mode (webrtc: true) rings the caller's TeleCMI softphone first and only then
-- dials the lead. Until now nothing in Vedam One was that softphone, so TeleCMI accepted the call and nothing
-- rang. The Caller Console now signs the caller's own TeleCMI user in to TeleCMI's browser SDK.
--
-- This function tells the route WHICH TeleCMI user belongs to the signed-in caller (auth.uid() only), so the
-- route can hand the browser that user's softphone login and nobody else's. The password itself is never in
-- the database: it stays in the server environment (TELECMI_PW_<user id>).
--
-- Checks: caller or admin; flag on; the caller's own mapping, active. Read-only, one primary-key lookup: O(1).
--
-- Rollback: supabase/rollback/0236_calling_telecmi_softphone_down.sql

create or replace function public.calling_telecmi_softphone()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_agent public.calling_telecmi_agents;
begin
  if not (public.is_admin() or public.is_caller()) then raise exception 'forbidden' using errcode = '42501'; end if;
  if not public.calling_telecmi_on() then return jsonb_build_object('ok', false, 'error', 'disabled'); end if;
  select * into v_agent from public.calling_telecmi_agents where user_id = auth.uid() and active;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_agent'); end if;
  return jsonb_build_object('ok', true, 'telecmi_user_id', v_agent.telecmi_user_id, 'call_mode', v_agent.call_mode);
end; $fn$;
revoke all on function public.calling_telecmi_softphone() from public, anon;
grant execute on function public.calling_telecmi_softphone() to authenticated;
