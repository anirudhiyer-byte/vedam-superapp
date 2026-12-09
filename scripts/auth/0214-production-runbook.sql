-- 0214 · production runbook (Auth: a phone identity never holds an e-mail)
-- Run each step in the PRODUCTION SQL editor, in order. Steps 1, 3 and 4 are read-only.
-- Staging (kyhakenhbgcissmaacws) already has 0214 and passed every check below on 9 Dec 2026
-- (17/17 tests in supabase/tests/auth_phone_identity_no_email.test.sql; down -> same md5 as before -> up).
-- No e-mail, phone or name of a real person belongs in this file.

-- ═══ STEP 1 · before (read-only) — STOP if identity_triggers is not 'none' or preflight is not 'true · HEALTHY…' ═══
-- Write down phone_with_email: step 3 must show the same number as backup_rows.
select (select count(*) from auth.identities where provider = 'phone' and identity_data ? 'email')            as phone_with_email,
       (select coalesce(string_agg(tgname, ','), 'none') from pg_trigger
         where tgrelid = 'auth.identities'::regclass and not tgisinternal)                                    as identity_triggers,
       to_regclass('public.auth_identity_email_removed') is not null                                          as backup_table_exists,
       (select ok::text || ' · ' || detail from public.preflight_signup_test())                               as preflight;

-- ═══ STEP 2 · apply ═══
-- Paste and run the whole file supabase/migrations/0214_auth_phone_identity_no_email.sql.

-- ═══ STEP 3 · after (read-only) — every value must match ═══
--   phone_with_email = 0 · backup_rows = phone_with_email of step 1 · identity_triggers = trg_phone_identity_no_email
--   fn_ok = true · trg_ok = true · fn_acl has supabase_auth_admin=X and no "=X" (public) entry · preflight healthy
select (select count(*) from auth.identities where provider = 'phone' and (email is not null or identity_data ? 'email')) as phone_with_email,
       (select count(*) from public.auth_identity_email_removed)                                              as backup_rows,
       (select coalesce(string_agg(tgname, ','), 'none') from pg_trigger
         where tgrelid = 'auth.identities'::regclass and not tgisinternal)                                    as identity_triggers,
       (select md5(pg_get_functiondef(p.oid)) = '1c7b42a3e1a52be41da9a26a4f975400' from pg_proc p
         where p.pronamespace = 'public'::regnamespace and p.proname = 'auth__phone_identity_no_email')       as fn_ok,
       (select md5(pg_get_triggerdef(t.oid)) = '5cb99c46fea4739d4b8b5728005ccc91' from pg_trigger t
         where t.tgname = 'trg_phone_identity_no_email')                                                      as trg_ok,
       (select p.proacl::text from pg_proc p
         where p.pronamespace = 'public'::regnamespace and p.proname = 'auth__phone_identity_no_email')       as fn_acl,
       (select ok::text || ' · ' || detail from public.preflight_signup_test())                               as preflight;

-- ═══ STEP 4 · the students (read-only) — run it in step 1 too ═══
-- A profile whose e-mail is not verified yet, and what Supabase Auth would answer when it asks for the code:
--   stuck_hidden_lock       another account's PHONE identity holds the e-mail (the bug).  Before: 15 on 9 Dec. After: 0.
--   blocked_by_real_account the e-mail is another account's login e-mail / e-mail identity (a real duplicate person,
--                           or a wrong e-mail). 5 on 9 Dec; 0214 does not change these and must not.
select count(*) filter (where hidden and not taken) as stuck_hidden_lock,
       count(*) filter (where taken)                as blocked_by_real_account
  from (select exists (select 1 from auth.identities i
                        where i.email = lower(p.email) and i.user_id <> p.id and i.provider = 'phone')        as hidden,
               (exists (select 1 from auth.users u where lower(u.email) = lower(p.email) and u.id <> p.id)
                or exists (select 1 from auth.identities i
                            where i.email = lower(p.email) and i.user_id <> p.id and i.provider <> 'phone'))  as taken
          from public.profiles p
         where p.email is not null and coalesce(p.email_verified, false) = false) x;

-- ═══ STEP 5 · live check ═══
-- One new signup on one.vedam.org with a phone (register page): the account is created and Part 2 sends the e-mail
-- code. Then: select count(*) from auth.identities where provider = 'phone' and identity_data ? 'email';  → still 0.

-- ═══ Rollback ═══
-- Paste and run supabase/rollback/0214_auth_phone_identity_no_email_down.sql. It puts every removed e-mail back
-- (the hidden locks return) and drops the trigger, the function and the backup table.
