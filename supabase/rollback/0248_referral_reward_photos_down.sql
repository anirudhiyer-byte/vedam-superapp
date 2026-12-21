-- Rollback of 0248_referral_reward_photos.sql (reward photos). STAGING FIRST.
-- Deploy order when rolling back: the web app first (it sends image_path / reads `image`), then this file.
--
-- Puts back the exact earlier versions of the three functions (0231 save + list, 0247 menu; their grants are unchanged
-- because CREATE OR REPLACE keeps them), drops the column, then removes the bucket.
-- Guarded like 0096: refuses while the bucket still holds photos, so a rollback never deletes them silently.
-- Empty the bucket in the Storage dashboard first, then run this file.

do $$
begin
  if exists (select 1 from storage.objects where bucket_id = 'referral-rewards') then
    raise exception 'referral-rewards bucket is not empty — remove its photos in the Storage dashboard before rolling back';
  end if;
end $$;

-- 0231 · save a reward (admin)
create or replace function public.referral_admin_slab_save(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_id uuid; v_kind text := p->>'kind'; v_thr int; v_label text := btrim(coalesce(p->>'reward_label', ''));
  v_val numeric; v_active boolean;
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  begin
    v_active := coalesce(nullif(p->>'active', '')::boolean, true);
    v_id := nullif(p->>'id', '')::uuid;
    v_thr := nullif(p->>'threshold', '')::int;
    v_val := nullif(p->>'reward_value', '')::numeric;
  exception when others then return jsonb_build_object('ok', false, 'error', 'bad_value'); end;
  if v_kind is null or v_kind not in ('each_paid', 'paid_milestone', 'each_enrolled') then return jsonb_build_object('ok', false, 'error', 'bad_kind'); end if;
  if v_kind = 'paid_milestone' and (v_thr is null or v_thr not between 1 and 1000) then return jsonb_build_object('ok', false, 'error', 'bad_threshold'); end if;
  if v_kind <> 'paid_milestone' then v_thr := null; end if;
  if char_length(v_label) not between 1 and 120 then return jsonb_build_object('ok', false, 'error', 'bad_label'); end if;
  if v_val is not null and v_val < 0 then return jsonb_build_object('ok', false, 'error', 'bad_value'); end if;
  begin
    if v_id is null then
      insert into public.referral_slabs (kind, threshold, reward_label, reward_value, active, created_by)
      values (v_kind, v_thr, v_label, v_val, v_active, auth.uid()) returning id into v_id;
    else
      update public.referral_slabs set kind = v_kind, threshold = v_thr, reward_label = v_label, reward_value = v_val,
                                       active = v_active, updated_at = now()
       where id = v_id;
      if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
    end if;
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'duplicate_slab');
  end;
  return jsonb_build_object('ok', true, 'id', v_id);
end; $fn$;

-- 0231 · the reward menu for admins
create or replace function public.referral_admin_slabs()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', s.id, 'kind', s.kind, 'threshold', s.threshold, 'reward_label', s.reward_label,
                                        'reward_value', s.reward_value, 'active', s.active, 'updated_at', s.updated_at)
                     order by s.active desc, s.kind, s.threshold nulls first)
      from public.referral_slabs s), '[]'::jsonb);
end; $fn$;

-- 0247 · the reward menu for referrers
create or replace function public.referral_my_reward_menu()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_count int := 0; v jsonb;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;

  -- same rule as "may refer" in referral_my_status: program on, eligible, not blocked
  if public.referral__setting('referral_live', 'off') not in ('campus', 'on')
     or public.referral__eligibility(v_uid) is null
     or exists (select 1 from public.referral_referrers x where x.user_id = v_uid and x.status = 'blocked') then
    return jsonb_build_object('ok', true, 'counted_paid', 0, 'slabs', '[]'::jsonb);
  end if;

  select count(*) into v_count from public.referral_invites i
   where i.referrer_id = v_uid and i.reward_counted and i.status in ('paid', 'enrolled');

  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', s.kind, 'threshold', s.threshold, 'label', s.reward_label, 'value', s.reward_value,
           'earned', (select count(*) from public.referral_rewards w
                       where w.referrer_id = v_uid and w.slab_id = s.id and w.status <> 'cancelled'))
           order by case s.kind when 'each_paid' then 0 when 'paid_milestone' then 1 else 2 end,
                    s.threshold nulls last, s.created_at, s.id), '[]'::jsonb)
    into v
    from public.referral_slabs s where s.active;

  return jsonb_build_object('ok', true, 'counted_paid', v_count, 'slabs', v);
end; $fn$;

-- the column
alter table public.referral_slabs drop constraint if exists referral_slabs_image_path_check;
alter table public.referral_slabs drop column if exists image_path;

-- the (empty) bucket: Supabase's storage.protect_delete trigger blocks direct deletes, so bypass triggers for this
-- transaction only (same as 0096's rollback). The guard at the top already proved it holds no objects.
do $$
begin
  set local session_replication_role = 'replica';
  delete from storage.buckets where id = 'referral-rewards';
  set local session_replication_role = 'origin';
end $$;
