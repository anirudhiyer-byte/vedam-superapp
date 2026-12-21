-- 0235 · Referral Phase 3: sending the invite (WhatsApp + email)
--
-- The invite row is the outbox (it already has send_status / send_attempts / last_send_error from 0231), the same
-- claim → send → done pattern as the offer e-mails (0144 / 0157):
--   referral_send_claim  hands out up to 50 invites (skip locked), max 5 tries each, a stuck try is taken back after 10 min
--   referral_send_done   records what went out; nothing goes to the same channel twice
-- Both are for the server only (service_role). The app sends: WhatsApp through TrustSignal, e-mail through SMTP2GO.
--
-- Switch: app_flags.referral_send = off (default) | test (only to the test e-mail / phone) | live (to the friend).
-- Nothing is sent while referral_live is off. WhatsApp needs referral_wa_template (an approved TrustSignal template).
-- An invite that can reach no one (every given contact opted out, or 5 failed tries) is closed as "not sent", so the
-- friend and the referrer's limits are free again and its coupon is switched off.
-- Rollback: supabase/rollback/0235_referral_sending_down.sql

-- 1 · columns on the invite (outbox state)
alter table public.referral_invites add column if not exists send_claimed_at timestamptz;
alter table public.referral_invites add column if not exists sent_channels text[] not null default '{}'
  check (sent_channels <@ array['whatsapp', 'email']::text[]);
alter table public.referral_invites add column if not exists sent_at timestamptz;
alter table public.referral_invites add column if not exists send_test boolean not null default false;
alter table public.referral_invites drop constraint if exists referral_invites_send_status_check;
alter table public.referral_invites add constraint referral_invites_send_status_check
  check (send_status in ('pending', 'sending', 'sent', 'failed', 'skipped'));
create index if not exists referral_invites_send_idx on public.referral_invites (created_at)
  where send_status in ('pending', 'sending', 'failed');

-- 2 · the referrer's name as it may appear in Vedam's message: the same rule as the friend's name (0231 + 0232),
--     else null (the app then writes "Your friend"). Private.
create or replace function public.referral__display_name(p_uid uuid)
returns text language plpgsql stable security definer set search_path to '' as $fn$
declare
  v text;
  c_bad_name constant text := '[[:cntrl:]<>"`\\/@:0-9{}\[\]|$%^*=+~#&;]';
begin
  v := coalesce(
    (select nullif(btrim(am.registered_name), '') from public.application_manager am
      where am.lead_id = p_uid and nullif(btrim(am.registered_name), '') is not null limit 1),
    (select nullif(btrim(r.full_name), '') from public.vsat_registrations r
      where r.user_id = p_uid and nullif(btrim(r.full_name), '') is not null limit 1),
    (select nullif(btrim(pr.full_name), '') from public.profiles pr where pr.id = p_uid),
    (select nullif(btrim(c.full_name), '') from public.referral_campus_students c
       join auth.users u on lower(btrim(u.email)) = c.email
      where u.id = p_uid limit 1));
  v := btrim(regexp_replace(coalesce(v, ''), '\s+', ' ', 'g'));
  if v = '' or char_length(v) > 60 or v ~ c_bad_name or v ~ '\.[^[:space:]]' or v ~ ('[_' || chr(8203) || '-' || chr(8207) || chr(8234) || '-' || chr(8238) || chr(8288) || '-' || chr(8297) || chr(65279) || ']') then
    return null;
  end if;
  return v;
end; $fn$;

-- 3 · is this contact opted out of the channel? (phone in any stored form). Private.
create or replace function public.referral__opted_out(p_phone91 text, p_email text)
returns boolean language sql stable security definer set search_path to '' as $fn$
  select case
    when p_phone91 is not null then exists (
      select 1 from public.comms_optouts o
       where o.channel in ('whatsapp', 'all') and o.phone in (p_phone91, '+' || p_phone91, right(p_phone91, 10)))
    when p_email is not null then exists (
      select 1 from public.comms_optouts o
       where o.channel in ('email', 'all') and lower(o.email) = lower(p_email))
    else false end;
$fn$;

