-- Rollback of 0235_referral_sending. Puts back the 0231 / 0234 functions and removes the sending state.
-- Invites closed as "not sent" stay cancelled (0231 allows any cancel reason); their coupons stay off.

drop function if exists public.referral_send_done(jsonb);
drop function if exists public.referral_send_claim(jsonb);
drop function if exists public.referral__opted_out(text, text);
drop function if exists public.referral__display_name(uuid);

create or replace function public.referral_admin_setting_set(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_key text := p->>'key'; v_val text := lower(nullif(btrim(p->>'value'), '')); v_fee int; n int; ok boolean;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  if v_key is null or v_key not in ('referral_live', 'referral_applicant_rule', 'referral_new_lead_only', 'referral_valid_hours',
                                    'referral_friend_discount', 'referral_resend_limit', 'referral_daily_invite_cap',
                                    'referral_live_invite_cap') then
    return jsonb_build_object('ok', false, 'error', 'bad_key');
  end if;
  if v_val is null then return jsonb_build_object('ok', false, 'error', 'bad_value'); end if;
  if v_key = 'referral_live' then ok := v_val in ('off', 'campus', 'on');
  elsif v_key = 'referral_applicant_rule' then ok := v_val in ('paid', 'registered');
  elsif v_key = 'referral_new_lead_only' then ok := v_val in ('on', 'off');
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
    'referral_live_invite_cap',  public.referral__setting('referral_live_invite_cap', '20'));
end; $fn$;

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
               'status', x.es, 'expires_at', x.expires_at, 'created_at', x.created_at,
               'paid_at', x.paid_at, 'enrolled_at', x.enrolled_at) order by x.created_at desc)
        from (select * from inv order by created_at desc limit 200) x), '[]'::jsonb),
    'rewards', coalesce((
      select jsonb_agg(jsonb_build_object('label', w.reward_label, 'status', w.status,
                                          'earned_at', w.earned_at, 'sent_at', w.sent_at) order by w.earned_at desc)
        from public.referral_rewards w where w.referrer_id = v_uid and w.status <> 'cancelled'), '[]'::jsonb))
  into v;
  return v;
end; $fn$;

delete from public.app_flags where key in ('referral_send', 'referral_wa_template', 'referral_test_email', 'referral_test_phone');

update public.referral_invites set send_status = 'pending' where send_status = 'sending';
update public.referral_invites set send_status = 'failed' where send_status = 'skipped';
alter table public.referral_invites drop constraint if exists referral_invites_send_status_check;
alter table public.referral_invites add constraint referral_invites_send_status_check
  check (send_status in ('pending', 'sent', 'failed'));
drop index if exists public.referral_invites_send_idx;
alter table public.referral_invites drop column if exists send_test;
alter table public.referral_invites drop column if exists sent_at;
alter table public.referral_invites drop column if exists sent_channels;
alter table public.referral_invites drop column if exists send_claimed_at;
