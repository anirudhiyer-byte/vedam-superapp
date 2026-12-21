-- Referral Program · database tests for migration 0234 (Ma'am's decisions, 14 Dec 2026) — STAGING ONLY
--
--   D3  friend's discount ₹800 · D4 anyone who has not yet paid for the VSAT can be invited (existing leads included)
--
-- How to run: apply 0231, 0232 and 0234 on staging, then paste this whole file into the staging SQL editor or run it
-- through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays (settings included).
-- Fake data only: @example.invalid e-mails, phones 60000003xx. Refuses to run unless app_flags.environment = 'staging'.
-- Logged-in calls are simulated the way PostgREST does it: SET ROLE authenticated + request.jwt.claims {"sub": <uid>}.

-- ── helpers (session-temporary) ────────────────────────────────────────────────
create or replace function pg_temp.mk_user(p_email text, p_phone text default null)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, phone, aud, role, email_confirmed_at, phone_confirmed_at, raw_user_meta_data)
  values (v, p_email, p_phone, 'authenticated', 'authenticated', now(),
          case when p_phone is not null then now() end, '{}'::jsonb);
  insert into public.profiles (id, email, phone) values (v, p_email, p_phone)
  on conflict (id) do update set email = excluded.email, phone = excluded.phone;
  return v;
end $$;

create or replace function pg_temp.mk_paid(p_uid uuid)
returns void language sql as $$
  insert into public.lead_manager (lead_id) values (p_uid) on conflict (lead_id) do nothing;
  insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount)
  values (p_uid, now(), 'ZZDEC-' || p_uid::text, 'cashfree', 1000);
$$;

create or replace function pg_temp.flag(p_key text, p_val text)
returns void language sql as $$
  insert into public.app_flags (key, value, updated_by) values (p_key, p_val, 'db-test')
  on conflict (key) do update set value = excluded.value, updated_at = now(), updated_by = 'db-test';
$$;

-- run SQL as a logged-in user (or as anon); an error comes back as {"sqlstate": ...}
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

create or replace function pg_temp.inv(p_uid uuid, p_body jsonb)
returns jsonb language sql as $$
  select pg_temp.call_as(p_uid, format('select public.referral_create_invite(%L::jsonb)', p_body::text));
$$;

create or replace function pg_temp.friend(p_name text, p_phone text)
returns jsonb language sql as $$ select jsonb_build_object('friend_name', p_name, 'friend_phone', p_phone); $$;

create or replace function pg_temp.friend_mail(p_name text, p_email text)
returns jsonb language sql as $$ select jsonb_build_object('friend_name', p_name, 'friend_email', p_email); $$;