-- 4 · hand out invites to send. Body: { limit?: 1–100, invite_ids?: [uuid] (≤ 100) }
create or replace function public.referral_send_claim(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_mode   text := public.referral__setting('referral_send', 'off');
  v_live   text := public.referral__setting('referral_live', 'off');
  v_tpl    text := nullif(public.referral__setting('referral_wa_template', 'none'), 'none');
  v_temail text := nullif(public.referral__setting('referral_test_email', 'none'), 'none');
  v_tphone text := nullif(public.referral__setting('referral_test_phone', 'none'), 'none');
  v_lim int := 50; v_ids uuid[]; v_claimed uuid[]; v_now timestamptz := now();
begin
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' or exists (select 1 from jsonb_object_keys(p) k where k not in ('limit', 'invite_ids')) then
    return jsonb_build_object('ok', false, 'error', 'bad_request');
  end if;
  if p ? 'limit' then
    if coalesce(p->>'limit', '') !~ '^[0-9]{1,3}$' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
    v_lim := least(greatest((p->>'limit')::int, 1), 100);
  end if;
  if p ? 'invite_ids' then
    if jsonb_typeof(p->'invite_ids') <> 'array' or jsonb_array_length(p->'invite_ids') > 100 then
      return jsonb_build_object('ok', false, 'error', 'bad_request');
    end if;
    begin
      select coalesce(array_agg(x::uuid), '{}') into v_ids from jsonb_array_elements_text(p->'invite_ids') x;
    exception when invalid_text_representation then
      return jsonb_build_object('ok', false, 'error', 'bad_request');
    end;
  end if;

  if v_mode not in ('test', 'live') or v_live not in ('campus', 'on') then
    return jsonb_build_object('ok', true, 'mode', 'off', 'jobs', '[]'::jsonb);
  end if;
  if v_mode = 'test' and v_temail is null and v_tphone is null then
    return jsonb_build_object('ok', true, 'mode', 'off', 'why', 'no_test_recipient', 'jobs', '[]'::jsonb);
  end if;

  -- a) can no longer go out: expired, cancelled / moved on, or the referrer is blocked
  --    ('sent' = at least one channel went out; a failed channel is still retried)
  update public.referral_invites ri
     set send_status = 'skipped', last_send_error = 'not_live', send_claimed_at = null
   where (ri.send_status in ('pending', 'failed')
          or (ri.send_status = 'sending' and ri.send_claimed_at < v_now - interval '10 minutes'))
     and (v_ids is null or ri.id = any (v_ids))
     and (ri.status not in ('created', 'sent') or ri.expires_at <= v_now
          or exists (select 1 from public.referral_referrers rr where rr.user_id = ri.referrer_id and rr.status = 'blocked'));

  -- b) gave up: 5 tries used and nothing reached the friend → closed as "not sent"
  with dead as (
    select ri.id, ri.coupon_id from public.referral_invites ri
     where ri.send_attempts >= 5 and ri.status = 'created' and cardinality(ri.sent_channels) = 0
       and (ri.send_status = 'failed' or (ri.send_status = 'sending' and ri.send_claimed_at < v_now - interval '10 minutes'))
       and (v_ids is null or ri.id = any (v_ids))
       for update of ri skip locked
  ), off_coupon as (
    update public.vsat_coupons vc set active = false from dead where vc.id = dead.coupon_id returning vc.id
  )
  update public.referral_invites ri
     set send_status = 'failed', send_claimed_at = null, status = 'cancelled', cancelled_at = v_now, cancel_reason = 'not_sent'
    from dead where ri.id = dead.id;

  --    5 tries used but one channel did reach the friend → stop retrying the other one
  update public.referral_invites ri
     set send_status = 'sent', send_claimed_at = null
   where ri.send_attempts >= 5 and cardinality(ri.sent_channels) > 0
     and (ri.send_status = 'failed' or (ri.send_status = 'sending' and ri.send_claimed_at < v_now - interval '10 minutes'))
     and (v_ids is null or ri.id = any (v_ids));

  -- c) live: every contact the friend gave has opted out → closed as "not sent"
  if v_mode = 'live' then
    with dead as (
      select ri.id, ri.coupon_id from public.referral_invites ri
       where ri.send_status in ('pending', 'failed') and ri.status = 'created' and ri.expires_at > v_now
         and cardinality(ri.sent_channels) = 0
         and (v_ids is null or ri.id = any (v_ids))
         and (ri.friend_phone is null or public.referral__opted_out(ri.friend_phone, null))
         and (ri.friend_email is null or public.referral__opted_out(null, ri.friend_email))
         for update of ri skip locked
    ), off_coupon as (
      update public.vsat_coupons vc set active = false from dead where vc.id = dead.coupon_id returning vc.id
    )
    update public.referral_invites ri
       set send_status = 'skipped', last_send_error = 'opted_out', send_claimed_at = null,
           status = 'cancelled', cancelled_at = v_now, cancel_reason = 'not_sent'
      from dead where ri.id = dead.id;
  end if;

  -- d) claim what can go out now (a phone-only invite waits while there is no WhatsApp template)
  with cand as (
    select ri.id from public.referral_invites ri
     where ri.status in ('created', 'sent') and ri.expires_at > v_now and ri.send_attempts < 5
       and (v_ids is null or ri.id = any (v_ids))
       and (ri.send_status = 'pending'
            or (ri.send_status = 'failed' and ri.send_claimed_at < v_now - interval '5 minutes')
            or (ri.send_status = 'sending' and ri.send_claimed_at < v_now - interval '10 minutes'))
       and not exists (select 1 from public.referral_referrers rr where rr.user_id = ri.referrer_id and rr.status = 'blocked')
       and (   (ri.friend_email is not null and not ('email' = any (ri.sent_channels))
                and case when v_mode = 'test' then v_temail is not null else not public.referral__opted_out(null, ri.friend_email) end)
            or (ri.friend_phone is not null and not ('whatsapp' = any (ri.sent_channels)) and v_tpl is not null
                and case when v_mode = 'test' then v_tphone is not null else not public.referral__opted_out(ri.friend_phone, null) end))
     order by ri.created_at
     limit v_lim
       for update of ri skip locked
  ), upd as (
    update public.referral_invites ri
       set send_status = 'sending', send_claimed_at = v_now, send_attempts = ri.send_attempts + 1
      from cand where ri.id = cand.id
    returning ri.id
  )
  select array_agg(upd.id) into v_claimed from upd;

  return jsonb_build_object('ok', true, 'mode', v_mode, 'jobs', coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', ri.id, 'claimed_at', ri.send_claimed_at, 'attempt', ri.send_attempts,
             'friend_name', ri.friend_name,
             'referrer_name', public.referral__display_name(ri.referrer_id),
             'discount', ri.discount_amount, 'expires_at', ri.expires_at,
             'coupon_code', ri.coupon_code, 'token', ri.token,
             'email', case when ri.friend_email is null or 'email' = any (ri.sent_channels) then null
                           when v_mode = 'test' then v_temail
                           when public.referral__opted_out(null, ri.friend_email) then null
                           else ri.friend_email end,
             'phone', case when ri.friend_phone is null or 'whatsapp' = any (ri.sent_channels) or v_tpl is null then null
                           when v_mode = 'test' then v_tphone
                           when public.referral__opted_out(ri.friend_phone, null) then null
                           else ri.friend_phone end,
             'wa_template', v_tpl) order by ri.created_at)
      from public.referral_invites ri where ri.id = any (v_claimed)), '[]'::jsonb));
