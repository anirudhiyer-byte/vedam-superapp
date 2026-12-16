-- 0252 down · puts the VSAT stage emails back as they were before 0252.
--
--   · the wording (title, subject, body) of interview_invite, pi_cleared, counselling_invite, offer_released and the two
--     offer reminders comes back from vsat_comm_steps_backup_0252 (exactly what was there, even text edited in the panel)
--   · the four new steps go (offer_released_gurugram, vsat_cleared, vsat_not_cleared, pi_not_cleared), and with them the
--     queued email jobs of the three new stages (their emails no longer exist)
--   · vsat_stage_notices_claim (0184 body) and vsat__on_stage_notice (0173 body) come back
--
-- Rolling back: the app first (the older code only knows PI cleared and one offer step), then this file.

-- ── 1. the functions ─────────────────────────────────────────────────────────────────────────────────────────────────
create or replace function public.vsat_stage_notices_claim(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare lim int; ids text[]; claimed uuid[];
begin
  p := coalesce(p, '{}'::jsonb);
  perform public.vsat__check_keys(p, array['limit', 'application_ids']);
  lim := coalesce(public.vsat__num(p, 'limit', 1, 100, false), 20)::int;
  if p ? 'application_ids' then ids := public.vsat__iv_ids(p, 200); end if;

  update public.vsat_stage_notices sn
     set notify_status = 'skipped', notify_detail = jsonb_build_object('why', 'not_current'), notified_at = now(), notify_claimed_at = null
   where sn.notify_status in ('pending', 'failed')
     and not exists (select 1 from public.vsat_pipeline vp
                      where vp.application_id = sn.application_id and vp.attempt_no = sn.attempt_no
                        and vp.stage = sn.stage and vp.status = 'active');

  with cand as (
    select sn.id
      from public.vsat_stage_notices sn
     where (sn.notify_status = 'pending' or (sn.notify_status = 'sending' and sn.notify_claimed_at < now() - interval '10 minutes'))
       and sn.notify_attempts < 5
       and (ids is null or sn.application_id = any(ids))
     order by sn.created_at
     limit lim
       for update of sn skip locked
  ), upd as (
    update public.vsat_stage_notices sn
       set notify_status = 'sending', notify_claimed_at = now(), notify_attempts = sn.notify_attempts + 1
      from cand
     where sn.id = cand.id
    returning sn.id
  )
  select array_agg(upd.id) into claimed from upd;

  if claimed is null then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', sn.id, 'stage', sn.stage, 'attempts', sn.notify_attempts,
             'sent_to', coalesce(sn.notify_detail->'sent_to', '[]'::jsonb),
             'student', jsonb_build_object('name', am.registered_name, 'email', am.registered_email, 'lead_id', am.lead_id,
                                           'application_no', coalesce(am.application_no::text, am.application_id),
                                           'campus', public.vsat__campus_key(am.campus_applied)),
             -- vsat_counselling_phase4: the offline counselling dates of the student's campus, from today on
             'offline_dates', (select coalesce(jsonb_agg(jsonb_build_object('date', d.on_date, 'note', d.note) order by d.on_date), '[]'::jsonb)
                                 from public.vsat_offline_counselling_dates d
                                where d.removed_at is null and d.campus = public.vsat__campus_key(am.campus_applied)
                                  and d.on_date >= (now() at time zone 'Asia/Kolkata')::date))
             order by sn.created_at)
      from public.vsat_stage_notices sn
      join public.application_manager am on am.application_id = sn.application_id
     where sn.id = any(claimed)), '[]'::jsonb);
end $$;

revoke all on function public.vsat_stage_notices_claim(jsonb) from public, anon, authenticated;
grant execute on function public.vsat_stage_notices_claim(jsonb) to service_role;

create or replace function public.vsat__on_stage_notice()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if new.stage = 'pi_cleared' and new.status = 'active'
     and (old.stage is distinct from new.stage or old.status is distinct from new.status) then
    insert into public.vsat_stage_notices (application_id, attempt_no, stage, actor_id)
    values (new.application_id, new.attempt_no, 'pi_cleared', new.stage_changed_by)
    on conflict (application_id, attempt_no, stage) do nothing;
  end if;
  return null;
end $$;

revoke all on function public.vsat__on_stage_notice() from public, anon, authenticated;

-- ── 2. the stage-email queue: PI cleared only ────────────────────────────────────────────────────────────────────────
delete from public.vsat_stage_notices where stage in ('vsat_cleared', 'vsat_not_cleared', 'pi_not_cleared');
alter table public.vsat_stage_notices drop constraint if exists vsat_stage_notices_stage_check;
alter table public.vsat_stage_notices add constraint vsat_stage_notices_stage_check check (stage in ('pi_cleared'));

-- ── 3. the steps ─────────────────────────────────────────────────────────────────────────────────────────────────────
do $$
begin
  if to_regclass('public.vsat_comm_steps_backup_0252') is null then
    raise exception 'vsat_comm_steps_backup_0252 is missing: the old wording cannot be restored from it';
  end if;
end $$;

delete from public.vsat_comm_steps where step_key in ('offer_released_gurugram', 'vsat_cleared', 'vsat_not_cleared', 'pi_not_cleared');

update public.vsat_comm_steps s
   set title = b.title, email_subject = b.email_subject, email_body = b.email_body, updated_at = now(), updated_by = 'rollback 0252'
  from public.vsat_comm_steps_backup_0252 b
 where b.step_key = s.step_key;

alter table public.vsat_comm_steps drop constraint if exists vsat_comm_steps_step_key_check;
alter table public.vsat_comm_steps add constraint vsat_comm_steps_step_key_check check (step_key in (
  'first_half', 'application_started', 'payment_reminder_24h', 'payment_confirmed',
  'interview_invite', 'interview_rescheduled', 'interview_cancelled',
  'interviewer_invite', 'interviewer_rescheduled', 'interviewer_cancelled',
  'offer_released',
  'counselling_invite', 'counselling_rescheduled', 'counselling_cancelled',
  'counsellor_invite', 'counsellor_rescheduled', 'counsellor_cancelled',
  'offer_reminder', 'offer_lapsed', 'pi_cleared',
  'offer_reminder_1', 'offer_reminder_2'));

drop table public.vsat_comm_steps_backup_0252;
