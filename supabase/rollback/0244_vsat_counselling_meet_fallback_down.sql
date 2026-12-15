-- Rollback of 0244_vsat_counselling_meet_fallback.sql: back to the 0186 body (no Zoom link → NO_ZOOM_LINK) and the
-- Zoom wording in the 4 counselling emails. Bookings already made on Google Meet stay on Google Meet.

create or replace function public.vsat__cs_schedule(p_app text, p_iid uuid, p_slot timestamptz, p_dur int, p_link text, p_auto boolean,
                                                    p_source text, p_bulk boolean)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare vp public.vsat_pipeline; cur public.counselling_assignments; nxt public.counselling_assignments; has_row boolean; live boolean;
        v_mode text; v_link text; v_kind text; v_con text; v_cmode text;
begin
  vp := public.vsat__iv_managed(p_app);
  if not exists (select 1 from public.vsat_team t where t.user_id = p_iid and t.role = 'counsellor' and t.active) then
    raise exception 'NOT_A_COUNSELLOR' using errcode = '22023';
  end if;
  if vp.stage not in ('pi_cleared', 'counselling_scheduled') or vp.status = 'not_selected' then
    raise exception 'WRONG_STAGE' using errcode = '22023';
  end if;
  select * into cur from public.counselling_assignments a where a.application_id = p_app and a.attempt_no = vp.attempt_no for update;
  has_row := found;
  live := has_row and cur.cancelled_at is null and cur.slot_datetime is not null and cur.counsellor_id is not null;
  if has_row and cur.submitted_at is not null then raise exception 'ALREADY_COUNSELLED' using errcode = '22023'; end if;
  if p_bulk and live then raise exception 'ALREADY_SCHEDULED' using errcode = '22023'; end if;
  if p_slot < now() then raise exception 'SLOT_IN_PAST' using errcode = '22023'; end if;

  -- vsat_meet_only: Google Meet only (owner's review, 24 Nov 2026). A pasted link is refused; an old booking with a
  -- pasted link moves to Google Meet the next time it is changed (its link is then replaced by the Google one).
  if p_link is not null or p_auto is false then raise exception 'BAD_VALUE: meet_link' using errcode = '22023'; end if;
  -- vsat_counselling_phase4 (owner's review): counselling invites go to online students only, and on the counsellor's
  -- own Zoom link instead of Google Meet. Offline students are counselled on campus (no invite)
  select am.counselling_mode into v_cmode from public.application_manager am where am.application_id = p_app;
  if v_cmode is null then raise exception 'MODE_NOT_CHOSEN' using errcode = '22023'; end if;
  -- vsat_counselling_offline (owner's decision, 25 Nov): an offline student's session is recorded (counsellor, offline date
  -- and time) with no invite: no Zoom, no calendar event, no email (vsat_counselling_notices_claim skips it)
  if v_cmode = 'offline' then
    v_mode := 'offline';
    v_link := null;
  else
    select z.zoom_link into v_link from public.vsat_counsellor_zoom z where z.counsellor_id = p_iid;
    if v_link is null then raise exception 'NO_ZOOM_LINK' using errcode = '22023'; end if;
    v_mode := 'zoom';
  end if;

  -- one booking at a time per counsellor, so two admins can't give the same person overlapping slots
  perform pg_advisory_xact_lock(hashtextextended('vsat_counsellor:' || p_iid::text, 0));
  if public.vsat__cs_busy_until(p_iid, p_slot, p_dur, p_app, vp.attempt_no) is not null then
    raise exception 'SLOT_TAKEN' using errcode = '23505';
  end if;

  if live and cur.counsellor_id = p_iid and cur.slot_datetime = p_slot and cur.duration_min = p_dur
     and cur.meet_mode = v_mode and cur.zoom_link is not distinct from (case when v_mode in ('manual', 'zoom') then v_link else cur.zoom_link end) then
    -- nothing changed: no new event, no email
    -- vsat_manual_stages: booking no longer moves the stage (stages are changed by hand)
    return jsonb_build_object('application_id', p_app, 'kind', null, 'slot', p_slot, 'changed', false);
  end if;

  v_kind := case when live then 'rescheduled' else 'scheduled' end;
  begin
    if has_row then
      update public.counselling_assignments a
         set counsellor_id = p_iid, slot_datetime = p_slot, duration_min = p_dur, meet_mode = v_mode,
             -- Google: keep the link of a live event (a move keeps it); it is replaced when the event changes
             zoom_link = case when v_mode = 'offline' then null when v_mode in ('manual', 'zoom') then v_link
                              when a.meet_mode = 'auto' and a.cancelled_at is null and a.calendar_event_id is not null then a.zoom_link end,
             attendance = 'scheduled', attendance_source = null, attendance_detail = null, attendance_checked_at = null,
             attendance_check_attempts = 0, attendance_set_by = null,
             reschedule_count = coalesce(a.reschedule_count, 0) + case when live then 1 else 0 end,
             version = a.version + 1, cancelled_at = null, cancelled_by = null, cancel_reason = null,
             -- Google work: make / move the event, or (own link) remove an old one
             meet_sync = case when v_mode in ('auto', 'zoom') or a.calendar_event_id is not null then 'pending' else 'none' end,
             meet_attempts = 0, meet_error = null, meet_claimed_at = null
       where a.id = cur.id
      returning * into nxt;
    else
      insert into public.counselling_assignments (application_id, attempt_no, counsellor_id, slot_datetime, duration_min, meet_mode, zoom_link,
                                                attendance, reschedule_count, version, meet_sync)
      values (p_app, vp.attempt_no, p_iid, p_slot, p_dur, v_mode, v_link, 'scheduled', 0, 1,
              case when v_mode in ('auto', 'zoom') then 'pending' else 'none' end)
      returning * into nxt;
    end if;
  exception when unique_violation then
    raise exception 'SLOT_TAKEN' using errcode = '23505';
  end;

  perform public.vsat__cs_event(nxt, v_kind, cur, null, p_source, auth.uid());
  -- vsat_manual_stages: booking no longer moves the stage (stages are changed by hand)
  return jsonb_build_object('application_id', p_app, 'kind', v_kind, 'slot', nxt.slot_datetime, 'changed', true);
end $$;

revoke all on function public.vsat__cs_schedule(text, uuid, timestamptz, int, text, boolean, text, boolean) from public, anon, authenticated;

update public.vsat_comm_steps
   set email_body = replace(email_body, '<b>Where:</b> {{meeting_place}}', '<b>Where:</b> Zoom'), updated_at = now()
 where step_key in ('counselling_invite', 'counselling_rescheduled') and email_body like '%<b>Where:</b> {{meeting_place}}%';
update public.vsat_comm_steps
   set email_body = replace(email_body, '<b>{{meeting_place}}:</b>', '<b>Zoom:</b>'), updated_at = now()
 where step_key in ('counsellor_invite', 'counsellor_rescheduled') and email_body like '%<b>{{meeting_place}}:</b>%';
