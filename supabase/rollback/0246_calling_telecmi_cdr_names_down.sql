-- Rollback of 0246_calling_telecmi_cdr_names — STAGING first; production only with the owner's OK.
-- Puts back calling_telecmi_ingest exactly as migration 0233 left it (live text checked on staging:
-- md5(pg_get_functiondef) = 331e66210b2ee1cc75488c6c424a166a). Nothing else was changed by 0246.
-- No begin/commit: run as one statement batch.

create or replace function public.calling_telecmi_ingest(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  v_cmiuid text := nullif(p->>'cmiuid',''); v_agent text := nullif(p->>'agent','');
  v_to text := nullif(regexp_replace(coalesce(p->>'to',''), '\D', '', 'g'), '');
  v_to10 text := public.phone10(coalesce(p->>'to','')); v_from text := nullif(p->>'from','');
  v_dur int := public.calling__int(p->>'duration'); v_billed int := public.calling__int(p->>'billedsec');
  v_file text := case when (p->>'filename') ~ '^[A-Za-z0-9._-]{1,128}$' and (p->>'filename') not in ('.', '..') then p->>'filename' else null end;
  v_rec boolean := coalesce((p->>'record') = 'true', false);
  v_ans timestamptz := case when (p->>'time') ~ '^[0-9]{1,15}$' then to_timestamp((p->>'time')::bigint / 1000.0) else null end;
  -- only the seconds prove an outcome; null = "this event proves nothing, keep what we have"
  v_status text := case when coalesce(v_billed,0) > 0 then 'completed' when v_dur is not null then 'missed' else null end;
  v_recurl text := case when v_rec and v_file is not null then '/api/calling/recording/' || v_file else null end;
  v_lead uuid; v_caller uuid; v_id uuid;
begin
  -- map the TeleCMI agent back to our caller (unique since 0233)
  select user_id into v_caller from public.calling_telecmi_agents where telecmi_user_id = v_agent;
  -- match the lead by phone — a live lead first, then one assigned to the caller, then most recent
  select id into v_lead from public.calling_leads
    where v_to10 is not null and length(v_to10) = 10 and phone10 = v_to10
    order by is_trashed asc, (assigned_to is not distinct from v_caller) desc, updated_at desc limit 1;

  -- 1) already have this call id? merge into it.
  if v_cmiuid is not null then
    update public.calling_call_events set status = coalesce(v_status, status), duration = coalesce(v_dur, duration), billedsec = coalesce(v_billed, billedsec),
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
      values (v_lead, v_caller, 'outbound', v_to, v_from, v_agent, v_cmiuid, coalesce(v_status, 'initiated'), v_dur, v_billed, v_file, v_recurl, v_ans, p)
      on conflict (telecmi_cmiuid) where telecmi_cmiuid is not null do update set
        status = coalesce(v_status, e.status), duration = coalesce(v_dur, e.duration), billedsec = coalesce(v_billed, e.billedsec),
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
