-- Referral Program · Phase 3 (sending) · database tests for migration 0235 — STAGING ONLY
--
-- How to run: apply 0231, 0232, 0234 and 0235 on staging, then paste this whole file into the staging SQL editor or run
-- it through the Supabase MCP. The last statement returns one row per test: test | pass | detail.
-- Everything runs inside a block that is rolled back at the end (ZDONE): nothing stays (settings included).
-- Fake data only: @example.invalid e-mails, phones 60000004xx. Refuses to run unless app_flags.environment = 'staging'.
-- The claim / done functions are for the server (service_role); here they are called as the owner, and the access test
-- checks that logged-in users and anon are refused.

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
  values (p_uid, now(), 'ZZSEND-' || p_uid::text, 'cashfree', 1000);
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

-- make an invite the normal way (as the referrer) and return its id
create or replace function pg_temp.inv(p_uid uuid, p_body jsonb)
returns uuid language plpgsql as $$
declare r jsonb;
begin
  r := pg_temp.call_as(p_uid, format('select public.referral_create_invite(%L::jsonb)', p_body::text));
  if r->>'code' is distinct from 'OK' then raise exception 'invite setup failed: %', r; end if;
  return (r->>'invite_id')::uuid;
end $$;

create or replace function pg_temp.claim(p jsonb)
returns jsonb language sql as $$ select public.referral_send_claim(p); $$;

-- the job for one invite inside a claim answer (or null)
create or replace function pg_temp.job(p_claim jsonb, p_id uuid)
returns jsonb language sql as $$
  select j from jsonb_array_elements(coalesce(p_claim->'jobs', '[]'::jsonb)) j where j->>'id' = p_id::text;
$$;

create or replace function pg_temp.run_referral_sending_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  t_name text[] := '{}'; t_pass boolean[] := '{}'; t_det text[] := '{}';
  adm uuid; r1 uuid; r2 uuid; r3 uuid; a uuid; b uuid; c uuid; d uuid; e uuid; f uuid; g uuid;
  r jsonb; r2j jsonb; j jsonb; i public.referral_invites%rowtype; n int; ok boolean; s text;
