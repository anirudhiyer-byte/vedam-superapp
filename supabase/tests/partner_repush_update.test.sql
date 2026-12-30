-- Elevate / School Connect re-push update — tests for migration 0280 (STAGING ONLY)
--
-- Paste into the staging SQL editor (or run via the Supabase MCP) in ONE call. The last statement returns one
-- row per test: test | pass | detail. Everything is rolled back at the end (ZDONE). Fake data only (ZZT280 /
-- 98880xxxxx / @example.invalid). Refuses to run unless app_flags.environment = 'staging'.
--
-- All of it runs in one transaction, where now() does not move. The helpers stamp created_at / claimed_at with
-- clock_timestamp() so "first claim" and "newest push" are ordered the way separate requests order them.

-- an account the way /api/partner/lead makes it (never signed in); handle_new_user seeds the profile
create or replace function pg_temp.t280_user(p_phone10 text, p_email text default null, p_name text default 'ZZT280 Old Name', p_stream text default 'PCB')
returns uuid language plpgsql as $$
declare u uuid := gen_random_uuid();
begin
  insert into auth.users (id, phone, phone_confirmed_at, email, aud, role, raw_user_meta_data)
  values (u, '91' || p_phone10, now(), p_email, 'authenticated', 'authenticated',
          jsonb_build_object('source', 'partner_seeded', 'consent_given', 'true', 'full_name', p_name, 'stream', p_stream,
                             'utm_source', 'school connect', 'utm_medium', 'zz-school'));
  return u;
end $$;

-- a push stored the way the route stores it
create or replace function pg_temp.t280_push(p_ext text, p_phone text, p_name text, p_email text, p_extra jsonb)
returns uuid language sql as $$
  insert into public.partner_leads (external_id, name, email, phone, utm_source, utm_medium, utm_campaign, extra, created_at)
  values (p_ext, p_name, p_email, p_phone, 'school connect', 'zz-school', 'zz-bdm', p_extra, clock_timestamp())
  returning id
$$;

-- what the route does after it stored the push: owner by external_id (else the account it found / made),
-- partner_materialize, then partner_apply_update when the owner came from the external_id
create or replace function pg_temp.t280_route(p_ext text, p_phone10 text, p_email text, p_fallback uuid, p_apply boolean default true)
returns jsonb language plpgsql as $$
declare o uuid := public.partner_lead_owner('elevate', p_ext); u uuid := coalesce(o, p_fallback); m jsonb; a jsonb;
begin
  m := public.partner_materialize(u, '+91' || p_phone10, p_email);
  update public.partner_leads set claimed_at = clock_timestamp() where id = (m->>'partner_lead_id')::uuid;
  if o is not null and p_apply then a := public.partner_apply_update(u, (m->>'partner_lead_id')::uuid, 'push', false); end if;
  return jsonb_build_object('user', u, 'owner', o, 'row', m->>'partner_lead_id', 'upd', a);
end $$;

create or replace function pg_temp.t280_call(p_uid uuid, p_sql text, p_role text)
returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', p_role)::text, true);
  execute format('set local role %I', p_role);
  execute p_sql into r; reset role; perform set_config('request.jwt.claims', '', true); return coalesce(r, 'null'::jsonb);
exception when others then reset role; perform set_config('request.jwt.claims', '', true); return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.run_0280_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  a uuid; b uuid; c uuid; d uuid; e uuid; f uuid; g uuid; x uuid;
  p1 uuid; p2 uuid; pid uuid; lg uuid;
  r jsonb; r2 jsonb; s text; n int; n2 int;
  pr public.profiles; lm public.lead_manager; ld public.leads; lu public.partner_lead_updates;
  ex_old constant jsonb := '{"stream":"PCB","parent_name":"ZZ Old Parent","parent_mobile":"9888099001"}';
  ex_new constant jsonb := '{"stream":"pcm","parent_name":"ZZ New Parent","parent_mobile":"+91 98880 99002"}';