-- ── the tests ──────────────────────────────────────────────────────────────────
create or replace function pg_temp.run_referral_decision_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; ref1 uuid; ref2 uuid; lead1 uuid; pphone uuid; pmail uuid; preg uuid; plm uuid; late uuid;
  r jsonb; r2 jsonb; n int; v_id uuid;
  i public.referral_invites%rowtype; c public.vsat_coupons%rowtype;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    adm  := pg_temp.mk_user('zzdec-adm@example.invalid',  '+916000000301');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    ref1 := pg_temp.mk_user('zzdec-ref1@example.invalid', '+916000000302');  perform pg_temp.mk_paid(ref1);
    ref2 := pg_temp.mk_user('zzdec-ref2@example.invalid', '+916000000303');  perform pg_temp.mk_paid(ref2);
    -- an existing lead who has NOT paid (login + profile + lead row)
    lead1 := pg_temp.mk_user('zzdec-lead1@example.invalid', '+916000000310');
    insert into public.lead_manager (lead_id) values (lead1) on conflict (lead_id) do nothing;
    -- people who HAVE paid, each findable through a different place
    pphone := pg_temp.mk_user('zzdec-pphone@example.invalid', '+916000000320');  perform pg_temp.mk_paid(pphone);
    pmail  := pg_temp.mk_user('zzdec-pmail@example.invalid');                    perform pg_temp.mk_paid(pmail);
    preg   := pg_temp.mk_user('zzdec-preg-login@example.invalid');               perform pg_temp.mk_paid(preg);
    insert into public.vsat_registrations (user_id, full_name, email, phone, registered, registered_at, signup_at)
    values (preg, 'ZZDEC Reg', 'zzdec-preg-login@example.invalid', '+91-60000 00330', true, now(), now());
    plm    := pg_temp.mk_user('zzdec-plm-login@example.invalid');                perform pg_temp.mk_paid(plm);
    update public.lead_manager set registered_email = 'ZZDEC-PLM-Lead@Example.Invalid' where lead_id = plm;
    -- someone who pays only after their first invite has ended
    late   := pg_temp.mk_user('zzdec-late@example.invalid', '+916000000340');

    perform pg_temp.flag('referral_live', 'on');
    perform pg_temp.flag('referral_applicant_rule', 'paid');
    perform pg_temp.flag('referral_resend_limit', '1');
    perform pg_temp.flag('referral_daily_invite_cap', '10');
    perform pg_temp.flag('referral_live_invite_cap', '20');
    perform pg_temp.flag('referral_valid_hours', '48');
    -- the 0234 defaults are tested by removing the rows: the functions must fall back to ₹800 and "new only" off
    delete from public.app_flags where key in ('referral_friend_discount', 'referral_new_lead_only');

    -- 0 · test friend contacts are not already known / paid on this database (outside the rows made above)
    select count(*) into n from unnest(array['916000000350', '916000000351']) f where public.referral__known_contact(f, null);
    t_name := t_name || text '0 fresh test phones are not already known'; t_det := t_det || ('known=' || n); t_pass := t_pass || (n = 0);

    -- 1 · defaults after 0234
    r := pg_temp.call_as(adm, 'select to_jsonb(public.referral_admin_settings())');
    r2 := pg_temp.call_as(ref1, 'select public.referral_my_status()');
    t_name := t_name || text '1 defaults: discount 800, new-only off (admin view and referrer status)';
    t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || (r->>'referral_friend_discount' = '800' and r->>'referral_new_lead_only' = 'off'
                         and (r2->>'friend_discount')::int = 800 and (r2->>'eligible')::boolean);

    -- 2 · a brand-new friend: OK, ₹800 locked into the invite and its one-use coupon
    r := pg_temp.inv(ref1, pg_temp.friend('Fresh Friend', '6000000350'));
    v_id := nullif(r->>'invite_id', '')::uuid;
    select * into i from public.referral_invites where id = v_id;
    select * into c from public.vsat_coupons where id = i.coupon_id;
    t_name := t_name || text '2 new friend: OK, invite and coupon are 800';
    t_det := t_det || (r::text || ' coupon=' || coalesce(c.amount::text, 'none'));
    t_pass := t_pass || (r->>'code' = 'OK' and (r->>'discount')::int = 800 and i.discount_amount = 800
                         and c.amount = 800 and c.coupon_type = 'referral' and c.max_uses = 1);

    -- 3 · an existing lead who has not paid can now be invited (D4)
    r := pg_temp.inv(ref1, pg_temp.friend('Existing Lead', '6000000310'));
    t_name := t_name || text '3 existing unpaid lead: OK'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'OK');

    -- 4 · paid, found by login phone (typed with spaces and +91)
    r := pg_temp.inv(ref1, pg_temp.friend('Paid By Phone', '+91 60000 00320'));
    t_name := t_name || text '4 paid friend (login phone): FRIEND_NOT_NEW'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'FRIEND_NOT_NEW');

    -- 5 · paid, found by login e-mail (typed in capitals)
    r := pg_temp.inv(ref1, pg_temp.friend_mail('Paid By Mail', 'ZZDEC-PMail@Example.Invalid'));
    t_name := t_name || text '5 paid friend (login e-mail): FRIEND_NOT_NEW'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'FRIEND_NOT_NEW');

    -- 6 · paid, phone kept only on the VSAT registration (stored with dashes and spaces)
    r := pg_temp.inv(ref1, pg_temp.friend('Paid By Registration', '6000000330'));
    t_name := t_name || text '6 paid friend (VSAT registration phone only): FRIEND_NOT_NEW'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'FRIEND_NOT_NEW');

    -- 7 · paid, e-mail kept only on the lead row (stored in mixed case)
    r := pg_temp.inv(ref1, pg_temp.friend_mail('Paid By Lead', 'zzdec-plm-lead@example.invalid'));
    t_name := t_name || text '7 paid friend (lead e-mail only): FRIEND_NOT_NEW'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'FRIEND_NOT_NEW');

    -- 8 · a paid friend refused even when the phone is fine but the e-mail matches (either contact is enough)
    r := pg_temp.inv(ref1, jsonb_build_object('friend_name', 'Mixed Contact', 'friend_phone', '6000000351',
                                              'friend_email', 'zzdec-pmail@example.invalid'));
    t_name := t_name || text '8 phone new but e-mail paid: FRIEND_NOT_NEW'; t_det := t_det || r::text; t_pass := t_pass || (r->>'code' = 'FRIEND_NOT_NEW');

    -- 9 · re-send is refused once the friend has paid in the meantime
    r := pg_temp.inv(ref2, pg_temp.friend('Late Payer', '6000000340'));
    update public.referral_invites set expires_at = now() - interval '1 minute' where id = nullif(r->>'invite_id', '')::uuid;
    perform pg_temp.mk_paid(late);
    r2 := pg_temp.inv(ref2, pg_temp.friend('Late Payer', '6000000340'));
    t_name := t_name || text '9 first invite OK; re-send after the friend paid: FRIEND_NOT_NEW';
    t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || (r->>'code' = 'OK' and r2->>'code' = 'FRIEND_NOT_NEW');

    -- 10 · the stricter rule still works when an admin turns it on (lead's e-mail: no live invite on it yet)
    perform pg_temp.flag('referral_new_lead_only', 'on');
    r := pg_temp.inv(ref2, pg_temp.friend_mail('Existing Lead', 'zzdec-lead1@example.invalid'));
    perform pg_temp.flag('referral_new_lead_only', 'off');
    r2 := pg_temp.inv(ref2, pg_temp.friend_mail('Existing Lead', 'zzdec-lead1@example.invalid'));
    t_name := t_name || text '10 new-only rule on: existing lead refused; rule off again: OK';
    t_det := t_det || (r::text || ' ' || r2::text); t_pass := t_pass || (r->>'code' = 'FRIEND_NOT_NEW' and r2->>'code' = 'OK');

    -- 11 · the private helper is not callable by clients
    r := pg_temp.call_as(ref1, 'select to_jsonb(public.referral__friend_paid(''916000000320'', null))');
    r2 := pg_temp.call_as(null, 'select to_jsonb(public.referral__friend_paid(''916000000320'', null))', true);
    t_name := t_name || text '11 referral__friend_paid: logged-in and anon refused'; t_det := t_det || (r::text || ' ' || r2::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501');

    -- 12 · helper answers directly (as the owner): paid true, unpaid lead false, empty false
    t_name := t_name || text '12 helper: paid true, unpaid lead false, nothing false';
    t_det := t_det || (public.referral__friend_paid('916000000320', null)::text || ' '
                       || public.referral__friend_paid('916000000310', 'zzdec-lead1@example.invalid')::text || ' '
                       || public.referral__friend_paid(null, null)::text);
    t_pass := t_pass || (public.referral__friend_paid('916000000320', null)
                         and not public.referral__friend_paid('916000000310', 'zzdec-lead1@example.invalid')
                         and not public.referral__friend_paid(null, null));

    -- 13 · an admin-set discount still wins over the default
    perform pg_temp.flag('referral_friend_discount', '700');
    r := pg_temp.inv(ref2, pg_temp.friend('Admin Price', '6000000352'));
    t_name := t_name || text '13 admin-set discount 700 is used'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'code' = 'OK' and (r->>'discount')::int = 700);

    -- 14 · every refusal above was logged by the 0232 wrapper
    select count(*) into n from public.referral_invite_attempts a
     where a.user_id in (ref1, ref2) and a.code = 'FRIEND_NOT_NEW';
    t_name := t_name || text '14 refusals logged in referral_invite_attempts'; t_det := t_det || ('rows=' || n); t_pass := t_pass || (n >= 6);

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_decision_tests();
