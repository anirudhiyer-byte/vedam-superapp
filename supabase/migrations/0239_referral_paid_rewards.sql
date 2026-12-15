-- 0239 · Referral Program — Phase 5: friend paid / enrolled → invite status, rewards, "your friend paid" notice.
-- STAGING FIRST; production only with the owner's OK.
--
-- Plan: "Referral Program on Vedam One: discussion notes and roadmap", Phase 5; D5 (rewards: ₹500 per paid friend,
-- milestones, bonus on enrolment; earned on payment, admin approves) and D6 (same menu for everyone).
--
-- How it runs (all in the database, so every path is covered: webhook, status route, admin, scripts):
--   vsat_payments INSERT (write-once = the one source of "paid")  → referral__on_paid(lead, payment_ref)
--   application_manager.enrollment_stage → 'approved'            → referral__on_enrolled(lead)
--   Each hook is wrapped: if the referral step fails, the payment / enrolment write still succeeds and the failure is
--   logged in referral_invite_attempts (code PAID_HOOK_ERROR / ENROLLED_HOOK_ERROR, source 'db').
--
-- Credit rule (owner may change later):
--   the invite bound to this friend (friend_user_id, set by 0238) that is still open, preferring the one whose code
--   the friend paid with. It counts if the friend paid WITH that code, or while the invite was still live.
--   Friend with an internal e-mail (@vedam.org, app__is_internal_email) → invite Paid, but no reward and no notice.
--   Blocked referrer → invite Paid, but no reward and no notice.
--   The coupon is counted once (used_count + 1 when the order used it) and switched off.
-- Rewards (referral_slabs, active only; all start 'earned', admin approves in Phase 6):
--   each_paid      → one per paid friend            (unique slab + invite)
--   paid_milestone → when the paid count reaches it (unique referrer + slab; counted friends only)
--   each_enrolled  → one per enrolled friend        (unique slab + invite)
-- Notice: one referral_notifications row per paid friend (kind friend_paid), sent by /api/cron/referral-notify through
--   referral_notify_claim / referral_notify_done — same off|test|live switch and test recipients as the invites (0235);
--   WhatsApp only once referral_paid_wa_template is set (a Meta-approved template).
--
-- Cost: friend → invite by a new partial index on friend_user_id; paid count over one referrer's invites (index
--   referral_invites_referrer_idx; bounded by the invite caps); slabs are a handful of rows. O(log n) per payment.
-- Races: the referrer's advisory lock (same key as 0231: 'referral:referrer:<uid>') is taken before the invite row
--   lock, so two friends of one referrer paying at once count 1 then 2, never 1 and 1.
--
-- Rollback: supabase/rollback/0239_referral_paid_rewards_down.sql

-- 1 · schema
create index if not exists referral_invites_friend_user_idx on public.referral_invites (friend_user_id)
  where friend_user_id is not null;
alter table public.referral_invites add column if not exists reward_counted boolean not null default false;

create table if not exists public.referral_notifications (
  id            uuid primary key default gen_random_uuid(),
  invite_id     uuid not null references public.referral_invites(id) on delete cascade,
  referrer_id   uuid not null references public.referral_referrers(user_id) on delete cascade,
  kind          text not null check (kind in ('friend_paid')),
  paid_count    integer not null check (paid_count >= 0),
  status        text not null default 'pending' check (status in ('pending', 'sending', 'sent', 'failed', 'skipped')),
  attempts      integer not null default 0 check (attempts >= 0),
  claimed_at    timestamptz,
  sent_channels text[] not null default '{}' check (sent_channels <@ array['whatsapp', 'email']::text[]),
  last_error    text check (last_error is null or char_length(last_error) <= 200),
  test          boolean not null default false,
  sent_at       timestamptz,
  created_at    timestamptz not null default now(),
  unique (invite_id, kind)
);
create index if not exists referral_notifications_queue_idx on public.referral_notifications (created_at)
  where status in ('pending', 'sending', 'failed');