begin
  if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
    raise exception 'referral tests run on STAGING only (app_flags.environment <> staging)';
  end if;

  begin -- everything below is rolled back at the end (ZDONE)
    adm := pg_temp.mk_user('zzsend-adm@example.invalid', '+916000000401');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    r1 := pg_temp.mk_user('zzsend-r1@example.invalid', '+916000000402', 'Riya Sharma');  perform pg_temp.mk_paid(r1);
    r2 := pg_temp.mk_user('zzsend-r2@example.invalid', '+916000000403', 'Win prizes at evil.com');  perform pg_temp.mk_paid(r2);
    r3 := pg_temp.mk_user('zzsend-r3@example.invalid', '+916000000404', 'Ra' || chr(8238) || 'hul');  perform pg_temp.mk_paid(r3);
    perform pg_temp.flag('referral_live', 'on');
    perform pg_temp.flag('referral_applicant_rule', 'paid');
    perform pg_temp.flag('referral_new_lead_only', 'off');
    perform pg_temp.flag('referral_daily_invite_cap', '10');
    perform pg_temp.flag('referral_live_invite_cap', '20');
    perform pg_temp.flag('referral_resend_limit', '1');
    perform pg_temp.flag('referral_valid_hours', '48');
    perform pg_temp.flag('referral_send', 'off');
    delete from public.app_flags where key in ('referral_wa_template', 'referral_test_email', 'referral_test_phone');
    -- leave other people's staging invites out of this run: only ours can be claimed
    update public.referral_invites set send_status = 'sent' where send_status in ('pending', 'failed', 'sending');

    a := pg_temp.inv(r1, '{"friend_name":"Friend A","friend_phone":"6000000410","friend_email":"zzsend-a@example.invalid"}');
    b := pg_temp.inv(r1, '{"friend_name":"Friend B","friend_phone":"6000000411"}');
    c := pg_temp.inv(r1, '{"friend_name":"Friend C","friend_email":"zzsend-c@example.invalid"}');

    -- S1 · access
    r := pg_temp.call_as(r1, 'select public.referral_send_claim(''{}''::jsonb)');
    r2j := pg_temp.call_as(null, 'select public.referral_send_done(''{}''::jsonb)', true);
    t_name := t_name || text 'S1a claim / done: a logged-in user and anon are refused'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r2j->>'sqlstate' = '42501');
    r := pg_temp.call_as(r1, format('select to_jsonb(public.referral__display_name(%L::uuid))', r1));
    r2j := pg_temp.call_as(r1, 'select to_jsonb(public.referral__opted_out(''916000000410'', null))');
    t_name := t_name || text 'S1b private helpers: a logged-in user is refused'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'sqlstate' = '42501' and r2j->>'sqlstate' = '42501');

    -- S2 · switch off → nothing handed out, nothing changed
    r := pg_temp.claim('{}');
    select * into i from public.referral_invites where id = a;
    t_name := t_name || text 'S2 referral_send off: no jobs, invite untouched'; t_det := t_det || (r::text || ' ' || i.send_status || '/' || i.send_attempts);
    t_pass := t_pass || (r->>'mode' = 'off' and jsonb_array_length(r->'jobs') = 0 and i.send_status = 'pending' and i.send_attempts = 0);

    -- S3 · sending on but the feature off → off
    perform pg_temp.flag('referral_send', 'live');
    perform pg_temp.flag('referral_live', 'off');
    r := pg_temp.claim('{}');
    t_name := t_name || text 'S3 referral_live off: nothing is sent'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'mode' = 'off' and jsonb_array_length(r->'jobs') = 0);
    perform pg_temp.flag('referral_live', 'on');

    -- S4 · test mode needs a test recipient
    perform pg_temp.flag('referral_send', 'test');
    r := pg_temp.claim('{}');
    t_name := t_name || text 'S4 test mode without a test e-mail / phone: off'; t_det := t_det || r::text;
    t_pass := t_pass || (r->>'mode' = 'off' and r->>'why' = 'no_test_recipient');

    -- S5 · test mode, test e-mail only, no template: A (phone + e-mail) goes to the test e-mail only
    perform pg_temp.flag('referral_test_email', 'zzsend-test@example.invalid');
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(a)));
    j := pg_temp.job(r, a);
    select * into i from public.referral_invites where id = a;
    t_name := t_name || text 'S5 test mode: job goes to the test e-mail, no WhatsApp without a template';
    t_det := t_det || coalesce(j::text, r::text);
    t_pass := t_pass || (r->>'mode' = 'test' and j->>'email' = 'zzsend-test@example.invalid' and j->'phone' = 'null'::jsonb
                         and j->>'referrer_name' = 'Riya Sharma' and j->>'token' ~ '^[0-9a-f]{32}$' and j->>'coupon_code' ~ '^REF'
                         and (j->>'discount')::numeric = i.discount_amount and i.send_status = 'sending' and i.send_attempts = 1);

    -- S6 · a claimed invite is not handed out again
    r2j := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(a)));
    t_name := t_name || text 'S6 claimed invite is not claimed twice'; t_det := t_det || r2j::text;
    t_pass := t_pass || (jsonb_array_length(r2j->'jobs') = 0);

    -- S7 · only the claim holder may finish
    r2j := public.referral_send_done(jsonb_build_object('id', a, 'claimed_at', '2020-01-01T00:00:00Z', 'sent', '["email"]'::jsonb, 'failed', '[]'::jsonb));
    t_name := t_name || text 'S7 done with another claim time: not_claimed'; t_det := t_det || r2j::text;
    t_pass := t_pass || (r2j->>'error' = 'not_claimed');

    -- S8 · done: e-mail went out (test)
    r2j := public.referral_send_done(jsonb_build_object('id', a, 'claimed_at', j->>'claimed_at', 'sent', '["email"]'::jsonb, 'failed', '[]'::jsonb));
    select * into i from public.referral_invites where id = a;
    t_name := t_name || text 'S8 done: sent, status sent, channel email, marked as a test send';
    t_det := t_det || (r2j::text || ' ' || i.send_status || ' ' || i.status || ' ' || i.sent_channels::text || ' test=' || i.send_test);
    t_pass := t_pass || ((r2j->>'ok')::boolean and i.send_status = 'sent' and i.status = 'sent' and i.sent_channels = array['email']
                         and i.send_test and i.sent_at is not null);

    -- S9 · done input checks
    r := public.referral_send_done(jsonb_build_object('id', b, 'claimed_at', now(), 'sent', '["sms"]'::jsonb, 'failed', '[]'::jsonb));
    r2j := public.referral_send_done(jsonb_build_object('id', b, 'claimed_at', now(), 'sent', '["email"]'::jsonb, 'failed', '["email"]'::jsonb, 'x', 1));
    t_name := t_name || text 'S9 done: unknown channel / unknown key refused'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'error' = 'bad_request' and r2j->>'error' = 'bad_request');

    -- S10 · live mode, no template: phone-only B waits; e-mail-only C goes to the friend
    perform pg_temp.flag('referral_send', 'live');
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(b, c)));
    j := pg_temp.job(r, c);
    select * into i from public.referral_invites where id = b;
    t_name := t_name || text 'S10 live, no template: phone-only waits (pending), e-mail goes to the friend';
    t_det := t_det || (r::text || ' B=' || i.send_status);
    t_pass := t_pass || (pg_temp.job(r, b) is null and i.send_status = 'pending' and j->>'email' = 'zzsend-c@example.invalid');
    perform public.referral_send_done(jsonb_build_object('id', c, 'claimed_at', j->>'claimed_at', 'sent', '[]'::jsonb, 'failed', '["email"]'::jsonb, 'error', 'SMTP 500: Boom'));

    -- S11 · a failure is retried only after 5 minutes, and only the failed channel
    select * into i from public.referral_invites where id = c;
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(c)));
    t_name := t_name || text 'S11a failed: kept as failed with a short error code, not retried at once';
    t_det := t_det || (i.send_status || ' ' || coalesce(i.last_send_error, '-') || ' ' || r::text);
    t_pass := t_pass || (i.send_status = 'failed' and i.last_send_error = 'smtp 500: boom' and jsonb_array_length(r->'jobs') = 0);
    update public.referral_invites set send_claimed_at = now() - interval '6 minutes' where id = c;
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(c)));
    t_name := t_name || text 'S11b after 5 minutes it is claimed again (try 2)'; t_det := t_det || r::text;
    t_pass := t_pass || ((pg_temp.job(r, c)->>'attempt')::int = 2);

    -- S12 · template set: A2 (phone + e-mail) to the friend on both; WhatsApp fails, e-mail goes → only WhatsApp retried
    perform pg_temp.flag('referral_wa_template', 'referral_invite_v1');
    d := pg_temp.inv(r1, '{"friend_name":"Friend D","friend_phone":"6000000412","friend_email":"zzsend-d@example.invalid"}');
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(d)));
    j := pg_temp.job(r, d);
    t_name := t_name || text 'S12a live + template: job has the friend''s phone, e-mail and the template';
    t_det := t_det || coalesce(j::text, r::text);
    t_pass := t_pass || (j->>'phone' = '916000000412' and j->>'email' = 'zzsend-d@example.invalid' and j->>'wa_template' = 'referral_invite_v1');
    perform public.referral_send_done(jsonb_build_object('id', d, 'claimed_at', j->>'claimed_at', 'sent', '["email"]'::jsonb, 'failed', '["whatsapp"]'::jsonb));
    update public.referral_invites set send_claimed_at = now() - interval '6 minutes' where id = d;
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(d)));
    j := pg_temp.job(r, d);
    select * into i from public.referral_invites where id = d;
    t_name := t_name || text 'S12b partly sent: status sent, retry carries WhatsApp only (no second e-mail)';
    t_det := t_det || (coalesce(j::text, r::text) || ' ' || i.status || ' ' || i.sent_channels::text);
    t_pass := t_pass || (i.status = 'sent' and i.sent_channels = array['email'] and j->>'phone' = '916000000412' and j->'email' = 'null'::jsonb);
    perform public.referral_send_done(jsonb_build_object('id', d, 'claimed_at', j->>'claimed_at', 'sent', '["whatsapp"]'::jsonb, 'failed', '[]'::jsonb));
    select * into i from public.referral_invites where id = d;
    t_name := t_name || text 'S12c both channels done: sent, channels email + whatsapp, not a test send';
    t_det := t_det || (i.send_status || ' ' || i.sent_channels::text || ' test=' || i.send_test);
    t_pass := t_pass || (i.send_status = 'sent' and i.sent_channels = array['email', 'whatsapp'] and not i.send_test);

    -- S13 · opted out on every given contact → closed as "not sent", coupon off, friend free again
    insert into public.comms_optouts (phone, channel) values ('916000000413', 'whatsapp');
    e := pg_temp.inv(r1, '{"friend_name":"Friend E","friend_phone":"6000000413"}');
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(e)));
    select * into i from public.referral_invites where id = e;
    select active into ok from public.vsat_coupons where id = i.coupon_id;
    r2j := pg_temp.call_as(r1, 'select public.referral_my_invites()');
    select count(*) into n from jsonb_array_elements(r2j->'invites') x where x->>'id' = e::text and x->>'status' = 'not_sent';
    t_name := t_name || text 'S13 opted out: not sent, invite cancelled (not_sent), coupon off, shown as not_sent';
    t_det := t_det || (r::text || ' ' || i.status || '/' || coalesce(i.cancel_reason, '-') || ' coupon=' || ok || ' shown=' || n);
    t_pass := t_pass || (pg_temp.job(r, e) is null and i.status = 'cancelled' and i.cancel_reason = 'not_sent'
                         and i.send_status = 'skipped' and not ok and n = 1);

    -- S14 · five failed tries → closed as "not sent"
    update public.referral_invites set send_attempts = 5, send_status = 'failed', send_claimed_at = now() - interval '1 hour' where id = c;
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(c)));
    select * into i from public.referral_invites where id = c;
    select active into ok from public.vsat_coupons where id = i.coupon_id;
    t_name := t_name || text 'S14 five failed tries: closed as not_sent, coupon off'; t_det := t_det || (i.status || '/' || coalesce(i.cancel_reason, '-') || ' coupon=' || ok);
    t_pass := t_pass || (i.status = 'cancelled' and i.cancel_reason = 'not_sent' and not ok and pg_temp.job(r, c) is null);

    -- S14b · five tries used but e-mail did reach the friend → stop retrying WhatsApp, invite stays "sent"
    update public.referral_invites
       set send_attempts = 5, send_status = 'failed', sent_channels = array['email'], status = 'sent',
           send_claimed_at = now() - interval '1 hour'
     where id = d;
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(d)));
    select * into i from public.referral_invites where id = d;
    t_name := t_name || text 'S14b five tries, one channel reached: send stops, invite stays sent';
    t_det := t_det || (i.send_status || ' ' || i.status);
    t_pass := t_pass || (i.send_status = 'sent' and i.status = 'sent' and pg_temp.job(r, d) is null);

    -- S15 · a stuck try (claimed 11 minutes ago, never finished) is taken back
    f := pg_temp.inv(r1, '{"friend_name":"Friend F","friend_email":"zzsend-f@example.invalid"}');
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(f)));
    update public.referral_invites set send_claimed_at = now() - interval '11 minutes' where id = f;
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(f)));
    t_name := t_name || text 'S15 stuck "sending" after 10 minutes: claimed again (try 2)'; t_det := t_det || r::text;
    t_pass := t_pass || ((pg_temp.job(r, f)->>'attempt')::int = 2);

    -- S16 · expired, and blocked referrer → skipped, never sent
    g := pg_temp.inv(r1, '{"friend_name":"Friend G","friend_email":"zzsend-g@example.invalid"}');
    update public.referral_invites set expires_at = now() - interval '1 minute' where id = g;
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(g)));
    select * into i from public.referral_invites where id = g;
    t_name := t_name || text 'S16a expired before sending: skipped (not_live)'; t_det := t_det || (i.send_status || ' ' || coalesce(i.last_send_error, '-'));
    t_pass := t_pass || (i.send_status = 'skipped' and i.last_send_error = 'not_live' and pg_temp.job(r, g) is null);
    a := pg_temp.inv(r2, '{"friend_name":"Friend H","friend_email":"zzsend-h@example.invalid"}');
    update public.referral_referrers set status = 'blocked' where user_id = r2;
    r := pg_temp.claim(jsonb_build_object('invite_ids', jsonb_build_array(a)));
    select * into i from public.referral_invites where id = a;
    t_name := t_name || text 'S16b blocked referrer: skipped (not_live)'; t_det := t_det || (i.send_status || ' ' || coalesce(i.last_send_error, '-'));
    t_pass := t_pass || (i.send_status = 'skipped' and pg_temp.job(r, a) is null);
    update public.referral_referrers set status = 'active' where user_id = r2;

    -- S17 · referrer name in the message: a name with a link or hidden characters is not used
    t_name := t_name || text 'S17 display name: plain name kept; link or hidden characters → null';
    t_det := t_det || (coalesce(public.referral__display_name(r1), '-') || ' | ' || coalesce(public.referral__display_name(r2), 'null')
                       || ' | ' || coalesce(public.referral__display_name(r3), 'null'));
    t_pass := t_pass || (public.referral__display_name(r1) = 'Riya Sharma' and public.referral__display_name(r2) is null
                         and public.referral__display_name(r3) is null);

    -- S18 · limit and invite_ids
    perform pg_temp.inv(r1, '{"friend_name":"Friend I","friend_email":"zzsend-i@example.invalid"}');
    perform pg_temp.inv(r1, '{"friend_name":"Friend J","friend_email":"zzsend-j@example.invalid"}');
    r := pg_temp.claim('{"limit":1}');
    r2j := pg_temp.claim('{"limit":"x"}');
    t_name := t_name || text 'S18 limit 1 hands out one job; a bad limit is refused'; t_det := t_det || (jsonb_array_length(r->'jobs') || ' ' || r2j::text);
    t_pass := t_pass || (jsonb_array_length(r->'jobs') = 1 and r2j->>'error' = 'bad_request');

    -- S19 · settings: validated and normalised
    r := pg_temp.call_as(adm, 'select public.referral_admin_setting_set(''{"key":"referral_send","value":"maybe"}''::jsonb)');
    r2j := pg_temp.call_as(adm, 'select public.referral_admin_setting_set(''{"key":"referral_wa_template","value":"Bad Name!"}''::jsonb)');
    t_name := t_name || text 'S19a bad send mode and bad template name refused'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'error' = 'bad_value' and r2j->>'error' = 'bad_value');
    r := pg_temp.call_as(adm, 'select public.referral_admin_setting_set(''{"key":"referral_test_phone","value":"+91 98765 43210"}''::jsonb)');
    r2j := pg_temp.call_as(adm, 'select public.referral_admin_setting_set(''{"key":"referral_test_email","value":"ZZ@Example.Invalid"}''::jsonb)');
    t_name := t_name || text 'S19b test phone normalised to 91…, test e-mail lower-cased'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'value' = '919876543210' and r2j->>'value' = 'zz@example.invalid');
    r := pg_temp.call_as(adm, 'select public.referral_admin_setting_set(''{"key":"referral_test_phone","value":"12345"}''::jsonb)');
    r2j := pg_temp.call_as(r1, 'select public.referral_admin_setting_set(''{"key":"referral_send","value":"live"}''::jsonb)');
    t_name := t_name || text 'S19c bad test phone refused; a non-admin cannot change sending'; t_det := t_det || (r::text || ' ' || r2j::text);
    t_pass := t_pass || (r->>'error' = 'bad_value' and r2j->>'sqlstate' = '42501');
    r := pg_temp.call_as(adm, 'select to_jsonb(public.referral_admin_settings())');
    t_name := t_name || text 'S19d admin settings list the four sending keys'; t_det := t_det || r::text;
    t_pass := t_pass || (r ? 'referral_send' and r ? 'referral_wa_template' and r ? 'referral_test_email' and r ? 'referral_test_phone');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;

  return query select x.n, x.p, x.d from unnest(t_name, t_pass, t_det) as x(n, p, d);
end $$;

select * from pg_temp.run_referral_sending_tests();
