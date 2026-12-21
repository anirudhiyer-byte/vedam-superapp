-- Rollback of 0251_referral_review_flag.sql
--
-- Puts back the exact 0240 rewards queue and the exact 0232 cleanup (copied from those files, not retyped),
-- then drops the signal function and the signal table. The review flags and their hashes are LOST: an admin who
-- still needs them should note the flagged rewards first (Rewards Queue). Invites, rewards and payments are untouched.
-- Deploy the web app without the review badge first (the old page ignores the two extra fields, so order is not critical).

-- 1. rewards queue as in 0240
create or replace function public.referral_admin_rewards(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare
  v_ref uuid; v_status text := nullif(p->>'status', '');
  v_lim int := case when p->>'limit' ~ '^[0-9]{1,4}$' then least(greatest((p->>'limit')::int, 1), 500) else 100 end;
  v_off int := case when p->>'offset' ~ '^[0-9]{1,6}$' then (p->>'offset')::int else 0 end;
  v jsonb;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  begin v_ref := nullif(p->>'referrer_id', '')::uuid;
  exception when others then return jsonb_build_object('ok', false, 'error', 'bad_referrer_id'); end;
  with f as (
    select w.*, r.code referrer_code, r.kind referrer_kind, coalesce(pr.full_name, u.email) referrer_name,
           u.email referrer_email, u.phone referrer_phone, ri.friend_name
      from public.referral_rewards w
      join public.referral_referrers r on r.user_id = w.referrer_id
      left join public.profiles pr on pr.id = w.referrer_id
      left join auth.users u on u.id = w.referrer_id
      left join public.referral_invites ri on ri.id = w.invite_id
     where (v_ref is null or w.referrer_id = v_ref)
  )
  select jsonb_build_object(
    'ok', true,
    'counts', jsonb_build_object(
      'earned', (select count(*) from f where status = 'earned'), 'approved', (select count(*) from f where status = 'approved'),
      'sent', (select count(*) from f where status = 'sent'), 'cancelled', (select count(*) from f where status = 'cancelled')),
    'total', (select count(*) from f where v_status is null or f.status = v_status),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', x.id, 'referrer_id', x.referrer_id, 'referrer_name', x.referrer_name, 'referrer_code', x.referrer_code,
               'referrer_kind', x.referrer_kind, 'referrer_email', x.referrer_email, 'referrer_phone', x.referrer_phone,
               'friend_name', x.friend_name, 'reward_label', x.reward_label, 'reward_value', x.reward_value,
               'status', x.status, 'note', x.note, 'earned_at', x.earned_at, 'approved_at', x.approved_at,
               'sent_at', x.sent_at, 'cancelled_at', x.cancelled_at) order by x.earned_at desc)
        from (select * from f where v_status is null or f.status = v_status order by earned_at desc limit v_lim offset v_off) x),
      '[]'::jsonb))
  into v;
  return v;
end; $fn$;

-- 2. cleanup as in 0232
create or replace function public.referral__cleanup_logs()
returns integer language plpgsql security definer set search_path to '' as $fn$
declare n int;
begin
  delete from public.referral_invite_attempts where created_at < now() - interval '90 days';
  get diagnostics n = row_count;
  return n;
end; $fn$;
revoke all on function public.referral__cleanup_logs() from public, anon, authenticated, service_role;

-- 3. the signal writer and its table
drop function if exists public.referral_note_signal(jsonb);
drop table if exists public.referral_invite_signals;
