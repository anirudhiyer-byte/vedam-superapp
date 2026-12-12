-- Rollback 0233 · put the four 0147 functions back exactly as they are LIVE before 0233, drop the unique index and
-- the two private helpers. No data is changed or deleted.
-- Note: 0147 was applied to staging and production without the three "--" comment lines inside
-- calling_telecmi_ingest, so that body is written here without them. With that, md5(pg_get_functiondef) of all
-- four functions equals the pre-0233 snapshot (ingest e544943d…, set_agent 0aad3a77…, prepare 8ea4861e…,
-- log_attempt a0a5f957…).

create or replace function public.calling_telecmi_prepare(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_lead public.calling_leads; v_agent public.calling_telecmi_agents; v_admin boolean := public.is_admin(); v_to text;
begin
  if not (v_admin or public.is_caller()) then raise exception 'forbidden' using errcode = '42501'; end if;
  if not public.calling_telecmi_on() then return jsonb_build_object('ok', false, 'error', 'disabled'); end if;
  select * into v_lead from public.calling_leads where id = nullif(p->>'lead_id','')::uuid and not is_trashed;
  if not found then return jsonb_build_object('ok', false, 'error', 'lead_not_found'); end if;
  if not v_admin and v_lead.assigned_to is distinct from auth.uid() then return jsonb_build_object('ok', false, 'error', 'not_your_lead'); end if;
  select * into v_agent from public.calling_telecmi_agents where user_id = auth.uid() and active;
  if not found then return jsonb_build_object('ok', false, 'error', 'no_agent'); end if;
  v_to := public.calling_dial(v_lead.phone);
  if v_to is null then return jsonb_build_object('ok', false, 'error', 'bad_number'); end if;
  return jsonb_build_object('ok', true, 'lead_id', v_lead.id, 'caller_id', auth.uid(),
    'to', v_to, 'telecmi_user_id', v_agent.telecmi_user_id, 'call_mode', v_agent.call_mode, 'callerid', v_agent.callerid);
end; $fn$;
revoke all on function public.calling_telecmi_prepare(jsonb) from public, anon;
grant execute on function public.calling_telecmi_prepare(jsonb) to authenticated;

create or replace function public.calling_telecmi_log_attempt(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare v_lead public.calling_leads; v_admin boolean := public.is_admin(); v_id uuid; v_agent text;
begin
  if not (v_admin or public.is_caller()) then raise exception 'forbidden' using errcode = '42501'; end if;
  select * into v_lead from public.calling_leads where id = nullif(p->>'lead_id','')::uuid and not is_trashed;
  if not found then return jsonb_build_object('ok', false, 'error', 'lead_not_found'); end if;
  if not v_admin and v_lead.assigned_to is distinct from auth.uid() then return jsonb_build_object('ok', false, 'error', 'not_your_lead'); end if;
  select telecmi_user_id into v_agent from public.calling_telecmi_agents where user_id = auth.uid();
  insert into public.calling_call_events (lead_id, caller_id, direction, to_phone, telecmi_agent, request_id, status)
    values (v_lead.id, auth.uid(), 'outbound', public.calling_dial(v_lead.phone), v_agent, nullif(p->>'request_id',''), 'initiated')
    returning id into v_id;
  update public.calling_leads set call_count = call_count + 1, last_called_at = now() where id = v_lead.id;
  return jsonb_build_object('ok', true, 'event_id', v_id);
end; $fn$;
revoke all on function public.calling_telecmi_log_attempt(jsonb) from public, anon;
grant execute on function public.calling_telecmi_log_attempt(jsonb) to authenticated;

create or replace function public.calling_set_telecmi_agent(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare v_uid uuid := nullif(p->>'user_id','')::uuid; v_tid text := nullif(btrim(p->>'telecmi_user_id'),'');
        v_mode text := coalesce(nullif(p->>'call_mode',''), 'mobile'); v_cid text := nullif(btrim(p->>'callerid'),'');
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'missing_user_id'); end if;
  if not exists (select 1 from public.user_roles where user_id = v_uid and role::text = 'caller') then
    return jsonb_build_object('ok', false, 'error', 'not_a_caller');
  end if;
  if v_tid is null then return jsonb_build_object('ok', false, 'error', 'missing_telecmi_user_id'); end if;
  if v_mode not in ('mobile', 'softphone') then return jsonb_build_object('ok', false, 'error', 'bad_call_mode'); end if;
  if v_cid is not null and v_cid !~ '^[0-9]{6,15}$' then return jsonb_build_object('ok', false, 'error', 'bad_callerid'); end if;
  insert into public.calling_telecmi_agents (user_id, telecmi_user_id, call_mode, callerid, active, updated_by)
    values (v_uid, v_tid, v_mode, v_cid, coalesce((p->>'active')::boolean, true), auth.uid())
    on conflict (user_id) do update set telecmi_user_id = excluded.telecmi_user_id, call_mode = excluded.call_mode,
      callerid = excluded.callerid, active = excluded.active, updated_at = now(), updated_by = auth.uid();
  return jsonb_build_object('ok', true);
end; $fn$;
revoke all on function public.calling_set_telecmi_agent(jsonb) from public, anon;
grant execute on function public.calling_set_telecmi_agent(jsonb) to authenticated;

create or replace function public.calling_telecmi_ingest(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  v_cmiuid text := nullif(p->>'cmiuid',''); v_agent text := nullif(p->>'agent','');
  v_to text := nullif(regexp_replace(coalesce(p->>'to',''), '\D', '', 'g'), '');
  v_to10 text := public.phone10(coalesce(p->>'to','')); v_from text := nullif(p->>'from','');
  v_dur int := nullif(p->>'duration','')::int; v_billed int := nullif(p->>'billedsec','')::int;
  v_file text := nullif(p->>'filename',''); v_rec boolean := coalesce((p->>'record') = 'true', false);
  v_ans timestamptz := case when (p->>'time') ~ '^[0-9]+$' then to_timestamp((p->>'time')::bigint / 1000.0) else null end;
  v_status text := case when coalesce(v_billed,0) > 0 then 'completed' when v_dur is not null then 'missed' else 'completed' end;
  v_recurl text := case when v_rec and v_file is not null then '/api/calling/recording/' || v_file else null end;
  v_lead uuid; v_caller uuid; v_id uuid;
begin
  select user_id into v_caller from public.calling_telecmi_agents where telecmi_user_id = v_agent;
  select id into v_lead from public.calling_leads
    where v_to10 is not null and length(v_to10) = 10 and phone10 = v_to10
    order by (assigned_to is not distinct from v_caller) desc, updated_at desc limit 1;

  if v_cmiuid is not null then
    update public.calling_call_events set status = v_status, duration = coalesce(v_dur, duration), billedsec = coalesce(v_billed, billedsec),
        recording_file = coalesce(v_file, recording_file), recording_url = coalesce(v_recurl, recording_url), answered_at = coalesce(v_ans, answered_at),
        from_did = coalesce(v_from, from_did), telecmi_agent = coalesce(v_agent, telecmi_agent),
        lead_id = coalesce(lead_id, v_lead), caller_id = coalesce(caller_id, v_caller), raw = p
      where telecmi_cmiuid = v_cmiuid returning id into v_id;
  end if;
  if v_id is null then
    update public.calling_call_events set telecmi_cmiuid = v_cmiuid, status = v_status, duration = v_dur, billedsec = v_billed,
        recording_file = v_file, recording_url = v_recurl, answered_at = v_ans, from_did = v_from,
        lead_id = coalesce(lead_id, v_lead), caller_id = coalesce(caller_id, v_caller), raw = p
      where id = (select e.id from public.calling_call_events e
                   where e.status = 'initiated' and e.to_phone10 = v_to10
                     and (v_caller is null or e.caller_id is not distinct from v_caller)
                     and e.created_at > now() - interval '6 hours'
                   order by e.created_at desc limit 1)
      returning id into v_id;
  end if;
  if v_id is null then
    insert into public.calling_call_events (lead_id, caller_id, direction, to_phone, from_did, telecmi_agent,
        telecmi_cmiuid, status, duration, billedsec, recording_file, recording_url, answered_at, raw)
      values (v_lead, v_caller, 'outbound', v_to, v_from, v_agent, v_cmiuid, v_status, v_dur, v_billed, v_file, v_recurl, v_ans, p)
      returning id into v_id;
  end if;

  if v_lead is not null then
    update public.calling_leads set last_called_at = greatest(coalesce(last_called_at, v_ans, now()), coalesce(v_ans, now())) where id = v_lead;
  end if;
  return jsonb_build_object('ok', true, 'event_id', v_id, 'matched_lead', v_lead is not null, 'matched_caller', v_caller is not null);
end; $fn$;
revoke all on function public.calling_telecmi_ingest(jsonb) from public, anon, authenticated;

drop index if exists public.calling_telecmi_agents_tid;
drop function if exists public.calling__int(text);
drop function if exists public.calling__uuid(text);
