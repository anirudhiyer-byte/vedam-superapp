-- 0214 · Auth · a phone identity never holds an e-mail (removes the hidden lock behind "This email already has an account")
--
-- Why (production, 9 Dec 2026): a student who signed up with a phone could not verify the e-mail in the "Complete your
-- profile" popup. Supabase Auth answered 422 email_exists five times and no OTP was sent, although no account had that
-- e-mail as its login e-mail and our own check (signup_conflict, 0006) said the e-mail was free.
--
-- Cause: every phone signup sends the typed e-mail in the signup metadata (register-form, VSAT overlay). Supabase Auth
-- copies that metadata into the PHONE identity (auth.identities.identity_data), and identities.email is a generated
-- column over identity_data->>'email'. When Auth checks whether an e-mail is taken it looks in auth.identities first,
-- then in auth.users. So an e-mail that was only typed, never verified, locks itself for every other account, for good:
-- it stays in the phone identity even after that account verifies a different e-mail. 0006 assumed such an e-mail
-- becomes free; in Auth it did not. Production on 9 Dec: 53 accounts carried a stale e-mail this way and 15 students
-- were stuck behind one (they can never verify their e-mail, so profile_completed can never become true).
--
-- Fix (one rule, kept in the database so no client can bring the lock back):
--   1. Trigger trg_phone_identity_no_email on auth.identities (before insert or update, only when the row is a phone
--      identity that carries an 'email' key): removes that key. Every other key stays (sub, phone, full_name, …).
--      E-mail / OAuth identities are never touched, so a VERIFIED e-mail is still protected by its e-mail identity
--      and by auth.users.email.
--   2. One-time clean-up of the phone identities that already hold an e-mail. The removed values are kept in
--      public.auth_identity_email_removed (RLS on, no policies, no grants) so the rollback can put them back exactly.
-- After this, an e-mail is taken only while it is an account's login e-mail, which is what signup_conflict (0006)
-- already assumes. The two checks agree again.
--
-- Complexity: the trigger's WHEN clause is two O(1) checks on the new row; the function runs only for a phone identity
-- that arrives with an e-mail (once per signup). The clean-up is one pass over the phone identities.
-- NOT changed: auth.users, profiles, raw_user_meta_data (the typed e-mail still reaches profiles through
-- handle_new_user), signup_conflict, find_signup_ghosts, any app code, any grant on an existing object.
--
-- Rollback: supabase/rollback/0214_auth_phone_identity_no_email_down.sql (drops the trigger, puts the e-mails back
--           from the backup table, drops the function and the table; this brings the hidden locks back)
-- Tests:    supabase/tests/auth_phone_identity_no_email.test.sql

-- 1. backup of what the clean-up removes (needed only by the rollback)
create table if not exists public.auth_identity_email_removed (
  identity_id uuid primary key,
  user_id     uuid not null,
  email       text not null,
  removed_at  timestamptz not null default now()
);
alter table public.auth_identity_email_removed enable row level security;
revoke all on table public.auth_identity_email_removed from public, anon, authenticated;

-- 2. the rule
create or replace function public.auth__phone_identity_no_email()
returns trigger
language plpgsql
set search_path to ''
as $fn$
begin
  -- A phone identity proves a phone number, nothing else. An e-mail in it is only what the person typed at signup.
  new.identity_data := new.identity_data - 'email';
  return new;
end
$fn$;

revoke all on function public.auth__phone_identity_no_email() from public, anon, authenticated;
-- the Auth service writes auth.identities as supabase_auth_admin
grant execute on function public.auth__phone_identity_no_email() to supabase_auth_admin;

drop trigger if exists trg_phone_identity_no_email on auth.identities;
create trigger trg_phone_identity_no_email
  before insert or update on auth.identities
  for each row
  when (new.provider = 'phone' and new.identity_data ? 'email')
  execute function public.auth__phone_identity_no_email();

-- 3. one-time clean-up (backup first; the update goes through the trigger above, the SET is written out anyway)
insert into public.auth_identity_email_removed (identity_id, user_id, email)
select i.id, i.user_id, i.identity_data->>'email'
  from auth.identities i
 where i.provider = 'phone' and i.identity_data ? 'email' and i.identity_data->>'email' is not null
on conflict (identity_id) do nothing;

update auth.identities
   set identity_data = identity_data - 'email'
 where provider = 'phone' and identity_data ? 'email';
