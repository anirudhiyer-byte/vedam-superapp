-- Rollback of 0277_calling_call_log — STAGING first; production only with the owner's OK. Safe to run twice.
-- Puts calling_recording_ok back exactly as 0147 left it (a caller may again hear the recording of their own lead's
-- call), and drops the call log function and its index. No data is touched.
-- No begin/commit: run as one statement batch.

create or replace function public.calling_recording_ok(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_file text := nullif(btrim(p->>'file'),''); v_admin boolean := public.is_admin(); v_ok boolean;
begin
  if not (v_admin or public.is_caller()) then raise exception 'forbidden' using errcode = '42501'; end if;
  if v_file is null then return jsonb_build_object('ok', false); end if;
  select exists (
    select 1 from public.calling_call_events e
    left join public.calling_leads l on l.id = e.lead_id
    where e.recording_file = v_file
      and (v_admin or e.caller_id = auth.uid() or l.assigned_to = auth.uid())
  ) into v_ok;
  return jsonb_build_object('ok', v_ok, 'file', v_file);
end; $fn$;
revoke all on function public.calling_recording_ok(jsonb) from public, anon;
grant execute on function public.calling_recording_ok(jsonb) to authenticated;

drop function if exists public.calling_call_log(jsonb);
drop index if exists public.calling_call_events_created_idx;
