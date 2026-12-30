-- 0280 · Elevate / School Connect: a re-push with the same external_id updates the lead
--
-- Before: /api/partner/lead matched a push by phone, then e-mail, and partner_materialize only filled
-- empty fields. A lead that Elevate corrected (name, mobile, e-mail, stream, parent) kept its old values,
-- and a corrected mobile with no e-mail match made a second account.
--
-- Now:
--   * partner_lead_owner()      the account that first claimed an external_id (index lookup, O(log n)).
--   * partner_apply_update()    writes the newest push of that external_id over the old values:
--                                 name, stream          → profiles + lead_manager
--                                 mobile, e-mail        → lead_manager always
--                                 parent name / mobile  → lead_manager.parent_name / parent_phone
--                               LOGIN mobile / e-mail (auth.users, mirrored in profiles) may change only when
--                               the student has never signed in and no other account holds the new value.
--                               The function only decides; the API route makes the change through the Auth
--                               admin API. Otherwise the login is kept and logged as "held".
--   * partner_login_result()    records what the route did with the login.
--   * partner_repush_pending()  re-pushes that still have to be written (one-time catch-up, and retries).
--   * partner_lead_updates      append-only log: before → after for each field, and the login decision.
--
-- All functions: SECURITY DEFINER, search_path '', service role only. The table has RLS on and no policy.
-- Additive only: no existing function, table or column is changed. A first push behaves exactly as before
-- (partner_materialize is untouched). application_manager (the student's own application) is not touched.
-- Rollback: supabase/rollback/0280_partner_repush_update_down.sql
-- Tests:    supabase/tests/partner_repush_update.test.sql (staging only)

-- ── 1. lookup by external_id ──
create index if not exists partner_leads_external_idx
  on public.partner_leads (partner, external_id) where external_id is not null;

-- ── 2. log of updates (append-only) ──
create table if not exists public.partner_lead_updates (
  id              uuid primary key default gen_random_uuid(),
  created_at      timestamptz not null default clock_timestamp(),   -- not now(): two rows of one transaction keep their order
  partner_lead_id uuid not null,
  partner         text not null,
  external_id     text not null,
  lead_id         uuid not null,
  source          text not null check (source in ('push', 'catchup')),
  changed         jsonb not null default '{}'::jsonb,   -- { field: { "from": old, "to": new, … } }
  login           jsonb not null default '{}'::jsonb    -- { "mobile": "...", "email": "..." }
);
create index if not exists partner_lead_updates_row_idx on public.partner_lead_updates (partner_lead_id, created_at desc);
create index if not exists partner_lead_updates_lead_idx on public.partner_lead_updates (lead_id, created_at desc);

alter table public.partner_lead_updates enable row level security;
revoke all on public.partner_lead_updates from public, anon, authenticated;

-- ── 2b. last 10 digits of a phone (null when there are fewer than 10) ──
create or replace function public.partner__p10(p text)
returns text language sql immutable set search_path to '' as $fn$
  select case when char_length(d) >= 10 then right(d, 10) end
    from (select regexp_replace(coalesce(p, ''), '[^0-9]', '', 'g') as d) x
$fn$;
revoke all on function public.partner__p10(text) from public, anon, authenticated;
grant execute on function public.partner__p10(text) to service_role;

-- ── 3. the account that owns an external_id: the first one that claimed it ──
create or replace function public.partner_lead_owner(p_partner text, p_external_id text)
returns uuid language sql stable security definer set search_path to '' as $fn$
  select pl.claimed_by
    from public.partner_leads pl
   where pl.partner = coalesce(nullif(btrim(p_partner), ''), 'elevate')
     and nullif(btrim(p_external_id), '') is not null
     and pl.external_id = btrim(p_external_id)
     and pl.status = 'claimed' and pl.claimed_by is not null
     and exists (select 1 from public.profiles p where p.id = pl.claimed_by)
   order by pl.claimed_at asc nulls last, pl.created_at asc, pl.id asc
   limit 1
$fn$;
revoke all on function public.partner_lead_owner(text, text) from public, anon, authenticated;
grant execute on function public.partner_lead_owner(text, text) to service_role;

-- ── 4. write the newest push of an external_id over the lead ──
create or replace function public.partner_apply_update(
  p_lead_id uuid, p_partner_lead_id uuid, p_source text default 'push', p_dry_run boolean default false)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare
  pl public.partner_leads;
  pr public.profiles;
  lm public.lead_manager;
  v_latest       uuid;
  v_logged       boolean;
  v_signed_in    boolean;
  v_auth_p10     text;
  v_auth_email   text;
  v_name         text;
  v_email        text;
  v_p10          text;
  v_stream_raw   text;
  v_stream       text;
  v_stream_other text;
  v_stream_lm    text;
  v_parent_name  text;
  v_parent_phone text;
  v_phone_prof   text;
  v_login_mobile text;   -- null = nothing to do | change | held_signed_in | held_in_use
  v_login_email  text;
  v_prof_mobile  boolean := false;   -- write profiles.phone
  v_prof_email   boolean := false;   -- write profiles.email
  v_changed      jsonb := '{}'::jsonb;
  v_login        jsonb := '{}'::jsonb;
  v_fields       jsonb;
  v_log          uuid;
  v_no constant jsonb := jsonb_build_object('applied', false);
begin
  if p_lead_id is null or p_partner_lead_id is null then return v_no || jsonb_build_object('reason', 'bad_request'); end if;
  if p_source is null or p_source not in ('push', 'catchup') then return v_no || jsonb_build_object('reason', 'bad_source'); end if;

  select * into pl from public.partner_leads where id = p_partner_lead_id;
  if pl.id is null then return v_no || jsonb_build_object('reason', 'not_found'); end if;
  if nullif(btrim(pl.external_id), '') is null then return v_no || jsonb_build_object('reason', 'no_external_id'); end if;
  if pl.status <> 'claimed' then return v_no || jsonb_build_object('reason', 'not_claimed'); end if;

  -- the strong key: this lead must be the account that first claimed the external_id
  if public.partner_lead_owner(pl.partner, pl.external_id) is distinct from p_lead_id then
    return v_no || jsonb_build_object('reason', 'not_owner');
  end if;
  -- only the newest claimed push of this external_id may be written
  select x.id into v_latest from public.partner_leads x
   where x.partner = pl.partner and x.external_id = pl.external_id and x.status = 'claimed'
   order by x.claimed_at desc nulls last, x.id desc limit 1;
  if v_latest is distinct from pl.id then return v_no || jsonb_build_object('reason', 'not_latest'); end if;
  -- an update needs an earlier push that this lead claimed; a first push only fills (partner_materialize)
  if not exists (select 1 from public.partner_leads x
                  where x.partner = pl.partner and x.external_id = pl.external_id and x.id <> pl.id
                    and x.status = 'claimed' and x.claimed_by = p_lead_id) then
    return v_no || jsonb_build_object('reason', 'first_push');
  end if;

  select * into pr from public.profiles where id = p_lead_id for update;
  if pr.id is null then return v_no || jsonb_build_object('reason', 'no_profile'); end if;
  select * into lm from public.lead_manager where lead_id = p_lead_id for update;
  if lm.lead_id is null then return v_no || jsonb_build_object('reason', 'no_lead'); end if;

  select (u.last_sign_in_at is not null),
         public.partner__p10(u.phone),
         nullif(lower(btrim(coalesce(u.email, ''))), '')
    into v_signed_in, v_auth_p10, v_auth_email
    from auth.users u where u.id = p_lead_id;
  if not found then return v_no || jsonb_build_object('reason', 'no_account'); end if;

  -- what the push carries (an empty value leaves that field alone)
  v_name         := nullif(left(btrim(coalesce(pl.name, '')), 200), '');
  v_email        := nullif(lower(btrim(coalesce(pl.email, ''))), '');
  v_p10          := public.partner__p10(pl.phone_norm);
  v_stream_raw   := nullif(btrim(pl.extra->>'stream'), '');
  v_stream       := public.partner__stream(v_stream_raw);
  v_stream_other := case when v_stream = 'Others' then public.partner__stream_other(v_stream_raw) end;
  v_stream_lm    := case when v_stream = 'Others' then coalesce(nullif(v_stream_other, ''), 'Others') else v_stream end;
  v_parent_name  := nullif(left(btrim(coalesce(pl.extra->>'parent_name', '')), 120), '');
  v_parent_phone := public.partner__p10(coalesce(nullif(pl.extra->>'parent_mobile', ''), pl.extra->>'parent_phone'));

  -- login mobile / e-mail: change only for an account nobody has signed in to, and only to a free value
  if v_p10 is not null and v_p10 is distinct from v_auth_p10 then
    v_login_mobile := case
      when v_signed_in then 'held_signed_in'
      when exists (select 1 from auth.users o where o.id <> p_lead_id
                    and o.phone in (v_p10, '91' || v_p10, '+91' || v_p10)) then 'held_in_use'   -- unique index on phone
      else 'change' end;
    v_login := v_login || jsonb_build_object('mobile', v_login_mobile);
  end if;
  if v_email is not null and v_email is distinct from v_auth_email then
    v_login_email := case
      when v_signed_in then 'held_signed_in'
      when exists (select 1 from auth.users o where o.id <> p_lead_id and lower(o.email) = v_email) then 'held_in_use'
      else 'change' end;
    v_login := v_login || jsonb_build_object('email', v_login_email);
  end if;
  -- profiles.phone follows the login; profiles.email is contact data until the student signs in
  v_prof_mobile := v_p10 is not null and not v_signed_in and coalesce(v_login_mobile, 'change') = 'change'
                   and v_p10 is distinct from public.partner__p10(pr.phone);
  v_prof_email  := v_email is not null and not v_signed_in
                   and v_email is distinct from nullif(lower(btrim(coalesce(pr.email, ''))), '');
  v_phone_prof  := case when coalesce(pr.phone, '') like '+%' then '+91' || v_p10 else '91' || v_p10 end;

  if v_name is not null and (v_name is distinct from pr.full_name or v_name is distinct from lm.registered_name) then
    v_changed := v_changed || jsonb_build_object('name', jsonb_build_object(
      'from', lm.registered_name, 'to', v_name, 'profile_from', pr.full_name));
  end if;
  if v_stream is not null and (v_stream is distinct from pr.stream or v_stream_lm is distinct from lm.class_12_stream
                               or (v_stream = 'Others' and v_stream_other is distinct from pr.stream_other)) then
    v_changed := v_changed || jsonb_build_object('stream', jsonb_build_object(
      'from', lm.class_12_stream, 'to', v_stream_lm, 'profile_from', pr.stream, 'profile_other_from', pr.stream_other,
      'profile_to', v_stream, 'profile_other_to', v_stream_other));
  end if;
  if v_email is not null and (v_prof_email or v_email is distinct from nullif(lower(btrim(coalesce(lm.registered_email, ''))), '')) then
    v_changed := v_changed || jsonb_build_object('email', jsonb_build_object(
      'from', lm.registered_email, 'to', v_email, 'profile_from', pr.email, 'profile_written', v_prof_email));
  end if;
  if v_p10 is not null and (v_prof_mobile or v_p10 is distinct from public.partner__p10(lm.registered_mobile)) then
    v_changed := v_changed || jsonb_build_object('mobile', jsonb_build_object(
      'from', lm.registered_mobile, 'to', btrim(pl.phone), 'profile_from', pr.phone, 'profile_to', v_phone_prof, 'profile_written', v_prof_mobile));
  end if;
  if v_parent_name is not null and v_parent_name is distinct from lm.parent_name then
    v_changed := v_changed || jsonb_build_object('parent_name', jsonb_build_object('from', lm.parent_name, 'to', v_parent_name));
  end if;
  if v_parent_phone is not null and v_parent_phone is distinct from public.partner__p10(lm.parent_phone) then
    v_changed := v_changed || jsonb_build_object('parent_mobile', jsonb_build_object('from', lm.parent_phone, 'to', v_parent_phone));
  end if;

  select coalesce(jsonb_agg(k order by k), '[]'::jsonb) into v_fields from jsonb_object_keys(v_changed) k;

  if p_dry_run then
    return jsonb_build_object('applied', false, 'dry_run', true, 'fields', v_fields, 'login', v_login,
                              'lead_id', p_lead_id, 'partner_lead_id', pl.id);
  end if;

  select exists (select 1 from public.partner_lead_updates g where g.partner_lead_id = pl.id) into v_logged;

  if v_changed = '{}'::jsonb and v_login_mobile is distinct from 'change' and v_login_email is distinct from 'change' then
    -- nothing to write. Log it once, so the catch-up does not list this push again.
    if not v_logged then
      insert into public.partner_lead_updates (partner_lead_id, partner, external_id, lead_id, source, changed, login)
      values (pl.id, pl.partner, pl.external_id, p_lead_id, p_source, '{}'::jsonb, v_login);
    else
      -- a login change that was open and is now in place (the route changed it but could not report it)
      update public.partner_lead_updates g set login = g.login
          || case when v_p10 is not null and v_login_mobile is null and g.login->>'mobile' in ('change', 'failed', 'held_in_use')
                  then jsonb_build_object('mobile', 'changed') else '{}'::jsonb end
          || case when v_email is not null and v_login_email is null and g.login->>'email' in ('change', 'failed', 'held_in_use')
                  then jsonb_build_object('email', 'changed') else '{}'::jsonb end
       where g.id = (select h.id from public.partner_lead_updates h where h.partner_lead_id = pl.id
                      order by h.created_at desc, h.id desc limit 1);
    end if;
    return v_no || jsonb_build_object('reason', 'no_change', 'fields', v_fields, 'login', v_login,
                                    'lead_id', p_lead_id, 'partner_lead_id', pl.id);
  end if;

  if v_changed ?| array['name', 'stream'] or v_prof_email or v_prof_mobile then
    update public.profiles set
      full_name    = case when v_changed ? 'name' then v_name else full_name end,
      stream       = case when v_changed ? 'stream' then v_stream else stream end,
      stream_other = case when v_changed ? 'stream' then v_stream_other else stream_other end,
      email        = case when v_prof_email then v_email else email end,
      phone        = case when v_prof_mobile then v_phone_prof else phone end
    where id = p_lead_id;
  end if;

  if v_changed <> '{}'::jsonb then
    update public.lead_manager set
      registered_name   = case when v_changed ? 'name' then v_name else registered_name end,
      class_12_stream   = case when v_changed ? 'stream' then v_stream_lm else class_12_stream end,
      registered_email  = case when v_changed ? 'email' then v_email else registered_email end,
      registered_mobile = case when v_changed ? 'mobile' then btrim(pl.phone) else registered_mobile end,
      parent_name       = case when v_changed ? 'parent_name' then v_parent_name else parent_name end,
      parent_phone      = case when v_changed ? 'parent_mobile' then v_parent_phone else parent_phone end
    where lead_id = p_lead_id;
  end if;

  insert into public.partner_lead_updates (partner_lead_id, partner, external_id, lead_id, source, changed, login)
  values (pl.id, pl.partner, pl.external_id, p_lead_id, p_source, v_changed, v_login)
  returning id into v_log;

  return jsonb_build_object('applied', true, 'log_id', v_log, 'lead_id', p_lead_id, 'partner_lead_id', pl.id,
                            'fields', v_fields, 'login', v_login,
                            'login_mobile', case when v_login_mobile = 'change' then '+91' || v_p10 end,
                            'login_email',  case when v_login_email  = 'change' then v_email end);
end $fn$;
revoke all on function public.partner_apply_update(uuid, uuid, text, boolean) from public, anon, authenticated;
grant execute on function public.partner_apply_update(uuid, uuid, text, boolean) to service_role;

-- ── 5. what the route did with the login (Auth admin API) ──
create or replace function public.partner_login_result(p_log_id uuid, p_mobile text default null, p_email text default null)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare lg public.partner_lead_updates;
begin
  if p_log_id is null or (p_mobile is null and p_email is null) then return jsonb_build_object('ok', false, 'reason', 'bad_request'); end if;
  if coalesce(p_mobile, 'changed') not in ('changed', 'failed') or coalesce(p_email, 'changed') not in ('changed', 'failed') then
    return jsonb_build_object('ok', false, 'reason', 'bad_value');
  end if;
  select * into lg from public.partner_lead_updates where id = p_log_id for update;
  if lg.id is null then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  -- only a login change that the plan allowed can be reported
  if (p_mobile is not null and lg.login->>'mobile' is distinct from 'change')
     or (p_email is not null and lg.login->>'email' is distinct from 'change') then
    return jsonb_build_object('ok', false, 'reason', 'not_planned');
  end if;
  update public.partner_lead_updates set login = login
      || case when p_mobile is not null then jsonb_build_object('mobile', p_mobile) else '{}'::jsonb end
      || case when p_email  is not null then jsonb_build_object('email',  p_email)  else '{}'::jsonb end
   where id = p_log_id;
  return jsonb_build_object('ok', true);
end $fn$;
revoke all on function public.partner_login_result(uuid, text, text) from public, anon, authenticated;
grant execute on function public.partner_login_result(uuid, text, text) to service_role;

-- ── 6. re-pushes still to be written ──
--   p_retry_held = false → newest re-push of each external_id that was never processed (one-time catch-up)
--   p_retry_held = true  → those whose login change is still open: not done yet, failed, or the value was in use
create or replace function public.partner_repush_pending(p_limit int default 100, p_offset int default 0, p_retry_held boolean default false)
returns table (lead_id uuid, partner_lead_id uuid, external_id text)
language sql stable security definer set search_path to '' as $fn$
  with latest as (
    select distinct on (pl.partner, pl.external_id) pl.partner, pl.external_id, pl.id, pl.claimed_at
      from public.partner_leads pl
     where pl.external_id is not null and btrim(pl.external_id) <> '' and pl.status = 'claimed'
     order by pl.partner, pl.external_id, pl.claimed_at desc nulls last, pl.id desc
  ), cand as (
    select l.partner, l.external_id, l.id, l.claimed_at, public.partner_lead_owner(l.partner, l.external_id) as owner
      from latest l
  )
  select c.owner, c.id, c.external_id
    from cand c
   where c.owner is not null
     and exists (select 1 from public.partner_leads x
                  where x.partner = c.partner and x.external_id = c.external_id and x.id <> c.id
                    and x.status = 'claimed' and x.claimed_by = c.owner)
     and case when coalesce(p_retry_held, false) then
            coalesce((select (g.login->>'mobile') in ('change', 'failed', 'held_in_use')
                          or (g.login->>'email')  in ('change', 'failed', 'held_in_use')
                        from public.partner_lead_updates g where g.partner_lead_id = c.id
                       order by g.created_at desc, g.id desc limit 1), false)
          else not exists (select 1 from public.partner_lead_updates g where g.partner_lead_id = c.id) end
   order by c.claimed_at asc nulls last, c.id asc
   limit least(greatest(coalesce(p_limit, 100), 1), 500)
  offset greatest(coalesce(p_offset, 0), 0)
$fn$;
revoke all on function public.partner_repush_pending(int, int, boolean) from public, anon, authenticated;
grant execute on function public.partner_repush_pending(int, int, boolean) to service_role;
