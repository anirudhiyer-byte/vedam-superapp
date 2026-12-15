-- STAGING ONLY · Next Lead concurrency test data (migration 0243).
--
-- Creates 10 callers  cnl-load-01@example.invalid … cnl-load-10@example.invalid  (role caller;
-- ids = md5('cnl-load-<nn>') shaped as a uuid, mint-tokens.mjs computes the same ids)
-- and 300 unassigned CSV leads "CNL Load <n>", phones 7000013001 … 7000013300.
-- .invalid addresses never receive mail; rows are inserted directly (no sign-up, no OTP, no SMS).
--
-- Then it switches calling_autofill + calling_next_lead ON and runs the queue job once, so the
-- 300 leads sit in the pool. It refuses to run if either flag is already on (someone else is
-- testing) — cleanup-test-data.sql switches both back OFF.
--
-- Tell the team first: while the flags are on, every caller on staging sees Next Lead.

do $$
declare
  i int;
  v_uid uuid;
  v_tag text;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'Refusing to run: this is not the staging database (app_flags.environment <> staging).';
  end if;
  if exists (select 1 from public.app_flags where key in ('calling_autofill', 'calling_next_lead') and value = 'on') then
    raise exception 'Refusing to run: calling_autofill or calling_next_lead is already on. Ask the team who is testing.';
  end if;
  if exists (select 1 from public.calling_leads where phone10 between '7000013001' and '7000013300') then
    raise exception 'Test leads already exist. Run cleanup-test-data.sql first.';
  end if;

  for i in 1..10 loop
    v_tag := 'cnl-load-' || lpad(i::text, 2, '0');
    v_uid := (select (substr(h,1,8)||'-'||substr(h,9,4)||'-4'||substr(h,14,3)||'-8'||substr(h,18,3)||'-'||substr(h,21,12))::uuid
              from (select md5(v_tag) h) x);
    insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
    values (v_uid, v_tag || '@example.invalid', 'authenticated', 'authenticated', now(), '{}'::jsonb)
    on conflict (id) do nothing;
    insert into public.profiles (id, email, full_name) values (v_uid, v_tag || '@example.invalid', 'CNL Load ' || i)
    on conflict (id) do update set full_name = excluded.full_name;
    insert into public.user_roles (user_id, role) values (v_uid, 'caller') on conflict do nothing;
  end loop;

  insert into public.calling_leads (name, phone, source)
  select 'CNL Load ' || g, (7000013000 + g)::text, 'csv' from generate_series(1, 300) g;

  update public.app_flags set value = 'on', updated_at = now(), updated_by = 'calling-next-lead-load'
   where key in ('calling_autofill', 'calling_next_lead');
end $$;

select public.calling__tick() as tick,
       (select count(*) from public.calling_queue q join public.calling_leads l on l.id = q.lead_id
         where l.phone10 between '7000013001' and '7000013300' and q.level is not null and q.owner is null) as test_leads_in_pool;
