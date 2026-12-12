-- 0233 · Calling × TeleCMI — hardening found in the pre-go-live security review (0147 is live, flag still off).
-- STAGING FIRST; production only with the owner's OK. Nothing here switches calling on.
--
-- Gaps closed (numbers = the review's bug list):
--   B2  One bad number in a CDR ("abc", 12.5, a 30-digit time) made calling_telecmi_ingest throw, and the whole
--       call record was lost. → numbers are read through a safe helper (bad value = no value, the CDR is still stored).
--   B4  Two callers could be mapped to the same TeleCMI user id, so a CDR could be credited to the wrong caller.
--       → unique index on calling_telecmi_agents(telecmi_user_id) + a clear answer `telecmi_user_in_use`.
--   B5  request_id was stored at any length (100,000 characters accepted). → kept to the first 128 characters.
--   B6  A live event with no seconds (ringing / started) was stored as "completed". → the status is set only when
--       the seconds prove it (billed > 0 = completed, a duration with nothing billed = missed); otherwise the row
--       keeps its status (a new row starts as "initiated").
--   B7  The CDR file name went into the recording link unchecked ("../a b?.mp3"). → only names the recording route
--       itself accepts ([A-Za-z0-9._-], 1–128, not "." / "..") give a link.
--   B8  A trashed lead could win the phone match over a live lead with the same number; a lead id that is not a
--       uuid made prepare / log_attempt throw. → live leads first; a bad id answers `lead_not_found`.
--
-- Needed by B6: because a row can now stay "initiated" after it has a TeleCMI call id, "adopt a logged attempt"
-- only takes a row that has NO call id yet (else a second call to the same number could overwrite the first
-- call's id), and the final insert merges on the call id instead of failing when two events arrive together.
--
-- Not changed: tables' columns, grants, calling_dial, calling_telecmi_on, calling_lead_calls, calling_recording_ok,
-- calling_telecmi_roster. calling_telecmi_log_attempt stays callable by a signed-in caller (same ownership check).
-- Cost: every step is still one index lookup — O(log n) per webhook record; +1 index on a table of a few rows.
--
-- Rollback: supabase/rollback/0233_calling_telecmi_hardening_down.sql

-- ── 1. private helpers (no client role may call them) ─────────────────────────
-- text → whole seconds. Anything that is not a plain non-negative number (≤ 9 digits) is "no value".
create or replace function public.calling__int(p text)
returns int language plpgsql immutable set search_path to '' as $fn$
declare m text[];
begin
  m := regexp_match(p, '^\s*([0-9]{1,9})(\.[0-9]+)?\s*$');
  if m is null then return null; end if;
  return m[1]::int;
end; $fn$;
revoke all on function public.calling__int(text) from public, anon, authenticated;

-- text → uuid. Anything that is not a canonical uuid is "no value" (never throws).
create or replace function public.calling__uuid(p text)
returns uuid language plpgsql immutable set search_path to '' as $fn$
begin
  if p ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return p::uuid; end if;
  return null;
end; $fn$;
revoke all on function public.calling__uuid(text) from public, anon, authenticated;

-- ── 2. one TeleCMI user id = one caller ───────────────────────────────────────
do $$
begin
  if exists (select 1 from public.calling_telecmi_agents group by telecmi_user_id having count(*) > 1) then
    raise exception '0233 stopped: two callers share one TeleCMI user id. Fix the mapping in Admin → Calling → Callers, then run again.';
  end if;
end $$;
create unique index if not exists calling_telecmi_agents_tid on public.calling_telecmi_agents(telecmi_user_id);

-- Set / update one caller's TeleCMI mapping. { user_id, telecmi_user_id, call_mode, callerid, active }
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
  if exists (select 1 from public.calling_telecmi_agents where telecmi_user_id = v_tid and user_id <> v_uid) then
    return jsonb_build_object('ok', false, 'error', 'telecmi_user_in_use');
  end if;
  begin
    insert into public.calling_telecmi_agents (user_id, telecmi_user_id, call_mode, callerid, active, updated_by)
      values (v_uid, v_tid, v_mode, v_cid, coalesce((p->>'active')::boolean, true), auth.uid())
      on conflict (user_id) do update set telecmi_user_id = excluded.telecmi_user_id, call_mode = excluded.call_mode,
        callerid = excluded.callerid, active = excluded.active, updated_at = now(), updated_by = auth.uid();
  exception when unique_violation then
    -- two admins saving the same id at the same moment: the index decides, the loser gets the same clear answer
    return jsonb_build_object('ok', false, 'error', 'telecmi_user_in_use');
  end;
  return jsonb_build_object('ok', true);
end; $fn$;
revoke all on function public.calling_set_telecmi_agent(jsonb) from public, anon;
grant execute on function public.calling_set_telecmi_agent(jsonb) to authenticated;

-- ── 3. caller RPCs: a bad lead id is "lead_not_found", request_id is bounded ───
create or replace function public.calling_telecmi_prepare(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_lead public.calling_leads; v_agent public.calling_telecmi_agents; v_admin boolean := public.is_admin(); v_to text;
begin
  if not (v_admin or public.is_caller()) then raise exception 'forbidden' using errcode = '42501'; end if;
  if not public.calling_telecmi_on() then return jsonb_build_object('ok', false, 'error', 'disabled'); end if;
  select * into v_lead from public.calling_leads where id = public.calling__uuid(p->>'lead_id') and not is_trashed;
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
  select * into v_lead from public.calling_leads where id = public.calling__uuid(p->>'lead_id') and not is_trashed;
  if not found then return jsonb_build_object('ok', false, 'error', 'lead_not_found'); end if;
  if not v_admin and v_lead.assigned_to is distinct from auth.uid() then return jsonb_build_object('ok', false, 'error', 'not_your_lead'); end if;
  select telecmi_user_id into v_agent from public.calling_telecmi_agents where user_id = auth.uid();
  insert into public.calling_call_events (lead_id, caller_id, direction, to_phone, telecmi_agent, request_id, status)
    values (v_lead.id, auth.uid(), 'outbound', public.calling_dial(v_lead.phone), v_agent, left(nullif(p->>'request_id',''), 128), 'initiated')
    returning id into v_id;
  update public.calling_leads set call_count = call_count + 1, last_called_at = now() where id = v_lead.id;
  return jsonb_build_object('ok', true, 'event_id', v_id);
end; $fn$;
revoke all on function public.calling_telecmi_log_attempt(jsonb) from public, anon;
grant execute on function public.calling_telecmi_log_attempt(jsonb) to authenticated;

-- ── 4. webhook ingest (service role only) ─────────────────────────────────────
-- Ingest one TeleCMI CDR / live event. Revoked from EVERY client role. Tolerant: a bad number, time or file name
-- is treated as missing, an unmatched call is still stored (lead_id null).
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
