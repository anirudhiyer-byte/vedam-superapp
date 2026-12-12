-- 0232 · Referral Program — hardening found in the Phase 1 security review (before any screen is built on it).
-- STAGING FIRST; production only with the owner's OK. Feature stays OFF (referral_live = off).
--
-- Gaps closed:
--   G1  No limit on invite ATTEMPTS. Only created invites were capped, so a referrer could try any number of phone
--       numbers and read "FRIEND_NOT_NEW" to learn who is already a Vedam lead (and load the database doing it).
--       → every call to referral_create_invite now counts on PeerPath's private limiter (pp_rate_hit, 0033):
--         20 attempts an hour and 40 a day per user → RATE_LIMITED.
--   G2  No record of refused attempts, so abuse could not be seen.
--       → referral_invite_attempts: one row per call (user, answer code, invite id). 90-day cleanup by pg_cron.
--   G3  The friend's name goes into a message Vedam sends (Phase 3). "Claim prize at evil.com" was accepted, so Vedam's
--       own WhatsApp / e-mail could be made to carry someone's link.
--       → a dot must be followed by a space or end the name ("A. Kumar" yes, "evil.com" no); no underscore; no hidden
--         or direction-changing characters (zero-width U+200B–200F, bidi U+202A–202E, U+2060–2069, U+FEFF; the
--         class is built with chr() so this file itself holds no hidden character); at most 60 characters.
--   G4  Blocking a referrer could miss an invite being created at the same moment.
--       → referral_admin_set_referrer takes the same per-referrer lock as invite creation first.
--
-- How: the two 0231 functions are RENAMED to private cores (body untouched, no client access) and thin public
-- functions with the old names and grants wrap them. So 0231's logic is not edited, and the rollback is a rename back.
--   referral_create_invite(jsonb)       → core referral__invite_core(jsonb)
--   referral_admin_set_referrer(jsonb)  → core referral__set_referrer_core(jsonb)
-- Cost: +2 primary-key upserts (limiter) and +1 insert (log) per attempt: O(log n).
--
-- Rollback: supabase/rollback/0232_referral_hardening_down.sql

-- ── 1. attempt log ────────────────────────────────────────────────────────────
create table if not exists public.referral_invite_attempts (
  id         bigint generated always as identity primary key,
  user_id    uuid,                 -- auth.uid() of the caller (null = route-level block before login)
  ip         text,                 -- route rows only (trusted Vercel IP); for forensics
  code       text not null check (char_length(code) <= 40),
  invite_id  uuid,                 -- set when code = OK
  source     text not null default 'db' check (source in ('db', 'route')),
  created_at timestamptz not null default now()
);
create index if not exists referral_invite_attempts_created_idx on public.referral_invite_attempts (created_at desc);
create index if not exists referral_invite_attempts_user_idx on public.referral_invite_attempts (user_id, created_at desc);
alter table public.referral_invite_attempts enable row level security;
revoke all on table public.referral_invite_attempts from public, anon, authenticated;
grant select, insert on table public.referral_invite_attempts to service_role;
comment on table public.referral_invite_attempts is
  'Every referral invite attempt, allowed or refused. source=route rows are per-IP blocks logged by /api/referral/invite.';

-- ── 2. invite creation: limiter + stricter name + log around the 0231 core ───────────
alter function public.referral_create_invite(jsonb) rename to referral__invite_core;
revoke all on function public.referral__invite_core(jsonb) from public, anon, authenticated;

create or replace function public.referral_create_invite(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_res jsonb; v_name text; v_ok boolean;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;

  -- G1: attempts, not only created invites (nested ifs: the daily bucket is only hit when the hourly one allows)
  v_ok := public.pp_rate_hit('ref_invite:u:h:' || v_uid::text, 20, 3600);
  if v_ok then v_ok := public.pp_rate_hit('ref_invite:u:d:' || v_uid::text, 40, 86400); end if;

  if not v_ok then
    v_res := jsonb_build_object('ok', false, 'code', 'RATE_LIMITED');
  else
    -- G3: stricter than the core's own name check (same trimming as the core)
    if jsonb_typeof(p) = 'object' and jsonb_typeof(p->'friend_name') = 'string' then
      v_name := btrim(regexp_replace(p->>'friend_name', '\s+', ' ', 'g'));
    end if;
    if v_name is not null and (char_length(v_name) > 60
                               or v_name ~ '\.[^[:space:]]'
                               or v_name ~ ('[_' || chr(8203) || '-' || chr(8207) || chr(8234) || '-' || chr(8238)
                                             || chr(8288) || '-' || chr(8297) || chr(65279) || ']')) then
      v_res := jsonb_build_object('ok', false, 'code', 'BAD_NAME');
    else
      v_res := public.referral__invite_core(p);
    end if;
  end if;

  -- G2: one row per attempt (no contact details are stored here)
  insert into public.referral_invite_attempts (user_id, code, invite_id)
  values (v_uid, left(coalesce(v_res->>'code', 'SERVER'), 40), nullif(v_res->>'invite_id', '')::uuid);
  return v_res;
end; $fn$;
revoke all on function public.referral_create_invite(jsonb) from public, anon;
grant execute on function public.referral_create_invite(jsonb) to authenticated;

-- ── 3. block / unblock: same per-referrer lock as invite creation (G4) ────────────────
alter function public.referral_admin_set_referrer(jsonb) rename to referral__set_referrer_core;
revoke all on function public.referral__set_referrer_core(jsonb) from public, anon, authenticated;

create or replace function public.referral_admin_set_referrer(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_uid uuid;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  begin v_uid := (p->>'user_id')::uuid; exception when others then return jsonb_build_object('ok', false, 'error', 'bad_user_id'); end;
  if v_uid is not null then
    perform pg_advisory_xact_lock(hashtextextended('referral:referrer:' || v_uid::text, 0));
  end if;
  return public.referral__set_referrer_core(p);   -- checks admin again and does the work (0231)
end; $fn$;
revoke all on function public.referral_admin_set_referrer(jsonb) from public, anon;
grant execute on function public.referral_admin_set_referrer(jsonb) to authenticated;

-- ── 4. cleanup (limiter rows are already removed by pp_cleanup_logs, 0035) ─────────────
create or replace function public.referral__cleanup_logs()
returns integer language plpgsql security definer set search_path to '' as $fn$
declare n int;
begin
  delete from public.referral_invite_attempts where created_at < now() - interval '90 days';
  get diagnostics n = row_count;
  return n;
end; $fn$;
revoke all on function public.referral__cleanup_logs() from public, anon, authenticated, service_role;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('referral-log-cleanup', '29 3 * * *', 'select public.referral__cleanup_logs()');
  else
    raise notice 'pg_cron is not installed: run select public.referral__cleanup_logs() daily some other way';
  end if;
end $$;
