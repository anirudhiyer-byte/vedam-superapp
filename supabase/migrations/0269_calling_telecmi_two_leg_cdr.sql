-- 0269 · Calling CRM · TeleCMI click-to-call: ignore the caller's own leg
--
-- Why: TeleCMI sends TWO call reports (CDRs) for one click-to-call, with the same request_id:
--   leg "a" = the caller's own leg. `to` is a dummy number (919999999999), no recording file.
--   leg "b" = the student's leg. `to` is the real number, with the talk seconds and the recording.
-- Each leg has its own cmiuuid, so 0246 stored leg "a" as an extra call on a wrong number
-- (seen on staging, 22 Dec 2026).
--
-- What changes (calling_telecmi_ingest only, on top of 0246):
--   N8  type = 'cdr' and leg = 'a' and direction = 'outbound' and a request_id → acknowledged and NOT stored
--       (the same "ignored" answer as a live event, N6). No row, no last_called_at.
-- Everything else is the 0246 text: leg "b", inbound CDRs (any leg), CDRs without a leg / direction / request_id.
-- Same signature, same grants (service role only), same return shape.
--
-- Known limit: when the caller never picks up their own leg, there may be no leg "b". The logged attempt
-- then stays 'initiated' (as before: leg "a" carries the dummy number, so it never matched the attempt).
--
-- Not changed: tables, indexes, grants, placing a call, the API routes.
-- Rollback: supabase/rollback/0269_calling_telecmi_two_leg_cdr_down.sql (restores the 0246 function).
-- Tests: supabase/tests/calling_telecmi_two_leg.test.sql; the 0147, 0233 and 0246 tests must still pass unchanged.

