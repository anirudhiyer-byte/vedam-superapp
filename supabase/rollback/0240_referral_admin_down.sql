-- Rollback of 0240_referral_admin.sql (Referral Phase 6 — admin pages). STAGING FIRST.
-- Drops the performance function and its private helper, and puts back the 0231 rewards queue (exact copy: no referrer
-- e-mail / phone / kind). Its grants are unchanged (CREATE OR REPLACE keeps them). Nothing else is touched; no data changes.

drop function if exists public.referral_admin_performance(jsonb);
drop function if exists public.referral__friend_internal(text, uuid);

-- rewards queue: { status?, referrer_id?, limit?, offset? }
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
    select w.*, r.code referrer_code, coalesce(pr.full_name, u.email) referrer_name, ri.friend_name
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
               'friend_name', x.friend_name, 'reward_label', x.reward_label, 'reward_value', x.reward_value,
               'status', x.status, 'note', x.note, 'earned_at', x.earned_at, 'approved_at', x.approved_at,
               'sent_at', x.sent_at, 'cancelled_at', x.cancelled_at) order by x.earned_at desc)
        from (select * from f where v_status is null or f.status = v_status order by earned_at desc limit v_lim offset v_off) x),
      '[]'::jsonb))
  into v;
  return v;
end; $fn$;