end; $fn$;

-- 5 · record a send. Body: { id, claimed_at, sent: ['whatsapp'|'email'], failed: ['whatsapp'|'email'], error?: short code }
--     Only the worker holding the claim may finish it (same claimed_at). A channel that went out is remembered,
--     so a retry sends only what failed.
create or replace function public.referral_send_done(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  r public.referral_invites%rowtype; v_id uuid; v_claimed timestamptz; v_sent text[]; v_failed text[]; v_err text;
  v_all text[]; v_test boolean := public.referral__setting('referral_send', 'off') = 'test';
begin
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_object_keys(p) k where k not in ('id', 'claimed_at', 'sent', 'failed', 'error'))
     or jsonb_typeof(p->'sent') is distinct from 'array' or jsonb_typeof(p->'failed') is distinct from 'array' then
    return jsonb_build_object('ok', false, 'error', 'bad_request');
  end if;
  begin
    v_id := (p->>'id')::uuid;
    v_claimed := (p->>'claimed_at')::timestamptz;
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'bad_request');
  end;
  select coalesce(array_agg(distinct x), '{}') into v_sent from jsonb_array_elements_text(p->'sent') x;
  select coalesce(array_agg(distinct x), '{}') into v_failed from jsonb_array_elements_text(p->'failed') x;
  if v_id is null or v_claimed is null
     or not (v_sent <@ array['whatsapp', 'email']::text[]) or not (v_failed <@ array['whatsapp', 'email']::text[])
     or v_sent && v_failed then
    return jsonb_build_object('ok', false, 'error', 'bad_request');
  end if;
  v_err := nullif(btrim(left(regexp_replace(lower(coalesce(p->>'error', '')), '[^a-z0-9_:. -]', '', 'g'), 200)), '');

  select * into r from public.referral_invites where id = v_id for update;
  if not found or r.send_status <> 'sending' or r.send_claimed_at is distinct from v_claimed then
    return jsonb_build_object('ok', false, 'error', 'not_claimed');
  end if;

  select coalesce(array_agg(distinct c order by c), '{}') into v_all from unnest(r.sent_channels || v_sent) c;

  if cardinality(v_failed) > 0 then
    -- try again later (only the failed channel); after the 5th try the claim closes it
    update public.referral_invites
       set send_status = 'failed', sent_channels = v_all, last_send_error = coalesce(v_err, 'send_failed'),
           sent_at = case when cardinality(v_sent) > 0 then now() else sent_at end,
           send_test = send_test or (v_test and cardinality(v_sent) > 0),
           status = case when cardinality(v_all) > 0 and status = 'created' then 'sent' else status end
     where id = v_id;
  elsif cardinality(v_all) > 0 then
    update public.referral_invites
       set send_status = 'sent', sent_channels = v_all, last_send_error = null, sent_at = coalesce(sent_at, now()),
           send_test = send_test or v_test,
           status = case when status = 'created' then 'sent' else status end
     where id = v_id;
  else
    -- nothing to send on any channel (e.g. a contact opted out meanwhile): next claim decides
    update public.referral_invites set send_status = 'pending', last_send_error = coalesce(v_err, 'no_channel') where id = v_id;
  end if;
  return jsonb_build_object('ok', true);
