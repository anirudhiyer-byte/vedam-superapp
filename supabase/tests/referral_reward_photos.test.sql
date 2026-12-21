-- Referral Program · reward photos · database tests for migration 0248 — STAGING ONLY
--
-- How to run: apply 0231 … 0247 and 0248 on staging, then paste this whole file into the staging SQL editor or run it
-- through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays, the fake storage rows included.
-- Fake data only: @example.invalid e-mails, phones 60000009xx. Refuses to run unless app_flags.environment = 'staging'.

create or replace function pg_temp.mk_user(p_email text, p_phone text, p_name text default null)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, phone, aud, role, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
  values (v, p_email, p_phone, 'authenticated', 'authenticated', now(), now(), '{}'::jsonb);
  insert into public.profiles (id, email, phone, full_name) values (v, p_email, p_phone, p_name)
  on conflict (id) do update set email = excluded.email, phone = excluded.phone, full_name = excluded.full_name;
  return v;
end $$;

create or replace function pg_temp.mk_paid(p_uid uuid)
returns void language sql as $$
  insert into public.lead_manager (lead_id) values (p_uid) on conflict (lead_id) do nothing;
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount)
  values (p_uid, now(), 'ZZPHOTO-' || p_uid::text, 'cashfree', 1000);
$$;

create or replace function pg_temp.flag(p_key text, p_val text)
returns void language sql as $$
  insert into public.app_flags (key, value, updated_by) values (p_key, p_val, 'db-test')
  on conflict (key) do update set value = excluded.value, updated_at = now(), updated_by = 'db-test';
$$;

create or replace function pg_temp.call_as(p_uid uuid, p_sql text, p_anon boolean default false)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  if p_anon then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    set local role anon;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
  execute p_sql into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return coalesce(r, 'null'::jsonb);
exception when others then
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return jsonb_build_object('sqlstate', sqlstate);
end $$;

-- a fake photo row in the bucket (rolled back with everything else); returns its path
create or replace function pg_temp.mk_photo(p_ext text default 'png') returns text language plpgsql as $$
declare v text := 'slabs/' || gen_random_uuid()::text || '.' || p_ext;
begin
  insert into storage.objects (bucket_id, name, metadata) values ('referral-rewards', v, jsonb_build_object('mimetype', 'image/' || p_ext));
  return v;
end $$;

create or replace function pg_temp.save_as(p_uid uuid, p_body jsonb) returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.referral_admin_slab_save(%L::jsonb)', p_body::text));
$$;