alter table public.referral_notifications enable row level security;
revoke all on table public.referral_notifications from public, anon, authenticated;
drop trigger if exists trg_audit_referral_notifications on public.referral_notifications;
create trigger trg_audit_referral_notifications after insert or update or delete on public.referral_notifications
  for each row execute function public.audit_trigger();

-- 2 · private: a user's own contact for Vedam's messages (verified login first, else the application)
create or replace function public.referral__contact(p_uid uuid, out email text, out phone text)
language plpgsql stable security definer set search_path to '' as $fn$
begin
  select case when u.email_confirmed_at is not null then nullif(lower(btrim(u.email)), '') end,
         case when u.phone_confirmed_at is not null then public.comm__phone91(u.phone) end
    into email, phone from auth.users u where u.id = p_uid;
  if email is null or phone is null then
    select coalesce(email, nullif(lower(btrim(am.registered_email)), '')),
           coalesce(phone, public.comm__phone91(am.registered_mobile))
      into email, phone
      from public.application_manager am where am.lead_id = p_uid
     order by am.created_at desc nulls last limit 1;
  end if;
  if email is not null and (char_length(email) > 254 or email !~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$') then
    email := null;
  end if;
end; $fn$;

-- 3 · private: the friend paid the VSAT fee (called by the vsat_payments trigger). Returns a short result code.
create or replace function public.referral__on_paid(p_lead uuid, p_ref text)
returns text language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_code text; v_inv uuid; v_ref uuid; r public.referral_invites%rowtype;
  v_used boolean; v_staff boolean; v_blocked boolean; v_count int;
begin
  if p_lead is null then return 'NO_LEAD'; end if;
  select upper(nullif(btrim(o.discount_coupon), '')) into v_code
    from public.vsat_payment_orders o where o.cf_order_id = p_ref;

  -- which invite: the one whose code was used, else the newest open one bound to this friend
  select i.id, i.referrer_id into v_inv, v_ref from public.referral_invites i
   where i.friend_user_id = p_lead and i.status in ('created', 'sent', 'opened', 'signed_up')
   order by (v_code is not null and i.coupon_code = v_code) desc, i.created_at desc
   limit 1;
  if v_inv is null then return 'NO_INVITE'; end if;

  perform pg_advisory_xact_lock(hashtextextended('referral:referrer:' || v_ref::text, 0));
  select * into r from public.referral_invites where id = v_inv for update;
  if r.status not in ('created', 'sent', 'opened', 'signed_up') then return 'ALREADY_DONE'; end if;

  v_used := v_code is not null and r.coupon_code = v_code;
  if not v_used and r.expires_at <= now() then return 'EXPIRED'; end if;

  v_staff := public.app__is_internal_email((select u.email from auth.users u where u.id = p_lead))
          or exists (select 1 from public.application_manager am
                      where am.lead_id = p_lead and public.app__is_internal_email(am.registered_email));
  v_blocked := exists (select 1 from public.referral_referrers x where x.user_id = r.referrer_id and x.status = 'blocked');

  update public.referral_invites
     set status = 'paid', paid_at = coalesce(paid_at, now()), reward_counted = not (v_staff or v_blocked)
   where id = r.id;
  update public.vsat_coupons
     set used_count = used_count + case when v_used then 1 else 0 end, active = false
   where id = r.coupon_id;

  if v_staff then return 'PAID_INTERNAL'; end if;
  if v_blocked then return 'PAID_BLOCKED'; end if;

  select count(*) into v_count from public.referral_invites i
   where i.referrer_id = r.referrer_id and i.reward_counted and i.status in ('paid', 'enrolled');

  insert into public.referral_rewards (referrer_id, slab_id, invite_id, reward_label, reward_value)
  select r.referrer_id, s.id, r.id, s.reward_label, s.reward_value
    from public.referral_slabs s where s.active and s.kind = 'each_paid'
  on conflict do nothing;
  insert into public.referral_rewards (referrer_id, slab_id, invite_id, reward_label, reward_value)
  select r.referrer_id, s.id, null, s.reward_label, s.reward_value
    from public.referral_slabs s where s.active and s.kind = 'paid_milestone' and s.threshold <= v_count
  on conflict do nothing;

  insert into public.referral_notifications (invite_id, referrer_id, kind, paid_count)
  values (r.id, r.referrer_id, 'friend_paid', v_count)
  on conflict (invite_id, kind) do nothing;
  return 'PAID';
end; $fn$;

-- 4 · private: the friend's enrolment was approved (called by the application_manager trigger)
create or replace function public.referral__on_enrolled(p_lead uuid)
returns text language plpgsql volatile security definer set search_path to '' as $fn$
declare v_inv uuid; v_ref uuid; r public.referral_invites%rowtype;
begin
  if p_lead is null then return 'NO_LEAD'; end if;
  select i.id, i.referrer_id into v_inv, v_ref from public.referral_invites i
   where i.friend_user_id = p_lead and i.status = 'paid' order by i.paid_at desc nulls last limit 1;
  if v_inv is null then return 'NO_INVITE'; end if;

  perform pg_advisory_xact_lock(hashtextextended('referral:referrer:' || v_ref::text, 0));
  select * into r from public.referral_invites where id = v_inv for update;
  if r.status <> 'paid' then return 'ALREADY_DONE'; end if;

  update public.referral_invites set status = 'enrolled', enrolled_at = coalesce(enrolled_at, now()) where id = r.id;
  if r.reward_counted and not exists (select 1 from public.referral_referrers x where x.user_id = r.referrer_id and x.status = 'blocked') then
    insert into public.referral_rewards (referrer_id, slab_id, invite_id, reward_label, reward_value)
    select r.referrer_id, s.id, r.id, s.reward_label, s.reward_value
      from public.referral_slabs s where s.active and s.kind = 'each_enrolled'
    on conflict do nothing;
  end if;
  return 'ENROLLED';
end; $fn$;

-- 5 · triggers (a referral failure never blocks the payment / enrolment write; it is logged instead)
create or replace function public.referral__on_payment_trg()
returns trigger language plpgsql security definer set search_path to '' as $fn$
declare v text;
begin
  begin
    v := public.referral__on_paid(new.lead_id, new.payment_ref);
  exception when others then
    v := 'PAID_HOOK_ERROR';
  end;
  if v <> 'NO_INVITE' then
    begin
      insert into public.referral_invite_attempts (user_id, code, source) values (new.lead_id, v, 'db');
    exception when others then null;
    end;
  end if;
  return null;
end; $fn$;

create or replace function public.referral__on_enrollment_trg()
returns trigger language plpgsql security definer set search_path to '' as $fn$
declare v text;
begin
  if new.enrollment_stage = 'approved' and (tg_op = 'INSERT' or coalesce(old.enrollment_stage, '') <> 'approved') then
    begin
      v := public.referral__on_enrolled(new.lead_id);
    exception when others then
      v := 'ENROLLED_HOOK_ERROR';
    end;
    if v <> 'NO_INVITE' then
      begin
        insert into public.referral_invite_attempts (user_id, code, source) values (new.lead_id, v, 'db');
      exception when others then null;
      end;
    end if;
  end if;
  return null;
end; $fn$;

drop trigger if exists trg_referral_on_payment on public.vsat_payments;
create trigger trg_referral_on_payment after insert on public.vsat_payments
  for each row execute function public.referral__on_payment_trg();
drop trigger if exists trg_referral_on_enrollment on public.application_manager;
create trigger trg_referral_on_enrollment after insert or update of enrollment_stage on public.application_manager
  for each row execute function public.referral__on_enrollment_trg();

-- 6 · the "your friend paid" outbox — for the server (service_role). Body: { limit?: 1–100 }
create or replace function public.referral_notify_claim(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_mode   text := public.referral__setting('referral_send', 'off');
  v_live   text := public.referral__setting('referral_live', 'off');
  v_tpl    text := nullif(public.referral__setting('referral_paid_wa_template', 'none'), 'none');
  v_temail text := nullif(public.referral__setting('referral_test_email', 'none'), 'none');
  v_tphone text := nullif(public.referral__setting('referral_test_phone', 'none'), 'none');
  v_lim int := 50; v_claimed uuid[]; v_now timestamptz := now();
begin
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object' or exists (select 1 from jsonb_object_keys(p) k where k <> 'limit') then
    return jsonb_build_object('ok', false, 'error', 'bad_request');
  end if;
  if p ? 'limit' then
    if coalesce(p->>'limit', '') !~ '^[0-9]{1,3}$' then return jsonb_build_object('ok', false, 'error', 'bad_request'); end if;
    v_lim := least(greatest((p->>'limit')::int, 1), 100);
  end if;
  if v_mode not in ('test', 'live') or v_live not in ('campus', 'on') then
    return jsonb_build_object('ok', true, 'mode', 'off', 'jobs', '[]'::jsonb);
  end if;
  if v_mode = 'test' and v_temail is null and v_tphone is null then
    return jsonb_build_object('ok', true, 'mode', 'off', 'why', 'no_test_recipient', 'jobs', '[]'::jsonb);
  end if;

  -- blocked referrer → never sent
  update public.referral_notifications n set status = 'skipped', last_error = 'blocked', claimed_at = null
   where n.status in ('pending', 'failed', 'sending')
     and exists (select 1 from public.referral_referrers x where x.user_id = n.referrer_id and x.status = 'blocked');
  -- 5 tries used → stop
  update public.referral_notifications n
     set status = case when cardinality(n.sent_channels) > 0 then 'sent' else 'skipped' end,
         last_error = case when cardinality(n.sent_channels) > 0 then n.last_error else coalesce(n.last_error, 'gave_up') end,
         claimed_at = null
   where n.attempts >= 5
     and (n.status = 'failed' or (n.status = 'sending' and n.claimed_at < v_now - interval '10 minutes'));

  with cand as (
    select n.id from public.referral_notifications n
      cross join lateral public.referral__contact(n.referrer_id) k
     where n.attempts < 5
       and (n.status = 'pending'
            or (n.status = 'failed' and n.claimed_at < v_now - interval '5 minutes')
            or (n.status = 'sending' and n.claimed_at < v_now - interval '10 minutes'))
       and (   (not ('email' = any (n.sent_channels))
                and case when v_mode = 'test' then v_temail is not null
                         else k.email is not null and not public.referral__opted_out(null, k.email) end)
            or (not ('whatsapp' = any (n.sent_channels)) and v_tpl is not null
                and case when v_mode = 'test' then v_tphone is not null
                         else k.phone is not null and not public.referral__opted_out(k.phone, null) end))
     order by n.created_at
     limit v_lim
       for update of n skip locked
  ), upd as (
    update public.referral_notifications n set status = 'sending', claimed_at = v_now, attempts = n.attempts + 1
      from cand where n.id = cand.id returning n.id
  )
  select array_agg(upd.id) into v_claimed from upd;

  return jsonb_build_object('ok', true, 'mode', v_mode, 'jobs', coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', n.id, 'claimed_at', n.claimed_at, 'attempt', n.attempts, 'kind', n.kind,
             'referrer_name', public.referral__display_name(n.referrer_id),
             'friend_name', i.friend_name, 'paid_count', n.paid_count,
             'email', case when 'email' = any (n.sent_channels) then null
                           when v_mode = 'test' then v_temail
                           when k.email is null or public.referral__opted_out(null, k.email) then null
                           else k.email end,
             'phone', case when 'whatsapp' = any (n.sent_channels) or v_tpl is null then null
                           when v_mode = 'test' then v_tphone
                           when k.phone is null or public.referral__opted_out(k.phone, null) then null
                           else k.phone end,
             'wa_template', v_tpl) order by n.created_at)
      from public.referral_notifications n
      join public.referral_invites i on i.id = n.invite_id
      cross join lateral public.referral__contact(n.referrer_id) k
     where n.id = any (v_claimed)), '[]'::jsonb));
