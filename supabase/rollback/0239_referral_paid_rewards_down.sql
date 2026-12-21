-- Rollback of 0239_referral_paid_rewards. Removes the Phase 5 triggers, functions, outbox and column, and puts back
-- the 0235 settings setter / list. Invites already moved to paid / enrolled and rewards already earned stay as they
-- are (0231–0238 accept those statuses); coupons switched off stay off.
drop trigger if exists trg_referral_on_payment on public.vsat_payments;
drop trigger if exists trg_referral_on_enrollment on public.application_manager;
drop function if exists public.referral__on_payment_trg();
drop function if exists public.referral__on_enrollment_trg();
drop function if exists public.referral_notify_claim(jsonb);
drop function if exists public.referral_notify_done(jsonb);
drop function if exists public.referral__on_paid(uuid, text);
drop function if exists public.referral__on_enrolled(uuid);
drop function if exists public.referral__contact(uuid);
drop table if exists public.referral_notifications;
drop index if exists public.referral_invites_friend_user_idx;
alter table public.referral_invites drop column if exists reward_counted;
delete from public.app_flags where key = 'referral_paid_wa_template';

-- the 0235 setter and list (exact copies)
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
