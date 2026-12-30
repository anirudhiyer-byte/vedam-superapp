-- Rollback of 0280_partner_repush_update — STAGING first; production only with the owner's OK. Safe to run twice.
--
-- 1. Puts back the values the re-push update wrote (newest first), but only where the value is still the one
--    it wrote. A value somebody changed afterwards (the student, a counsellor) is left alone.
-- 2. Drops the five new functions, the log table and the index. Nothing that existed before 0280 is changed.
--
-- Limit: a LOGIN mobile / e-mail that was changed goes through the Auth admin API and is not undone here.
--        For those rows the profile keeps the login value. Before you run this on production, save the list:
--          select lead_id, external_id, login, created_at from public.partner_lead_updates
--           where login->>'mobile' = 'changed' or login->>'email' = 'changed';
-- Deploy order on a rollback: revert the app first (the route calls these functions), then run this file.
-- No begin/commit: run as one statement batch.

do $$
declare r record; c jsonb;
begin
  if to_regclass('public.partner_lead_updates') is null then return; end if;
  for r in select * from public.partner_lead_updates order by created_at desc, id desc loop
    c := r.changed;
    if c ? 'name' then
      update public.lead_manager set registered_name = c->'name'->>'from'
       where lead_id = r.lead_id and registered_name is not distinct from c->'name'->>'to';
      update public.profiles set full_name = c->'name'->>'profile_from'
       where id = r.lead_id and full_name is not distinct from c->'name'->>'to';
    end if;
    if c ? 'stream' then
      update public.lead_manager set class_12_stream = c->'stream'->>'from'
       where lead_id = r.lead_id and class_12_stream is not distinct from c->'stream'->>'to';
      update public.profiles set stream = c->'stream'->>'profile_from', stream_other = c->'stream'->>'profile_other_from'
       where id = r.lead_id and stream is not distinct from c->'stream'->>'profile_to'
         and stream_other is not distinct from c->'stream'->>'profile_other_to';
    end if;
    if c ? 'email' then
      update public.lead_manager set registered_email = c->'email'->>'from'
       where lead_id = r.lead_id and registered_email is not distinct from c->'email'->>'to';
      if (c->'email'->>'profile_written')::boolean and r.login->>'email' is distinct from 'changed' then
        update public.profiles set email = c->'email'->>'profile_from'
         where id = r.lead_id and email is not distinct from c->'email'->>'to';
      end if;
    end if;
    if c ? 'mobile' then
      update public.lead_manager set registered_mobile = c->'mobile'->>'from'
       where lead_id = r.lead_id and registered_mobile is not distinct from c->'mobile'->>'to';
      if (c->'mobile'->>'profile_written')::boolean and r.login->>'mobile' is distinct from 'changed' then
        update public.profiles set phone = c->'mobile'->>'profile_from'
         where id = r.lead_id and phone is not distinct from c->'mobile'->>'profile_to';
      end if;
    end if;
    if c ? 'parent_name' then
      update public.lead_manager set parent_name = c->'parent_name'->>'from'
       where lead_id = r.lead_id and parent_name is not distinct from c->'parent_name'->>'to';
    end if;
    if c ? 'parent_mobile' then
      update public.lead_manager set parent_phone = c->'parent_mobile'->>'from'
       where lead_id = r.lead_id and parent_phone is not distinct from c->'parent_mobile'->>'to';
    end if;
  end loop;
end $$;

drop function if exists public.partner_repush_pending(int, int, boolean);
drop function if exists public.partner_login_result(uuid, text, text);
drop function if exists public.partner_apply_update(uuid, uuid, text, boolean);
drop function if exists public.partner_lead_owner(text, text);
drop function if exists public.partner__p10(text);
drop table if exists public.partner_lead_updates;
drop index if exists public.partner_leads_external_idx;