end; $fn$;

revoke all on function public.referral__display_name(uuid) from public, anon, authenticated;
revoke all on function public.referral__opted_out(text, text) from public, anon, authenticated;
revoke all on function public.referral_send_claim(jsonb) from public, anon, authenticated;
revoke all on function public.referral_send_done(jsonb) from public, anon, authenticated;
grant execute on function public.referral_send_claim(jsonb) to service_role;
grant execute on function public.referral_send_done(jsonb) to service_role;

-- 6 · settings: four new keys ('none' clears); not seeded, the defaults above apply until an admin sets them
create or replace function public.referral_admin_setting_set(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_key text := p->>'key'; v_val text := lower(nullif(btrim(p->>'value'), '')); v_fee int; n int; ok boolean;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if v_key is null or v_key not in ('referral_live', 'referral_applicant_rule', 'referral_new_lead_only', 'referral_valid_hours',
                                    'referral_friend_discount', 'referral_resend_limit', 'referral_daily_invite_cap',
                                    'referral_live_invite_cap', 'referral_send', 'referral_wa_template', 'referral_test_email',
                                    'referral_test_phone') then
    return jsonb_build_object('ok', false, 'error', 'bad_key');
  end if;
  if v_val is null then return jsonb_build_object('ok', false, 'error', 'bad_value'); end if;
  if v_key = 'referral_live' then ok := v_val in ('off', 'campus', 'on');
  elsif v_key = 'referral_applicant_rule' then ok := v_val in ('paid', 'registered');
  elsif v_key = 'referral_new_lead_only' then ok := v_val in ('on', 'off');
  -- 0235 · sending: 'none' clears a value
  elsif v_key = 'referral_send' then ok := v_val in ('off', 'test', 'live');
  elsif v_key = 'referral_wa_template' then ok := v_val = 'none' or v_val ~ '^[a-z0-9_]{1,128}$';
  elsif v_key = 'referral_test_email' then
    ok := v_val = 'none' or (char_length(v_val) <= 254 and v_val ~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$');
  elsif v_key = 'referral_test_phone' then
    v_val := case when v_val = 'none' then 'none' else public.comm__phone91(v_val) end;
    ok := v_val is not null;
  elsif v_val !~ '^[0-9]{1,7}$' then ok := false;
  else
    n := v_val::int;
    v_fee := public.referral__int('vsat_fee', 1000, 1, 1000000);
    ok := case v_key
      when 'referral_valid_hours'      then n between 1 and 720
      when 'referral_friend_discount'  then n between 1 and v_fee
      when 'referral_resend_limit'     then n between 0 and 5
      when 'referral_daily_invite_cap' then n between 1 and 100
      when 'referral_live_invite_cap'  then n between 1 and 200 end;
    v_val := n::text;  -- "048" -> "48"
  end if;
  if not coalesce(ok, false) then return jsonb_build_object('ok', false, 'error', 'bad_value'); end if;
  insert into public.app_flags (key, value, updated_at, updated_by)
  values (v_key, v_val, now(), coalesce(auth.uid()::text, 'admin'))
  on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at, updated_by = excluded.updated_by;
  return jsonb_build_object('ok', true, 'key', v_key, 'value', v_val);
end; $fn$;

create or replace function public.referral_admin_settings()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  return jsonb_build_object(
    'referral_live',             public.referral__setting('referral_live', 'off'),
    'referral_valid_hours',      public.referral__setting('referral_valid_hours', '48'),
    'referral_friend_discount',  public.referral__setting('referral_friend_discount', '800'),
    'referral_applicant_rule',   public.referral__setting('referral_applicant_rule', 'paid'),
    'referral_new_lead_only',    public.referral__setting('referral_new_lead_only', 'off'),
    'referral_resend_limit',     public.referral__setting('referral_resend_limit', '1'),
    'referral_daily_invite_cap', public.referral__setting('referral_daily_invite_cap', '10'),
    'referral_live_invite_cap',  public.referral__setting('referral_live_invite_cap', '20'),
    'referral_send',             public.referral__setting('referral_send', 'off'),
    'referral_wa_template',      public.referral__setting('referral_wa_template', 'none'),
    'referral_test_email',       public.referral__setting('referral_test_email', 'none'),
    'referral_test_phone',       public.referral__setting('referral_test_phone', 'none'));
end; $fn$;

-- 7 · my referrals: an invite that never reached the friend reads "not_sent"
create or replace function public.referral_my_invites()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v jsonb;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  with inv as (
    select ri.*, public.referral__eff_status(ri.status, ri.expires_at) es
      from public.referral_invites ri where ri.referrer_id = v_uid
  )
  select jsonb_build_object(
    'ok', true,
    'totals', jsonb_build_object(
      'referred',  (select count(*) from inv),
      'live',      (select count(*) from inv where es in ('created', 'sent', 'opened', 'signed_up')),
      'signed_up', (select count(*) from inv where signed_up_at is not null),
      'paid',      (select count(*) from inv where es in ('paid', 'enrolled')),
      'enrolled',  (select count(*) from inv where es = 'enrolled'),
      'expired',   (select count(*) from inv where es = 'expired')),
    'invites', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', x.id, 'friend_name', x.friend_name,
               'contact', coalesce(public.comm__mask_phone(x.friend_phone), public.comm__mask_email(x.friend_email)),
               'status', case when x.status = 'cancelled' and x.cancel_reason = 'not_sent' then 'not_sent' else x.es end,
               'expires_at', x.expires_at, 'created_at', x.created_at,
               'paid_at', x.paid_at, 'enrolled_at', x.enrolled_at) order by x.created_at desc)
        from (select * from inv order by created_at desc limit 200) x), '[]'::jsonb),
    'rewards', coalesce((
      select jsonb_agg(jsonb_build_object('label', w.reward_label, 'status', w.status,
                                          'earned_at', w.earned_at, 'sent_at', w.sent_at) order by w.earned_at desc)
        from public.referral_rewards w where w.referrer_id = v_uid and w.status <> 'cancelled'), '[]'::jsonb))
  into v;
  return v;
end; $fn$;
