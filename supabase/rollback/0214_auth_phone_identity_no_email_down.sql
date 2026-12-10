-- Rollback of 0214: the trigger is dropped first, then every e-mail the clean-up removed is put back into its phone
-- identity from public.auth_identity_email_removed, then the function and the backup table are dropped.
-- This brings the hidden e-mail locks back exactly as they were before 0214 (see the migration header).
-- Phone identities created while 0214 was live never stored an e-mail, so there is nothing to put back for them.

drop trigger if exists trg_phone_identity_no_email on auth.identities;

update auth.identities i
   set identity_data = i.identity_data || jsonb_build_object('email', b.email)
  from public.auth_identity_email_removed b
 where i.id = b.identity_id
   and i.provider = 'phone'
   and not (i.identity_data ? 'email');

drop function if exists public.auth__phone_identity_no_email();
drop table if exists public.auth_identity_email_removed;
