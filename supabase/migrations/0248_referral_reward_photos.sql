-- 0248 · Referral Program — a product photo for each reward (owner, 16 Dec 2026). STAGING FIRST.
--
-- The owner asked for product photos (not brand logos) in the "Your rewards" list on the referrer's page, uploaded by an
-- admin per reward in Referral Settings, so a photo always belongs to the reward it shows.
--
--   1. referral_slabs.image_path   the photo's path in the bucket, or null. Only server-made names are accepted:
--                                  slabs/<uuid>.png|jpg|webp (CHECK constraint).
--   2. bucket referral-rewards     PUBLIC read (product photos are not personal data; the page loads them by URL), 2 MB,
--                                  PNG / JPEG / WebP only. NO storage.objects policy: browsers can never write here. The
--                                  only writer is the admin route /api/admin/referral/reward-image (service role, admin
--                                  check, size + file-content check, name made by the server).
--   3. referral_admin_slab_save    same as 0231, plus an optional image_path key:
--                                    key absent  → the photo stays as it is (the On/Off switch sends no photo)
--                                    null / ""   → the photo is removed
--                                    a path      → taken exactly as sent (no trimming); must have the server-made shape
--                                                  AND exist in the bucket, else bad_image
--   4. referral_admin_slabs        same as 0231, plus image_path.
--   5. referral_my_reward_menu     same as 0247, plus `image` on a slab ONLY when it has a photo (a slab without a photo
--                                  keeps exactly the 0247 keys).
--
-- Security: every function keeps SECURITY DEFINER, search_path '', and its grants (CREATE OR REPLACE keeps them).
-- The admin functions still refuse non-admins (42501). Nothing is written by the reader functions.
-- Cost: one indexed lookup in storage.objects (bucket_id, name) when an admin saves a photo; nothing extra on reads.
--
-- Rollback: supabase/rollback/0248_referral_reward_photos_down.sql (refuses while the bucket still holds photos)
-- Tests:    supabase/tests/referral_reward_photos.test.sql

-- 1 · the column (server-made names only)
alter table public.referral_slabs add column if not exists image_path text;
alter table public.referral_slabs drop constraint if exists referral_slabs_image_path_check;
alter table public.referral_slabs add constraint referral_slabs_image_path_check
  check (image_path is null or image_path ~ '^slabs/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(png|jpg|webp)$');

-- 2 · the bucket (public read, no write policy)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('referral-rewards', 'referral-rewards', true, 2097152, array['image/png', 'image/jpeg', 'image/webp'])
on conflict (id) do update
  set public = excluded.public, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- 3 · save a reward (admin): 0231 + optional photo
create or replace function public.referral_admin_slab_save(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_id uuid; v_kind text := p->>'kind'; v_thr int; v_label text := btrim(coalesce(p->>'reward_label', ''));
  v_val numeric; v_active boolean;
  -- the path is taken exactly as sent (no trimming): only "" or JSON null mean "remove"
  v_img_set boolean := coalesce(p ? 'image_path', false); v_img text := nullif(p->>'image_path', '');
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
  if v_img_set and v_img is not null and (
       v_img !~ '^slabs/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(png|jpg|webp)$'
       or not exists (select 1 from storage.objects o where o.bucket_id = 'referral-rewards' and o.name = v_img)) then
    return jsonb_build_object('ok', false, 'error', 'bad_image');
  end if;
  begin
    if v_id is null then
      insert into public.referral_slabs (kind, threshold, reward_label, reward_value, active, created_by, image_path)
      values (v_kind, v_thr, v_label, v_val, v_active, auth.uid(), case when v_img_set then v_img end) returning id into v_id;
    else
      update public.referral_slabs set kind = v_kind, threshold = v_thr, reward_label = v_label, reward_value = v_val,
                                       active = v_active, updated_at = now(),
                                       image_path = case when v_img_set then v_img else image_path end
       where id = v_id;
      if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
    end if;
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'duplicate_slab');
  end;
  return jsonb_build_object('ok', true, 'id', v_id);
end; $fn$;

-- 4 · the reward menu for admins: 0231 + image_path
create or replace function public.referral_admin_slabs()
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
begin
  if not public.is_admin() then raise exception 'forbidden' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', s.id, 'kind', s.kind, 'threshold', s.threshold, 'reward_label', s.reward_label,
                                        'reward_value', s.reward_value, 'active', s.active, 'updated_at', s.updated_at,
                                        'image_path', s.image_path)
                     order by s.active desc, s.kind, s.threshold nulls first)
      from public.referral_slabs s), '[]'::jsonb);
end; $fn$;

-- 5 · the reward menu for referrers: 0247 + `image` on a slab that has a photo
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
           || case when s.image_path is not null then jsonb_build_object('image', s.image_path) else '{}'::jsonb end
           order by case s.kind when 'each_paid' then 0 when 'paid_milestone' then 1 else 2 end,
                    s.threshold nulls last, s.created_at, s.id), '[]'::jsonb)
    into v
    from public.referral_slabs s where s.active;

  return jsonb_build_object('ok', true, 'counted_paid', v_count, 'slabs', v);
end; $fn$;