begin
  begin
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then raise exception 'not staging'; end if;

    -- ── A. first push: fills, never "updates" ──
    p1 := pg_temp.t280_push('zz280-a', '9888000001', 'ZZT280 Old Name', 'zzt280-a-old@example.invalid', ex_old);
    a := pg_temp.t280_user('9888000001', 'zzt280-a-old@example.invalid');
    tn := tn || text 'A an unknown external_id has no owner'; td := td || coalesce(public.partner_lead_owner('elevate', 'zz280-a')::text, 'null');
    tp := tp || (public.partner_lead_owner('elevate', 'zz280-a') is null and public.partner_lead_owner('elevate', '  ') is null and public.partner_lead_owner('elevate', null) is null);
    r := pg_temp.t280_route('zz280-a', '9888000001', 'zzt280-a-old@example.invalid', a);
    select * into lm from public.lead_manager where lead_id = a;
    tn := tn || text 'A after the first push the owner is the account that claimed it'; td := td || (public.partner_lead_owner('elevate', 'zz280-a') = a)::text;
    tp := tp || (public.partner_lead_owner('elevate', 'zz280-a') = a and public.partner_lead_owner(null, ' zz280-a ') = a and public.partner_lead_owner('other', 'zz280-a') is null);
    tn := tn || text 'A first push is unchanged: it does not store parent details'; td := td || coalesce(concat_ws('/', lm.parent_name, lm.parent_phone), '');
    tp := tp || (lm.parent_name is null and lm.parent_phone is null);
    r := public.partner_apply_update(a, p1, 'push', false);
    tn := tn || text 'A a first push is not an update'; td := td || r::text;
    tp := tp || (r->>'applied' = 'false' and r->>'reason' = 'first_push' and not exists (select 1 from public.partner_lead_updates where lead_id = a));

    -- ── B. re-push, student never signed in: everything is corrected, no second account ──
    select count(*) into n from auth.users;
    p2 := pg_temp.t280_push('zz280-a', '9888000002', 'ZZT280 New Name', 'zzt280-a-new@example.invalid', ex_new);
    r := pg_temp.t280_route('zz280-a', '9888000002', 'zzt280-a-new@example.invalid', null);
    select count(*) into n2 from auth.users;
    select * into pr from public.profiles where id = a; select * into lm from public.lead_manager where lead_id = a; select * into ld from public.leads where lead_id = a;
    tn := tn || text 'B the re-push lands on the same account (was: a second account)'; td := td || concat_ws(' ', r->>'owner' = a::text, n2 - n);
    tp := tp || (r->>'owner' = a::text and r->>'user' = a::text and n2 = n and (select claimed_by from public.partner_leads where id = p2) = a);
    tn := tn || text 'B the update is applied and names the changed fields'; td := td || (r->'upd')::text;
    tp := tp || (r->'upd'->>'applied' = 'true' and r->'upd'->'fields' = '["email","mobile","name","parent_mobile","parent_name","stream"]'::jsonb);
    tn := tn || text 'B lead: name, mobile, e-mail, stream, parent name, parent mobile are the new ones';
    td := td || concat_ws('/', lm.registered_name, lm.registered_mobile, lm.registered_email, lm.class_12_stream, lm.parent_name, lm.parent_phone);
    tp := tp || (lm.registered_name = 'ZZT280 New Name' and lm.registered_mobile = '9888000002' and lm.registered_email = 'zzt280-a-new@example.invalid'
                 and lm.class_12_stream = 'PCM' and lm.parent_name = 'ZZ New Parent' and lm.parent_phone = '9888099002');
    tn := tn || text 'B profile: name, stream, e-mail and phone are the new ones'; td := td || concat_ws('/', pr.full_name, pr.stream, pr.email, pr.phone);
    tp := tp || (pr.full_name = 'ZZT280 New Name' and pr.stream = 'PCM' and pr.email = 'zzt280-a-new@example.invalid' and pr.phone = '919888000002');
    tn := tn || text 'B leads (profile trigger) follows'; td := td || concat_ws('/', ld.registered_name, ld.registered_mobile, ld.class_12_stream);
    tp := tp || (ld.registered_name = 'ZZT280 New Name' and ld.registered_mobile = '919888000002' and ld.class_12_stream = 'PCM');
    tn := tn || text 'B login plan: change mobile and e-mail (the route does it through the Auth admin API)';
    td := td || concat_ws(' ', r->'upd'->'login', r->'upd'->>'login_mobile', r->'upd'->>'login_email');
    tp := tp || (r->'upd'->'login' = '{"mobile":"change","email":"change"}'::jsonb and r->'upd'->>'login_mobile' = '+919888000002'
                 and r->'upd'->>'login_email' = 'zzt280-a-new@example.invalid'
                 and (select phone from auth.users where id = a) = '919888000001');   -- SQL never edits auth.users
    lg := (r->'upd'->>'log_id')::uuid;
    select * into lu from public.partner_lead_updates where id = lg;
    tn := tn || text 'B the log keeps before → after'; td := td || left(lu.changed::text, 160);
    tp := tp || (lu.source = 'push' and lu.external_id = 'zz280-a' and lu.lead_id = a and lu.partner_lead_id = p2
                 and lu.changed->'name'->>'from' = 'ZZT280 Old Name' and lu.changed->'name'->>'to' = 'ZZT280 New Name'
                 and lu.changed->'mobile'->>'from' = '9888000001' and lu.changed->'mobile'->>'profile_from' = '919888000001'
                 and lu.changed->'parent_mobile'->>'from' is null and lu.changed->'parent_mobile'->>'to' = '9888099002'
                 and lu.changed->'stream'->>'from' = 'PCB');

    -- ── C. the route reports the login change ──
    r := public.partner_login_result(lg, 'changed', 'failed');
    select * into lu from public.partner_lead_updates where id = lg;
    tn := tn || text 'C login result is stored'; td := td || concat_ws(' ', r, lu.login);
    tp := tp || (r->>'ok' = 'true' and lu.login = '{"mobile":"changed","email":"failed"}'::jsonb);
    tn := tn || text 'C a result that was not planned, a wrong word, an unknown log, no value → refused';
    s := concat_ws(',', public.partner_login_result(lg, 'changed', null)->>'reason', public.partner_login_result(lg, 'done', null)->>'reason',
                        public.partner_login_result(gen_random_uuid(), 'changed', null)->>'reason', public.partner_login_result(lg, null, null)->>'reason',
                        public.partner_login_result(null, 'changed', null)->>'reason');
    td := td || s; tp := tp || (s = 'not_planned,bad_value,not_found,bad_request,bad_request');

    -- ── D. the same push again (replay) changes nothing ──
    -- (the route changed the login mobile in B; do the same here so the account matches the push)
    update auth.users set phone = '919888000002' where id = a;
    select count(*) into n from public.partner_lead_updates where lead_id = a;
    pid := pg_temp.t280_push('zz280-a', '9888000002', 'ZZT280 New Name', 'zzt280-a-new@example.invalid', ex_new);
    r := pg_temp.t280_route('zz280-a', '9888000002', 'zzt280-a-new@example.invalid', null);
    tn := tn || text 'D replay with the same values: only the e-mail login is still open'; td := td || (r->'upd')::text;
    tp := tp || (r->'upd'->>'applied' = 'true' and r->'upd'->'fields' = '[]'::jsonb and r->'upd'->'login' = '{"email":"change"}'::jsonb);
    update auth.users set email = 'zzt280-a-new@example.invalid' where id = a;
    r2 := public.partner_apply_update(a, pid, 'push', false);
    select count(*) into n2 from public.partner_lead_updates where lead_id = a;
    tn := tn || text 'D once the login matches: no_change, and no new log row'; td := td || concat_ws(' ', r2, n2 - n);
    tp := tp || (r2->>'applied' = 'false' and r2->>'reason' = 'no_change' and n2 = n + 1);
    tn := tn || text 'D the open e-mail login on that log row is closed as changed';
    select login::text into s from public.partner_lead_updates where partner_lead_id = pid order by created_at desc limit 1;
    td := td || s; tp := tp || (s::jsonb = '{"email":"changed"}'::jsonb);
    r2 := public.partner_apply_update(a, p2, 'push', false);
    tn := tn || text 'D an older push of the same external_id is refused (not the newest)'; td := td || r2::text;
    tp := tp || (r2->>'reason' = 'not_latest' and (select registered_name from public.lead_manager where lead_id = a) = 'ZZT280 New Name');

    -- ── E. empty values in a re-push never erase ──
    pid := pg_temp.t280_push('zz280-a', '9888000002', null, null, '{"stream":"","parent_name":"  ","parent_mobile":"12345"}');
    r := pg_temp.t280_route('zz280-a', '9888000002', null, null);
    select * into lm from public.lead_manager where lead_id = a; select * into pr from public.profiles where id = a;
    tn := tn || text 'E empty name / e-mail / stream / parent and a 5-digit parent mobile leave the values alone';
    td := td || concat_ws('/', r->'upd'->>'reason', lm.registered_name, lm.registered_email, lm.class_12_stream, lm.parent_name, lm.parent_phone);
    tp := tp || (r->'upd'->>'reason' = 'no_change' and lm.registered_name = 'ZZT280 New Name' and lm.registered_email = 'zzt280-a-new@example.invalid'
                 and lm.class_12_stream = 'PCM' and lm.parent_name = 'ZZ New Parent' and lm.parent_phone = '9888099002' and pr.stream = 'PCM');

    -- ── F. student has signed in: the lead is corrected, the login is kept ──
    p1 := pg_temp.t280_push('zz280-f', '9888000011', 'ZZT280 Old Name', 'zzt280-f-old@example.invalid', ex_old);
    f := pg_temp.t280_user('9888000011', 'zzt280-f-old@example.invalid');
    r := pg_temp.t280_route('zz280-f', '9888000011', 'zzt280-f-old@example.invalid', f);
    update auth.users set last_sign_in_at = now() where id = f;
    update public.lead_manager set parent_name = 'ZZ Kept Parent', parent_phone = '9888099009' where lead_id = f;   -- as a counsellor would
    pid := pg_temp.t280_push('zz280-f', '9888000012', 'ZZT280 New Name', 'zzt280-f-new@example.invalid', '{"stream":"Commerce"}');
    r := pg_temp.t280_route('zz280-f', '9888000012', 'zzt280-f-new@example.invalid', null);
    select * into pr from public.profiles where id = f; select * into lm from public.lead_manager where lead_id = f;
    tn := tn || text 'F lead shows the new mobile, e-mail, name; stream Commerce is stored as Others / Commerce';
    td := td || concat_ws('/', lm.registered_name, lm.registered_mobile, lm.registered_email, lm.class_12_stream, pr.stream, pr.stream_other);
    tp := tp || (lm.registered_name = 'ZZT280 New Name' and lm.registered_mobile = '9888000012' and lm.registered_email = 'zzt280-f-new@example.invalid'
                 and lm.class_12_stream = 'Commerce' and pr.stream = 'Others' and pr.stream_other = 'Commerce' and pr.full_name = 'ZZT280 New Name');
    tn := tn || text 'F login and profile phone / e-mail are kept (held_signed_in), nothing for the route to change';
    td := td || concat_ws(' ', r->'upd'->'login', pr.phone, pr.email, coalesce(r->'upd'->>'login_mobile', 'null'));
    tp := tp || (r->'upd'->'login' = '{"mobile":"held_signed_in","email":"held_signed_in"}'::jsonb and pr.phone = '919888000011'
                 and pr.email = 'zzt280-f-old@example.invalid' and r->'upd'->>'login_mobile' is null and r->'upd'->>'login_email' is null);
    tn := tn || text 'F parents were not in this push: kept'; td := td || concat_ws('/', lm.parent_name, lm.parent_phone);
    tp := tp || (lm.parent_name = 'ZZ Kept Parent' and lm.parent_phone = '9888099009');

    -- ── G. the old bug's duplicate: second account holds the new mobile (catch-up shape) ──
    p1 := pg_temp.t280_push('zz280-g', '9888000021', 'ZZT280 Old Name', null, ex_old);
    g := pg_temp.t280_user('9888000021');
    r := pg_temp.t280_route('zz280-g', '9888000021', null, g);
    p2 := pg_temp.t280_push('zz280-g', '9888000022', 'ZZT280 Old Name', null, '{"stream":"PCB"}');   -- the re-push before 0280 …
    x := pg_temp.t280_user('9888000022');                                                      -- … made a second account
    r := public.partner_materialize(x, '+919888000022', null);
    update public.partner_leads set claimed_at = clock_timestamp() where id = p2;
    tn := tn || text 'G the owner is still the first account'; td := td || (public.partner_lead_owner('elevate', 'zz280-g') = g)::text;
    tp := tp || (public.partner_lead_owner('elevate', 'zz280-g') = g);
    tn := tn || text 'G catch-up list has this re-push for the first account, and no first pushes';
    select string_agg(q.external_id, ',' order by q.external_id) into s from public.partner_repush_pending(500, 0, false) q where q.external_id like 'zz280-%';
    td := td || coalesce(s, 'none');
    tp := tp || (s = 'zz280-g' and exists (select 1 from public.partner_repush_pending(500, 0, false) q where q.lead_id = g and q.partner_lead_id = p2));
    r := public.partner_apply_update(x, p2, 'catchup', false);
    tn := tn || text 'G the second account cannot take the update'; td := td || r::text; tp := tp || (r->>'reason' = 'not_owner');
    r := public.partner_apply_update(g, p2, 'catchup', true);
    tn := tn || text 'G dry run: says what would change, writes nothing'; td := td || r::text;
    tp := tp || (r->>'dry_run' = 'true' and r->>'applied' = 'false' and r->'fields' = '["mobile"]'::jsonb and r->'login' = '{"mobile":"held_in_use"}'::jsonb
                 and (select registered_mobile from public.lead_manager where lead_id = g) = '9888000021'
                 and not exists (select 1 from public.partner_lead_updates where lead_id = g));
    r := public.partner_apply_update(g, p2, 'catchup', false);
    select * into pr from public.profiles where id = g; select * into lm from public.lead_manager where lead_id = g;
    tn := tn || text 'G lead gets the new mobile; login and profile phone wait (held_in_use)'; td := td || concat_ws(' ', r->'login', lm.registered_mobile, pr.phone);
    tp := tp || (r->>'applied' = 'true' and r->'login' = '{"mobile":"held_in_use"}'::jsonb and lm.registered_mobile = '9888000022'
                 and pr.phone = '919888000021' and r->>'login_mobile' is null);
    tn := tn || text 'G it leaves the catch-up list and shows in the retry list';
    td := td || concat_ws(' ', (select count(*) from public.partner_repush_pending(500, 0, false) q where q.external_id = 'zz280-g'),
                               (select count(*) from public.partner_repush_pending(500, 0, true) q where q.external_id = 'zz280-g'));
    tp := tp || (not exists (select 1 from public.partner_repush_pending(500, 0, false) q where q.external_id = 'zz280-g')
                 and exists (select 1 from public.partner_repush_pending(500, 0, true) q where q.lead_id = g and q.partner_lead_id = p2));
    delete from auth.users where id = x;                                                       -- the duplicate account is removed
    tn := tn || text 'G removing the duplicate account removes its profile and lead';
    td := td || concat_ws(' ', (select count(*) from public.profiles where id = x), (select count(*) from public.lead_manager where lead_id = x));
    tp := tp || (not exists (select 1 from public.profiles where id = x) and not exists (select 1 from public.lead_manager where lead_id = x));
    r := public.partner_apply_update(g, p2, 'catchup', false);
    select * into pr from public.profiles where id = g;
    tn := tn || text 'G retry after that: the login may change now, profile phone follows'; td := td || concat_ws(' ', r->'login', r->>'login_mobile', pr.phone);
    tp := tp || (r->>'applied' = 'true' and r->'login' = '{"mobile":"change"}'::jsonb and r->>'login_mobile' = '+919888000022' and pr.phone = '919888000022');
    r2 := public.partner_login_result((r->>'log_id')::uuid, 'changed', null);
    tn := tn || text 'G after the route reports it, the retry list is empty for it';
    td := td || (select count(*) from public.partner_repush_pending(500, 0, true) q where q.external_id = 'zz280-g')::text;
    tp := tp || (r2->>'ok' = 'true' and not exists (select 1 from public.partner_repush_pending(500, 0, true) q where q.external_id = 'zz280-g'));

    -- ── H. new e-mail belongs to another account: lead + profile e-mail change, login e-mail waits ──
    p1 := pg_temp.t280_push('zz280-h', '9888000031', 'ZZT280 H', 'zzt280-h-old@example.invalid', '{}');
    b := pg_temp.t280_user('9888000031', 'zzt280-h-old@example.invalid', 'ZZT280 H');
    r := pg_temp.t280_route('zz280-h', '9888000031', 'zzt280-h-old@example.invalid', b);
    c := pg_temp.t280_user('9888000039', 'zzt280-h-taken@example.invalid', 'ZZT280 Other');
    pid := pg_temp.t280_push('zz280-h', '9888000031', 'ZZT280 H', 'ZZT280-H-Taken@Example.invalid', '{}');
    r := pg_temp.t280_route('zz280-h', '9888000031', 'zzt280-h-taken@example.invalid', null);
    select * into pr from public.profiles where id = b; select * into lm from public.lead_manager where lead_id = b;
    tn := tn || text 'H e-mail in use elsewhere: held_in_use, lead shows it (lower case), the other account is untouched';
    td := td || concat_ws(' ', r->'upd'->'login', lm.registered_email, (select email from public.profiles where id = c));
    tp := tp || (r->'upd'->'login' = '{"email":"held_in_use"}'::jsonb and lm.registered_email = 'zzt280-h-taken@example.invalid'
                 and r->'upd'->>'login_email' is null and (select email from public.profiles where id = c) = 'zzt280-h-taken@example.invalid'
                 and (select full_name from public.profiles where id = c) = 'ZZT280 Other');

    -- ── I. only the external_id is the key: a push without one, or matched only by phone, updates nothing ──
    p1 := pg_temp.t280_push(null, '9888000041', 'ZZT280 I', null, ex_old);
    d := pg_temp.t280_user('9888000041', null, 'ZZT280 I');
    r := pg_temp.t280_route(null, '9888000041', null, d);
    pid := pg_temp.t280_push(null, '9888000041', 'ZZT280 I Changed', null, ex_new);
    r := public.partner_materialize(d, '+919888000041', null);
    r2 := public.partner_apply_update(d, (r->>'partner_lead_id')::uuid, 'push', false);
    tn := tn || text 'I no external_id → no update (fill-only as before)'; td := td || concat_ws(' ', r2, (select registered_name from public.lead_manager where lead_id = d));
    tp := tp || (r2->>'reason' = 'no_external_id' and (select registered_name from public.lead_manager where lead_id = d) = 'ZZT280 I');
    pid := pg_temp.t280_push('zz280-i2', '9888000041', 'ZZT280 I Hijack', null, ex_new);     -- a NEW external_id on a known phone
    r := pg_temp.t280_route('zz280-i2', '9888000041', null, d);
    tn := tn || text 'I a new external_id that only matches by phone is a first push: nothing is overwritten';
    td := td || concat_ws(' ', coalesce((r->'upd')::text, 'no update call'), (select registered_name from public.lead_manager where lead_id = d));
    tp := tp || (r->>'upd' is null and r->>'owner' is null and (select registered_name from public.lead_manager where lead_id = d) = 'ZZT280 I'
                 and public.partner_apply_update(d, pid, 'push', false)->>'reason' = 'first_push');

    -- ── J. bad calls ──
    pid := pg_temp.t280_push('zz280-j', '9888000051', 'ZZT280 J', null, '{}');                -- stored, not claimed
    s := concat_ws(',', public.partner_apply_update(null, pid, 'push', false)->>'reason', public.partner_apply_update(a, null, 'push', false)->>'reason',
                        public.partner_apply_update(a, pid, 'admin', false)->>'reason', public.partner_apply_update(a, gen_random_uuid(), 'push', false)->>'reason',
                        public.partner_apply_update(a, pid, 'push', false)->>'reason',
                        public.partner_apply_update(gen_random_uuid(), (select id from public.partner_leads where external_id = 'zz280-a' order by claimed_at desc limit 1), 'push', false)->>'reason');
    tn := tn || text 'J null ids, wrong source, unknown row, unclaimed row, unknown account → refused'; td := td || s;
    tp := tp || (s = 'bad_request,bad_request,bad_source,not_found,not_claimed,not_owner');
    tn := tn || text 'J list size is bounded (0 → 1 row, 100000 → at most 500), negative offset = 0';
    td := td || concat_ws(' ', (select count(*) from public.partner_repush_pending(0, -5, false)), (select count(*) from public.partner_repush_pending(100000, 0, false)));
    tp := tp || ((select count(*) from public.partner_repush_pending(0, -5, false)) <= 1 and (select count(*) from public.partner_repush_pending(100000, 0, false)) <= 500);

    -- ── K. who can call what ──
    tn := tn || text 'K new functions: server only, empty search_path; the four that write or read tables are definer';
    select string_agg(p.proname, ',') into s from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('partner__p10', 'partner_lead_owner', 'partner_apply_update', 'partner_login_result', 'partner_repush_pending')
       and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute')
            or not has_function_privilege('service_role', p.oid, 'execute') or p.proconfig is distinct from array['search_path=""']
            or (p.proname <> 'partner__p10' and not p.prosecdef));
    td := td || coalesce(s, 'ok'); tp := tp || (s is null);
    select count(*) into n from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public' and p.proname in ('partner__p10', 'partner_lead_owner', 'partner_apply_update', 'partner_login_result', 'partner_repush_pending');
    tn := tn || text 'K exactly five new functions (no stray overloads)'; td := td || n::text; tp := tp || (n = 5);
    r := pg_temp.t280_call(a, format('select public.partner_apply_update(auth.uid(), %L::uuid, ''push'', false)', pid), 'authenticated');
    r2 := pg_temp.t280_call(a, 'select to_jsonb(public.partner_lead_owner(''elevate'', ''zz280-a''))', 'anon');
    tn := tn || text 'K a signed-in student / a visitor cannot call them'; td := td || concat_ws(' ', r->>'sqlstate', r2->>'sqlstate');
    tp := tp || (r->>'sqlstate' = '42501' and r2->>'sqlstate' = '42501');
    r := pg_temp.t280_call(a, 'select to_jsonb(count(*)) from public.partner_lead_updates', 'authenticated');
    tn := tn || text 'K log table: RLS on, no policy, no browser access'; td := td || coalesce(r->>'sqlstate', r::text);
    tp := tp || (r->>'sqlstate' = '42501' and (select relrowsecurity from pg_class where oid = 'public.partner_lead_updates'::regclass)
                 and not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'partner_lead_updates')
                 and not has_table_privilege('anon', 'public.partner_lead_updates', 'select')
                 and not has_table_privilege('authenticated', 'public.partner_lead_updates', 'insert'));
    tn := tn || text 'K external_id lookup uses the index';
    select indexdef into s from pg_indexes where schemaname = 'public' and indexname = 'partner_leads_external_idx';
    td := td || coalesce(s, 'missing'); tp := tp || (s like '%(partner, external_id)%');

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select x.n, x.p, x.d from unnest(tn, tp, td) as x(n, p, d);
end $$;

select test, coalesce(pass, false) as pass, detail from pg_temp.run_0280_tests();