create or replace function pg_temp.run_referral_reward_photo_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; usr uuid; ph1 text; ph2 text; s_id uuid; r jsonb; m jsonb; d text; bad text; n int := 0;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zzphoto-adm@example.invalid', '+916000000901');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.mk_user('zzphoto-usr@example.invalid', '+916000000902', 'Riya Sharma'); perform pg_temp.mk_paid(usr);
    perform pg_temp.flag('referral_live', 'on');
    perform pg_temp.flag('referral_applicant_rule', 'paid');
    update public.referral_slabs set active = false where active;
    ph1 := pg_temp.mk_photo('png'); ph2 := pg_temp.mk_photo('webp');

    -- P1 · the bucket
    select format('public %s limit %s types %s', b.public, b.file_size_limit, b.allowed_mime_types) into d from storage.buckets b where b.id = 'referral-rewards';
    t_name := t_name || text 'P1 bucket referral-rewards: public read, 2 MB, PNG / JPEG / WebP only'; t_det := t_det || coalesce(d, 'missing');
    t_pass := t_pass || coalesce((select b.public and b.file_size_limit = 2097152 and b.allowed_mime_types = array['image/png', 'image/jpeg', 'image/webp']
                                    from storage.buckets b where b.id = 'referral-rewards'), false);

    -- P2 · no write policy on storage.objects at all (so no browser can write into any bucket, this one included)
    select string_agg(policyname || ':' || cmd, ', ') into d from pg_policies where schemaname = 'storage' and tablename = 'objects' and cmd <> 'SELECT';
    t_name := t_name || text 'P2 storage.objects has no INSERT / UPDATE / DELETE / ALL policy'; t_det := t_det || coalesce(d, 'none');
    t_pass := t_pass || (d is null);

    -- P3 · a logged-in user and an anonymous visitor cannot write a photo row
    r := pg_temp.call_as(usr, 'with i as (insert into storage.objects (bucket_id, name) values (''referral-rewards'', ''slabs/00000000-0000-4000-8000-000000000001.png'') returning 1) select to_jsonb(count(*)) from i');
    m := pg_temp.call_as(null, 'with i as (insert into storage.objects (bucket_id, name) values (''referral-rewards'', ''slabs/00000000-0000-4000-8000-000000000002.png'') returning 1) select to_jsonb(count(*)) from i', true);
    t_name := t_name || text 'P3 a logged-in user and anon cannot write into the bucket (RLS 42501)'; t_det := t_det || format('user %s anon %s', r, m);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and m->>'sqlstate' = '42501');

    -- P4 · the column only takes a server-made name
    begin
      insert into public.referral_slabs (kind, threshold, reward_label, active, image_path) values ('paid_milestone', 77, 'ZZ bad path', false, '../../etc/passwd.png');
      d := 'accepted';
    exception when check_violation then d := 'refused (23514)';
    end;
    t_name := t_name || text 'P4 the column refuses a path that is not slabs/<uuid>.png|jpg|webp'; t_det := t_det || d;
    t_pass := t_pass || (d = 'refused (23514)');

    -- P5 · a non-admin cannot save a reward (photo or not)
    r := pg_temp.save_as(usr, jsonb_build_object('kind', 'each_paid', 'reward_label', 'ZZ each', 'reward_value', 500, 'image_path', ph1));
    t_name := t_name || text 'P5 a non-admin cannot save a reward (42501)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'sqlstate' = '42501');

    -- P6 · right shape but not in the bucket
    r := pg_temp.save_as(adm, jsonb_build_object('kind', 'each_paid', 'reward_label', 'ZZ each', 'reward_value', 500,
                                                 'image_path', 'slabs/' || gen_random_uuid()::text || '.png'));
    t_name := t_name || text 'P6 a well-formed path that is not in the bucket is refused (bad_image)'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'error' = 'bad_image');

    -- P7 · wrong shapes, other buckets' style names, a number
    foreach bad in array array['../' || ph1, 'slabs/abc.png', replace(ph1, '.png', '.gif'), upper(ph1), ph1 || ' ', 'event-banners/' || ph1] loop
      r := pg_temp.save_as(adm, jsonb_build_object('kind', 'each_paid', 'reward_label', 'ZZ each', 'image_path', bad));
      if r->>'error' = 'bad_image' then n := n + 1; end if;
    end loop;
    r := pg_temp.save_as(adm, jsonb_build_object('kind', 'each_paid', 'reward_label', 'ZZ each', 'image_path', 12345));
    if r->>'error' = 'bad_image' then n := n + 1; end if;
    t_name := t_name || text 'P7 seven bad image values are all refused (bad_image)'; t_det := t_det || format('%s of 7 refused', n);
    t_pass := t_pass || (n = 7);
    t_name := t_name || text 'P7b nothing was saved by the refused calls';
    t_det := t_det || (select count(*)::text from public.referral_slabs where reward_label = 'ZZ each');
    t_pass := t_pass || ((select count(*) from public.referral_slabs where reward_label = 'ZZ each') = 0);

    -- P8 · admin adds a reward with a photo
    r := pg_temp.save_as(adm, jsonb_build_object('kind', 'paid_milestone', 'threshold', 3, 'reward_label', 'ZZ three', 'reward_value', 2000, 'image_path', ph1));
    s_id := (r->>'id')::uuid;
    t_name := t_name || text 'P8 an admin saves a new reward with a photo from the bucket'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'ok' = 'true' and (select image_path from public.referral_slabs where id = s_id) = ph1);

    -- P9 · the On/Off switch (no image_path key) keeps the photo
    r := pg_temp.save_as(adm, jsonb_build_object('id', s_id, 'kind', 'paid_milestone', 'threshold', 3, 'reward_label', 'ZZ three', 'reward_value', 2000, 'active', false));
    t_name := t_name || text 'P9 a save without image_path keeps the photo'; t_det := t_det || coalesce((select image_path from public.referral_slabs where id = s_id), 'null');
    t_pass := t_pass || (r->>'ok' = 'true' and (select image_path from public.referral_slabs where id = s_id) = ph1);

    -- P10 · replace, then remove (null and "")
    r := pg_temp.save_as(adm, jsonb_build_object('id', s_id, 'kind', 'paid_milestone', 'threshold', 3, 'reward_label', 'ZZ three', 'active', true, 'image_path', ph2));
    d := (select image_path from public.referral_slabs where id = s_id);
    r := pg_temp.save_as(adm, jsonb_build_object('id', s_id, 'kind', 'paid_milestone', 'threshold', 3, 'reward_label', 'ZZ three', 'active', true, 'image_path', null));
    d := d || ' → ' || coalesce((select image_path from public.referral_slabs where id = s_id), 'null');
    perform pg_temp.save_as(adm, jsonb_build_object('id', s_id, 'kind', 'paid_milestone', 'threshold', 3, 'reward_label', 'ZZ three', 'active', true, 'image_path', ph1));
    r := pg_temp.save_as(adm, jsonb_build_object('id', s_id, 'kind', 'paid_milestone', 'threshold', 3, 'reward_label', 'ZZ three', 'active', true, 'image_path', ''));
    d := d || ' → ' || coalesce((select image_path from public.referral_slabs where id = s_id), 'null');
    t_name := t_name || text 'P10 a new photo replaces the old one; null or "" removes it'; t_det := t_det || d;
    t_pass := t_pass || (d = ph2 || ' → null → null');

    -- P11 · the admin list carries image_path
    perform pg_temp.save_as(adm, jsonb_build_object('id', s_id, 'kind', 'paid_milestone', 'threshold', 3, 'reward_label', 'ZZ three', 'active', true, 'image_path', ph1));
    r := pg_temp.call_as(adm, 'select public.referral_admin_slabs()');
    t_name := t_name || text 'P11 referral_admin_slabs returns image_path';
    t_det := t_det || coalesce((select x->>'image_path' from jsonb_array_elements(r) x where x->>'id' = s_id::text), r::text);
    t_pass := t_pass || ((select x->>'image_path' from jsonb_array_elements(r) x where x->>'id' = s_id::text) = ph1);

    -- P12 · the referrer's menu: `image` only on the slab that has a photo, the other keeps exactly the 0247 keys
    perform pg_temp.save_as(adm, jsonb_build_object('kind', 'each_paid', 'reward_label', 'ZZ each', 'reward_value', 500));
    m := pg_temp.call_as(usr, 'select public.referral_my_reward_menu()');
    t_name := t_name || text 'P12a the menu gives the photo path on the slab that has one';
    t_det := t_det || coalesce((select x::text from jsonb_array_elements(m->'slabs') x where x->>'label' = 'ZZ three'), m::text);
    t_pass := t_pass || ((select x->>'image' from jsonb_array_elements(m->'slabs') x where x->>'label' = 'ZZ three') = ph1);
    d := (select string_agg(k, ',' order by k) from jsonb_array_elements(m->'slabs') x, jsonb_object_keys(x) k where x->>'label' = 'ZZ each');
    t_name := t_name || text 'P12b a slab without a photo keeps exactly the 0247 keys'; t_det := t_det || coalesce(d, m::text);
    t_pass := t_pass || (d = 'earned,kind,label,threshold,value');

    -- P13 · the three functions are still built and granted the same way
    select string_agg(format('%s secdef=%s path=%s anon=%s auth=%s', p.proname, p.prosecdef, p.proconfig,
                             has_function_privilege('anon', p.oid, 'execute'), has_function_privilege('authenticated', p.oid, 'execute')), ' | ' order by p.proname)
      into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname in ('referral_admin_slab_save', 'referral_admin_slabs', 'referral_my_reward_menu');
    t_name := t_name || text 'P13 security definer + empty search_path; anon cannot run them, authenticated can'; t_det := t_det || d;
    t_pass := t_pass || ((select bool_and(p.prosecdef and p.proconfig = array['search_path=""'] and not has_function_privilege('anon', p.oid, 'execute')
                                          and has_function_privilege('authenticated', p.oid, 'execute'))
                            from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname in ('referral_admin_slab_save', 'referral_admin_slabs', 'referral_my_reward_menu')));

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_reward_photo_tests();