create or replace function public.calling_telecmi_ingest(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  v_type text := lower(coalesce(p->>'type', ''));
  v_cmiuid text := coalesce(nullif(p->>'cmiuuid',''), nullif(p->>'cmiuid',''));          -- N1
  v_agent text := coalesce(nullif(p->>'user',''), nullif(p->>'agent',''));                -- N2
  v_to text := nullif(regexp_replace(coalesce(p->>'to',''), '\D', '', 'g'), '');
  v_to10 text := public.phone10(coalesce(p->>'to','')); v_from text := nullif(p->>'from','');
  v_dur int := public.calling__int(p->>'duration');
  v_billed int := coalesce(public.calling__int(p->>'answeredsec'), public.calling__int(p->>'billedsec'));  -- N3
  v_file text := case when (p->>'filename') ~ '^[A-Za-z0-9._-]{1,128}$' and (p->>'filename') not in ('.', '..') then p->>'filename' else null end;
  v_rec boolean := coalesce((p->>'record') = 'true', false);
  v_ans timestamptz := case when (p->>'time') ~ '^[0-9]{1,15}$' then to_timestamp((p->>'time')::bigint / 1000.0) else null end;
  -- only proof sets an outcome; null = "this record proves nothing, keep what we have"
  v_status text := case when coalesce(v_billed,0) > 0 then 'completed'
                        when v_dur is not null then 'missed'
                        when v_type = 'cdr' and lower(coalesce(p->>'status','')) = 'missed' then 'missed'     -- N4
                        when v_type = 'cdr' and lower(coalesce(p->>'status','')) = 'answered' then 'answered'
                        else null end;
  v_dir text := case when p->>'direction' in ('inbound', 'outbound') then p->>'direction' else 'outbound' end;  -- N7
  v_recurl text := case when v_rec and v_file is not null then '/api/calling/recording/' || v_file else null end;
  v_lead uuid; v_caller uuid; v_id uuid;
begin
  -- N6: a live event is acknowledged, never stored
  if v_type = 'event' then
    return jsonb_build_object('ok', true, 'ignored', true, 'event_id', null, 'matched_lead', false, 'matched_caller', false);
  end if;
  -- N8: the caller's own leg of a click-to-call is acknowledged, never stored (leg "b" is the call)
  if v_type = 'cdr' and p->>'leg' = 'a' and p->>'direction' = 'outbound' and nullif(p->>'request_id', '') is not null then
    return jsonb_build_object('ok', true, 'ignored', true, 'event_id', null, 'matched_lead', false, 'matched_caller', false);
  end if;

  -- map the TeleCMI user back to our caller (unique since 0233)
  select user_id into v_caller from public.calling_telecmi_agents where telecmi_user_id = v_agent;
  -- match the lead by phone — a live lead first, then one assigned to the caller, then most recent
  select id into v_lead from public.calling_leads
    where v_to10 is not null and length(v_to10) = 10 and phone10 = v_to10
    order by is_trashed asc, (assigned_to is not distinct from v_caller) desc, updated_at desc limit 1;

  -- 1) already have this call id? merge into it. (N5: 'completed' stays 'completed')
  if v_cmiuid is not null then
    update public.calling_call_events set status = case when status = 'completed' then status else coalesce(v_status, status) end,
        duration = coalesce(v_dur, duration),
        billedsec = case when status = 'completed' and coalesce(v_billed, 0) = 0 then billedsec else coalesce(v_billed, billedsec) end,
        recording_file = coalesce(v_file, recording_file), recording_url = coalesce(v_recurl, recording_url), answered_at = coalesce(v_ans, answered_at),
        from_did = coalesce(v_from, from_did), telecmi_agent = coalesce(v_agent, telecmi_agent),
        lead_id = coalesce(lead_id, v_lead), caller_id = coalesce(caller_id, v_caller), raw = p
      where telecmi_cmiuid = v_cmiuid returning id into v_id;
  end if;
  -- 2) else adopt the newest logged attempt for this number + caller that has no call id yet.
  --    (the outer "status / call id" test is re-checked if another event took the row a moment earlier)
  if v_id is null then
    update public.calling_call_events set telecmi_cmiuid = v_cmiuid, status = coalesce(v_status, status),
        duration = coalesce(v_dur, duration), billedsec = coalesce(v_billed, billedsec),
        recording_file = coalesce(v_file, recording_file), recording_url = coalesce(v_recurl, recording_url),
        answered_at = coalesce(v_ans, answered_at), from_did = coalesce(v_from, from_did),
        lead_id = coalesce(lead_id, v_lead), caller_id = coalesce(caller_id, v_caller), raw = p
      where id = (select e.id from public.calling_call_events e
                   where e.status = 'initiated' and e.telecmi_cmiuid is null and e.to_phone10 = v_to10
                     and (v_caller is null or e.caller_id is not distinct from v_caller)
                     and e.created_at > now() - interval '6 hours'
                   order by e.created_at desc limit 1)
        and status = 'initiated' and telecmi_cmiuid is null
      returning id into v_id;
  end if;
  -- 3) else a new row. If another event with the same call id got in first, merge into that row instead of failing.
  if v_id is null then
    insert into public.calling_call_events as e (lead_id, caller_id, direction, to_phone, from_did, telecmi_agent,
        telecmi_cmiuid, status, duration, billedsec, recording_file, recording_url, answered_at, raw)
      values (v_lead, v_caller, v_dir, v_to, v_from, v_agent, v_cmiuid, coalesce(v_status, 'initiated'), v_dur, v_billed, v_file, v_recurl, v_ans, p)
      on conflict (telecmi_cmiuid) where telecmi_cmiuid is not null do update set
        status = case when e.status = 'completed' then e.status else coalesce(v_status, e.status) end,
        duration = coalesce(v_dur, e.duration),
        billedsec = case when e.status = 'completed' and coalesce(v_billed, 0) = 0 then e.billedsec else coalesce(v_billed, e.billedsec) end,
        recording_file = coalesce(v_file, e.recording_file), recording_url = coalesce(v_recurl, e.recording_url),
        answered_at = coalesce(v_ans, e.answered_at), from_did = coalesce(v_from, e.from_did),
        telecmi_agent = coalesce(v_agent, e.telecmi_agent),
        lead_id = coalesce(e.lead_id, v_lead), caller_id = coalesce(e.caller_id, v_caller), raw = p
      returning e.id into v_id;
  end if;

  if v_lead is not null then
    update public.calling_leads set last_called_at = greatest(coalesce(last_called_at, v_ans, now()), coalesce(v_ans, now())) where id = v_lead;
  end if;
  return jsonb_build_object('ok', true, 'event_id', v_id, 'matched_lead', v_lead is not null, 'matched_caller', v_caller is not null);
end; $fn$;
revoke all on function public.calling_telecmi_ingest(jsonb) from public, anon, authenticated;
