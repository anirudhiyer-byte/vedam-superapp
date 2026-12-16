-- 0249 · VSAT counselling planner: a row whose student has no Online / Offline mode says so before Send.
--
-- Found on production (16 Dec 2026): rows for Aparajita, Yashika and Priyal showed "Not sent" with Send working, and only
-- after "Yes, send" did the database refuse them (MODE_NOT_CHOSEN, vsat__cs_schedule since 0184). The planner
-- (vsat_counselling_plan, 0145) never looked at the mode, so the row looked ready. Now a complete draft for a student with
-- no counselling_mode is a 'problem' row with MODE_NOT_CHOSEN: the row shows "Set mode first" and Send leaves it out
-- ("1 has a problem"), like SLOT_IN_PAST / CLASH. Send itself is unchanged (it still refuses it on its own).
--
--   vsat_counselling_plan   (0145 body) + one check: application_manager.counselling_mode is null → MODE_NOT_CHOSEN
--
-- Rollback: supabase/rollback/0249_vsat_counselling_plan_mode_down.sql
-- Tests:    supabase/tests/vsat_counselling_plan_mode.test.sql

create or replace function public.vsat_counselling_plan(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare ids text[]; app text; vp public.vsat_pipeline; cur public.counselling_assignments; d public.vsat_counselling_drafts;
        has_row boolean; live boolean; done boolean; ok_stage boolean; has_draft boolean; dur int; c record;
        st text; prob text; cw jsonb; out jsonb := '[]'::jsonb;
begin
  if auth.uid() is null then raise exception 'NOT_SIGNED_IN' using errcode = '42501'; end if;
  if not public.vsat__can_manage(null) then raise exception 'FORBIDDEN' using errcode = '42501'; end if;
  perform public.vsat__check_keys(p, array['application_ids']);
  ids := public.vsat__iv_ids(p, 100);

  foreach app in array ids loop
    begin
      vp := public.vsat__iv_managed(app);
    exception when others then
      continue;   -- not in the pipeline / another campus: nothing about it is returned
    end;
    select * into cur from public.counselling_assignments a where a.application_id = app and a.attempt_no = vp.attempt_no;
    has_row := found;
    live := has_row and cur.cancelled_at is null and cur.slot_datetime is not null and cur.counsellor_id is not null;
    done := has_row and cur.submitted_at is not null;
    ok_stage := vp.stage in ('pi_cleared', 'counselling_scheduled') and vp.status <> 'not_selected';
    select * into d from public.vsat_counselling_drafts x where x.application_id = app and x.attempt_no = vp.attempt_no;
    has_draft := found;
    prob := null; cw := null;

    if not has_draft then
      st := case when done or not ok_stage then 'locked' when live then 'booked' else 'empty' end;
    else
      prob := case when done then 'ALREADY_COUNSELLED' when not ok_stage then 'WRONG_STAGE' end;
      if prob is null and (d.counsellor_id is null or d.slot_datetime is null) then
        st := 'incomplete';
      else
        -- vsat_counselling_plan_mode (16 Dec 2026): Send refuses a student with no Online / Offline mode (MODE_NOT_CHOSEN in
        -- vsat__cs_schedule), so say it on the row before Send instead of only after "Yes, send"
        if prob is null and not exists (select 1 from public.application_manager am
                                         where am.application_id = app and am.counselling_mode is not null) then
          prob := 'MODE_NOT_CHOSEN';
        end if;
        if prob is null and d.slot_datetime < now() then prob := 'SLOT_IN_PAST'; end if;
        if prob is null and not exists (select 1 from public.vsat_team t where t.user_id = d.counsellor_id and t.role = 'counsellor' and t.active) then
          prob := 'NOT_A_COUNSELLOR';
        end if;
        if prob is null then
          dur := case when live then cur.duration_min else 30 end;
          select * into c from public.vsat__cs_eff_busy(d.counsellor_id, d.slot_datetime, dur, array[app]);
          if found then
            prob := 'CLASH';
            -- who it clashes with, only when this person may see that student (else just "another student")
            select case when public.vsat__can_manage(public.vsat__campus_key(am.campus_applied))
                        then jsonb_build_object('application_id', am.application_id, 'name', am.registered_name) end
              into cw from public.application_manager am where am.application_id = c.clash_app;
            cw := coalesce(cw, jsonb_build_object('application_id', null, 'name', null));
          end if;
        end if;
        st := case when prob is not null then 'problem' when live then 'changed' else 'ready' end;
      end if;
    end if;

    out := out || jsonb_build_array(jsonb_build_object(
      'application_id', app, 'attempt_no', vp.attempt_no, 'state', st, 'problem', prob, 'clash_with', cw,
      'booked', case when live then jsonb_build_object('counsellor_id', cur.counsellor_id, 'slot', cur.slot_datetime,
                                                       'duration_min', cur.duration_min, 'meet_mode', cur.meet_mode) end,
      'draft', case when has_draft then jsonb_build_object('counsellor_id', d.counsellor_id, 'slot', d.slot_datetime,
                                                           'updated_at', d.updated_at) end));
  end loop;
  return out;
end $$;

revoke all on function public.vsat_counselling_plan(jsonb) from public, anon;
grant execute on function public.vsat_counselling_plan(jsonb) to authenticated;