end; $fn$;

-- Body: { id, claimed_at, sent: [...], failed: [...], error?: short code }
create or replace function public.referral_notify_done(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  r public.referral_notifications%rowtype; v_id uuid; v_claimed timestamptz; v_sent text[]; v_failed text[]; v_err text;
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

  select * into r from public.referral_notifications where id = v_id for update;
  if not found or r.status <> 'sending' or r.claimed_at is distinct from v_claimed then
    return jsonb_build_object('ok', false, 'error', 'not_claimed');
  end if;
  select coalesce(array_agg(distinct c order by c), '{}') into v_all from unnest(r.sent_channels || v_sent) c;

  if cardinality(v_failed) > 0 then
    update public.referral_notifications
       set status = 'failed', sent_channels = v_all, last_error = coalesce(v_err, 'send_failed'),
           sent_at = case when cardinality(v_sent) > 0 then now() else sent_at end,
           test = test or (v_test and cardinality(v_sent) > 0)
     where id = v_id;
  elsif cardinality(v_all) > 0 then
    update public.referral_notifications
       set status = 'sent', sent_channels = v_all, last_error = null, sent_at = coalesce(sent_at, now()), test = test or v_test
     where id = v_id;
  else
    update public.referral_notifications set status = 'pending', last_error = coalesce(v_err, 'no_channel') where id = v_id;
  end if;
  return jsonb_build_object('ok', true);
end; $fn$;

-- 7 · settings: one new key, referral_paid_wa_template ('none' clears). Otherwise the 0235 setter / list, unchanged.
create or replace function public.referral_admin_setting_set(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_key text := p->>'key'; v_val text := lower(nullif(btrim(p->>'value'), '')); v_fee int; n int; ok boolean;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if v_key is null or v_key not in ('referral_live', 'referral_applicant_rule', 'referral_new_lead_only', 'referral_valid_hours',
                                    'referral_friend_discount', 'referral_resend_limit', 'referral_daily_invite_cap',
                                    'referral_live_invite_cap', 'referral_send', 'referral_wa_template', 'referral_test_email',
                                    'referral_test_phone', 'referral_paid_wa_template') then
    return jsonb_build_object('ok', false, 'error', 'bad_key');
  end if;
  if v_val is null then return jsonb_build_object('ok', false, 'error', 'bad_value'); end if;
  if v_key = 'referral_live' then ok := v_val in ('off', 'campus', 'on');
  elsif v_key = 'referral_applicant_rule' then ok := v_val in ('paid', 'registered');
  elsif v_key = 'referral_new_lead_only' then ok := v_val in ('on', 'off');
  -- 0235 · sending: 'none' clears a value
  elsif v_key = 'referral_send' then ok := v_val in ('off', 'test', 'live');
  elsif v_key in ('referral_wa_template', 'referral_paid_wa_template') then ok := v_val = 'none' or v_val ~ '^[a-z0-9_]{1,128}$';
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
    'referral_test_phone',       public.referral__setting('referral_test_phone', 'none'),
    'referral_paid_wa_template', public.referral__setting('referral_paid_wa_template', 'none'));
end; $fn$;

-- 8 · access
revoke all on function public.referral__contact(uuid) from public, anon, authenticated;
revoke all on function public.referral__on_paid(uuid, text) from public, anon, authenticated;
revoke all on function public.referral__on_enrolled(uuid) from public, anon, authenticated;
revoke all on function public.referral__on_payment_trg() from public, anon, authenticated;
revoke all on function public.referral__on_enrollment_trg() from public, anon, authenticated;
revoke all on function public.referral_notify_claim(jsonb) from public, anon, authenticated;
revoke all on function public.referral_notify_done(jsonb) from public, anon, authenticated;
grant execute on function public.referral_notify_claim(jsonb) to service_role;
grant execute on function public.referral_notify_done(jsonb) to service_role;
-- (referral_admin_setting_set / referral_admin_settings keep their 0231 grants: CREATE OR REPLACE does not change them)
