-- Growth → Ads / Influencers · tests for migration 0216 (STAGING ONLY)
--
-- 0216: a row can carry extra UTM keys (aliases); leads arriving on an alias count for the row. A warning lists
-- first-touch keys that look paid (Ads) / influencer (Influencers) and match no row.
-- How to run: apply 0216 on staging, then paste this whole file into the staging SQL editor (or the Supabase MCP).
-- The last statement returns one row per test: test | pass | detail. Everything is rolled back at the end (ZDONE).
-- Fake data only (ZZTEST names, zz* UTMs), dated 2089–2090. A missing utm_* part is stored two ways ("/Google/x" and
-- "Google/x"); both are tested. Refuses to run unless app_flags.environment = 'staging'.

create or replace function pg_temp.ua_user(p_email text)
returns uuid language plpgsql as $$
declare v uuid := gen_random_uuid();
begin
  insert into auth.users (id, email, aud, role, email_confirmed_at, raw_user_meta_data)
  values (v, p_email, 'authenticated', 'authenticated', now(), '{}'::jsonb);
  insert into public.profiles (id, email, full_name) values (v, p_email, 'ZZTEST ' || split_part(p_email, '@', 1))
  on conflict (id) do update set email = excluded.email, full_name = excluded.full_name;
  return v;
end $$;

-- one lead with first-touch source/medium/campaign (a null part is left out of the key, as in production)
create or replace function pg_temp.ua_lead(p_tag text, p_src text, p_med text, p_camp text, p_reg timestamptz,
                                           p_paid timestamptz default null, p_email text default null)
returns uuid language plpgsql as $$
declare u uuid := pg_temp.ua_user('zztest-ua-' || p_tag || '@example.invalid');
begin
  insert into public.lead_manager (lead_id, registered_name, registered_email, utm_source, utm_medium, utm_campaign, created_at, user_registration_date)
  values (u, 'ZZTEST UA ' || p_tag, coalesce(p_email, 'zzua-' || p_tag || '@example.invalid'), p_src, p_med, p_camp, p_reg, p_reg)
  on conflict (lead_id) do update set registered_email = excluded.registered_email, utm_source = excluded.utm_source, utm_medium = excluded.utm_medium,
    utm_campaign = excluded.utm_campaign, created_at = excluded.created_at, user_registration_date = excluded.user_registration_date;
  if p_paid is not null then
    insert into public.vsat_payments (lead_id, paid_at, payment_ref, provider, amount, currency)
    values (u, p_paid, 'ZZTEST-UA-' || p_tag, 'simulated', 500, 'INR');
  end if;
  return u;
end $$;

create or replace function pg_temp.ua_call(p_uid uuid, p_sql text, p_anon boolean default false)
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
  return jsonb_build_object('sqlstate', sqlstate, 'message', sqlerrm);
end $$;

create or replace function pg_temp.ua_rpc(p_fn text, p jsonb)
returns text language sql as $$ select format('select public.%I(%L::jsonb)', p_fn, p::text) $$;

create or replace function pg_temp.ua_row(p_res jsonb, p_id uuid)
returns jsonb language sql as $$ select x from jsonb_array_elements(p_res->'rows') x where x->>'id' = p_id::text $$;

create or replace function pg_temp.ua_key(p_res jsonb, p_key text)
returns jsonb language sql as $$ select x from jsonb_array_elements(p_res->'keys') x where x->>'key' = p_key $$;

create or replace function pg_temp.run_ads_utm_alias_tests()
returns table (test text, pass boolean, detail text) language plpgsql as $$
declare
  tn text[] := '{}'; tp boolean[] := '{}'; td text[] := '{}';
  adm uuid; usr uuid; c1 uuid; c2 uuid; ad1 uuid; ad2 uuid; ad3 uuid; adx uuid; infl uuid; post uuid;
  r jsonb; x jsonb; y jsonb; s text; n int;
  link  text := 'https://one.vedam.org/apply?utm_source=Paid&utm_medium=Google&utm_campaign=ZZTEST_PMAX_UA';
  own   text := 'paid/google/zztest_pmax_ua';
  akey  text := 'google/zztest_pmax_ua';
  uw    text := '{"channel":"ads","from":"2090-01-01","to":"2090-02-28"}';
begin
  begin -- rolled back at the end (ZDONE)
    if coalesce((select value from public.app_flags where key = 'environment'), '') <> 'staging' then
      raise exception 'Refusing to run: this is not the staging database.';
    end if;
    perform set_config('vedam.allow_simulated_payments', 'on', true);
    adm := pg_temp.ua_user('zztest-ua-admin@example.invalid');
    insert into public.user_roles (user_id, role) values (adm, 'admin');
    usr := pg_temp.ua_user('zztest-ua-user@example.invalid');

    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZTEST UA Jan', '2090-01-01', '2090-01-31') returning id into c1;
    insert into public.vsat_campaigns (name, campaign_start, campaign_end) values ('ZZTEST UA Feb', '2090-02-01', '2090-02-28') returning id into c2;
    -- the same PMAX link in two campaigns (as VSAT-1 / VSAT 2 in production)
    insert into public.growth_ad_rows (ad_name, platform, campaign_id, live_date, spend, utm_link)
    values ('ZZTEST UA PMAX Jan', 'Google', c1, '2090-01-01', 1000, link) returning id into ad1;
    insert into public.growth_ad_rows (ad_name, platform, campaign_id, live_date, spend, utm_link)
    values ('ZZTEST UA PMAX Feb', 'Google', c2, '2090-02-01', 1000, link) returning id into ad2;
    insert into public.growth_ad_rows (ad_name, platform, campaign_id, live_date, spend, utm_link)
    values ('ZZTEST UA Brand', 'Google', c1, '2090-01-01', 500, 'https://one.vedam.org/apply?utm_source=Paid&utm_medium=Google&utm_campaign=ZZTEST_BRAND_UA') returning id into ad3;

    -- leads that arrive WITHOUT utm_source (key google/zztest_pmax_ua), as the live PMAX ad sends them
    perform pg_temp.ua_lead('a', null, 'Google', 'ZZTEST_PMAX_UA', '2090-01-10 12:00+05:30', '2090-01-12 12:00+05:30');  -- Jan, paid
    perform pg_temp.ua_lead('b', null, 'Google', 'ZZTEST_PMAX_UA', '2090-01-20 12:00+05:30');
    perform pg_temp.ua_lead('c', null, 'Google', 'ZZTEST_PMAX_UA', '2090-02-05 12:00+05:30');                              -- Feb
    -- the other stored form (empty part left out), as the 9 PMAX leads in production
    perform pg_temp.ua_lead('p', null, 'Google', 'ZZTEST_PMAX_UA', '2090-01-25 12:00+05:30');
    update public.lead_manager set primary_utm = 'Google/ZZTEST_PMAX_UA' where registered_email = 'zzua-p@example.invalid';
    perform pg_temp.ua_lead('s', null, 'Google', 'ZZTEST_PMAX_UA', '2090-01-11 12:00+05:30', '2090-01-12 12:00+05:30', 'zzua-staff@vedam.org'); -- staff
    perform pg_temp.ua_lead('y', 'YouTube', 'ZZTEST_creator_ua', null, '2090-01-15 12:00+05:30');                          -- influencer-looking
    perform pg_temp.ua_lead('o', 'zzorganic', 'zzua', 'zz', '2090-01-15 12:00+05:30');                                     -- not paid-looking

    select string_agg(vsat__norm_utm(primary_utm), ' + ' order by registered_email) into s from public.lead_manager
     where registered_email in ('zzua-a@example.invalid', 'zzua-p@example.invalid');
    tn := tn || text '0 setup: leads without utm_source in both stored forms: /google/… (a) and google/… (p, as in production)'; td := td || coalesce(s, 'null');
    tp := tp || (s = '/' || akey || ' + ' || akey);

    -- ════ A. before any alias: the bug ════
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_rows_list', '{"channel":"ads"}'));
    x := pg_temp.ua_row(r, ad1);
    tn := tn || text 'A before: the PMAX row shows 0 leads (the bug)'; td := td || coalesce(format('leads %s, all %s', x->>'leads', x->>'leads_all'), r::text);
    tp := tp || ((x->>'leads_all')::int = 0);
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_unmatched_utms', uw::jsonb));
    x := pg_temp.ua_key(r, akey);
    tn := tn || text 'A warning lists google/zztest_pmax_ua once for both forms: 4 leads, 1 payment (staff left out)';
    td := td || coalesce(format('leads %s, payments %s', x->>'leads', x->>'payments'), left(r::text, 300));
    tp := tp || ((x->>'leads')::int = 4 and (x->>'payments')::int = 1);
    tn := tn || text 'A warning suggests the two PMAX rows (same campaign part), newest campaign first, not the Brand row';
    td := td || coalesce((select string_agg(v->>'label', ', ' order by o) from jsonb_array_elements(x->'suggest') with ordinality q(v, o)), 'none');
    tp := tp || ((select array_agg((v->>'row_id')::uuid order by o) from jsonb_array_elements(x->'suggest') with ordinality q(v, o)) = array[ad2, ad1]);
    tn := tn || text 'A warning: the influencer-looking and the organic keys are not in the Ads list';
    td := td || coalesce((select string_agg(v->>'key', ', ') from jsonb_array_elements(r->'keys') v where v->>'key' like '%zz%' and v->>'key' <> akey), 'none');
    tp := tp || (pg_temp.ua_key(r, 'youtube/zztest_creator_ua') is null and pg_temp.ua_key(r, 'zzorganic/zzua/zz') is null);
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_unmatched_utms', '{"channel":"influencers","from":"2090-01-01","to":"2090-02-28"}'));
    tn := tn || text 'A Influencers warning lists youtube/zztest_creator_ua (1 lead) and not the PMAX key';
    td := td || coalesce((pg_temp.ua_key(r, 'youtube/zztest_creator_ua'))->>'leads', left(r::text, 300));
    tp := tp || ((pg_temp.ua_key(r, 'youtube/zztest_creator_ua')->>'leads')::int = 1 and pg_temp.ua_key(r, akey) is null);
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_unmatched_utms', '{"channel":"ads","from":"2090-02-01","to":"2090-02-28"}'));
    tn := tn || text 'A warning date range: February has 1 PMAX lead'; td := td || coalesce(pg_temp.ua_key(r, akey)->>'leads', 'none');
    tp := tp || ((pg_temp.ua_key(r, akey)->>'leads')::int = 1);

    -- ════ B. add the alias (typed as the sheet shows it) ════
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad1, 'keys', jsonb_build_array(' Google/ZZTEST_PMAX_UA '))));
    tn := tn || text 'B save: "Google/ZZTEST_PMAX_UA" is stored as google/zztest_pmax_ua'; td := td || r::text;
    tp := tp || (r->'aliases' = jsonb_build_array(akey));
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_rows_list', '{"channel":"ads"}'));
    x := pg_temp.ua_row(r, ad1); y := pg_temp.ua_row(r, ad2);
    tn := tn || text 'B listing: Jan PMAX row in-window 3 leads / 1 payment; all-time 4 / 1 (both forms)';
    td := td || coalesce(format('iw %s/%s, all %s/%s', x->>'leads', x->>'payments', x->>'leads_all', x->>'payments_all'), r::text);
    tp := tp || ((x->>'leads')::int = 3 and (x->>'payments')::int = 1 and (x->>'leads_all')::int = 4 and (x->>'payments_all')::int = 1);
    tn := tn || text 'B listing: Feb PMAX row (same link) in-window 1 lead';
    td := td || coalesce(format('iw %s/%s, all %s', y->>'leads', y->>'payments', y->>'leads_all'), r::text);
    tp := tp || ((y->>'leads')::int = 1 and (y->>'payments')::int = 0 and (y->>'leads_all')::int = 4);
    tn := tn || text 'B listing: the Brand row is not touched (0)'; td := td || coalesce(pg_temp.ua_row(r, ad3)->>'leads_all', 'none');
    tp := tp || ((pg_temp.ua_row(r, ad3)->>'leads_all')::int = 0);

    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_perf', jsonb_build_object('channel', 'ads', 'campaign_ids', jsonb_build_array(c1, c2))));
    x := pg_temp.ua_row(r, ad1); y := pg_temp.ua_row(r, ad2);
    tn := tn || text 'B performance (campaign view): Jan row 3 leads / 1 payment, Feb row 1 lead — each lead once';
    td := td || coalesce(format('Jan %s/%s, Feb %s/%s', x->>'leads', x->>'payments', y->>'leads', y->>'payments'), r::text);
    tp := tp || ((x->>'leads')::int = 3 and (x->>'payments')::int = 1 and (y->>'leads')::int = 1 and (y->>'payments')::int = 0);
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_perf', '{"channel":"ads","from":"2090-01-01","to":"2090-02-28"}'));
    select coalesce(sum((v->>'leads')::int), 0) into n from jsonb_array_elements(r->'rows') v where (v->>'id')::uuid in (ad1, ad2, ad3);
    tn := tn || text 'B performance (date view): the three rows add up to 4 leads (no double count)'; td := td || n::text; tp := tp || (n = 4);
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_weekly', jsonb_build_object('channel', 'ads', 'ids', jsonb_build_array(ad1, ad2))));
    select format('%s/%s', coalesce(sum((w->>'leads')::int), 0), coalesce(sum((w->>'payments')::int), 0)) into s from jsonb_array_elements(r->'weeks') w;
    tn := tn || text 'B weekly: 4 leads, 1 payment'; td := td || coalesce(s, r::text); tp := tp || (s = '4/1');
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_lead_timing', jsonb_build_object('channel', 'ads', 'ids', jsonb_build_array(ad1, ad2))));
    s := coalesce(format('%s', (r->>'before')::int + (r->>'d0_7')::int + (r->>'d8_30')::int + (r->>'d31p')::int + (r->>'no_live')::int), r::text);
    tn := tn || text 'B lead timing: 4 leads in all'; td := td || s; tp := tp || (s = '4');

    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_unmatched_utms', uw::jsonb));
    tn := tn || text 'B warning: the key is gone once it is an alias'; td := td || coalesce(pg_temp.ua_key(r, akey)::text, 'gone');
    tp := tp || (pg_temp.ua_key(r, akey) is null);
    tn := tn || text 'B warning returns the channel''s aliases for the listing';
    td := td || coalesce((select string_agg(v->>'alias_key', ',') from jsonb_array_elements(r->'aliases') v where (v->>'row_id')::uuid = ad1), 'none');
    tp := tp || exists (select 1 from jsonb_array_elements(r->'aliases') v where (v->>'row_id')::uuid = ad1 and v->>'alias_key' = akey);

    -- ════ C. input forms ════
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad3, 'keys',
           jsonb_build_array('https://x.example/?utm_medium=Google&utm_campaign=ZZTEST_BRAND_UA&gclid=1', '/Google/ZZTEST_BRAND2_UA/', '', 'google/zztest_brand2_ua'))));
    tn := tn || text 'C a pasted link gives its key; slashes at the ends and blanks are dropped; repeats kept once'; td := td || r::text;
    tp := tp || (r->'aliases' = jsonb_build_array('google/zztest_brand_ua', 'google/zztest_brand2_ua'));
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad3, 'keys', jsonb_build_array('google/zztest_brand_ua'))));
    select string_agg(alias_key, ',' order by alias_key) into s from public.growth_utm_aliases where row_id = ad3;
    tn := tn || text 'C saving again replaces the list (one removed)'; td := td || coalesce(s, 'none'); tp := tp || (s = 'google/zztest_brand_ua');
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad3, 'keys', '[]'::jsonb)));
    select count(*) into n from public.growth_utm_aliases where row_id = ad3;
    tn := tn || text 'C keys [] removes them all'; td := td || n::text; tp := tp || (n = 0);

    -- ════ D. refusals ════
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad3, 'keys', jsonb_build_array('Paid/Google/ZZTEST_BRAND_UA'))));
    tn := tn || text 'D the row''s own key → ALIAS_OWN_KEY'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'ALIAS_OWN_KEY');
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad3, 'keys', jsonb_build_array(own))));
    tn := tn || text 'D another active row''s key → ALIAS_IS_ROW_KEY'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'ALIAS_IS_ROW_KEY');
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad3, 'keys', jsonb_build_array(akey))));
    tn := tn || text 'D an alias of another row → ALIAS_TAKEN'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'ALIAS_TAKEN');
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad3, 'keys', '["a/1","a/2","a/3","a/4","a/5","a/6"]'::jsonb)));
    tn := tn || text 'D more than 5 → ALIAS_TOO_MANY'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'ALIAS_TOO_MANY');
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad3, 'keys', '[1]'::jsonb)));
    tn := tn || text 'D a non-text key → BAD_VALUE: keys'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'BAD_VALUE: keys');
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad3, 'keys', jsonb_build_array(repeat('x', 301)))));
    tn := tn || text 'D a key longer than 300 → BAD_VALUE: keys'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'BAD_VALUE: keys');
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad3, 'keys', '[]'::jsonb, 'extra', 1)));
    tn := tn || text 'D unknown request key → UNKNOWN_KEY'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'UNKNOWN_KEY: extra');
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'influencers', 'row_id', ad3, 'keys', '[]'::jsonb)));
    tn := tn || text 'D an Ads row id sent as Influencers → NOT_FOUND'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'NOT_FOUND');
    insert into public.growth_ad_rows (ad_name, platform, campaign_id, spend) values ('ZZTEST UA no link', 'Meta', c1, 0) returning id into adx;
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', adx, 'keys', '["zz/ua/nolink"]'::jsonb)));
    tn := tn || text 'D a row without a UTM link → REQUIRED: utm_link'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'REQUIRED: utm_link');
    update public.growth_ad_rows set deleted_at = now() where id = adx;
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', adx, 'keys', '[]'::jsonb)));
    tn := tn || text 'D a row in Trash → NOT_FOUND'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'NOT_FOUND');

    -- ════ E. a row whose own key is the alias wins (never counted twice) ════
    insert into public.growth_ad_rows (ad_name, platform, campaign_id, live_date, spend, utm_link)
    values ('ZZTEST UA fixed link', 'Google', c1, '2090-01-01', 0, 'https://one.vedam.org/apply?utm_medium=Google&utm_campaign=ZZTEST_PMAX_UA') returning id into adx;
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_rows_list', '{"channel":"ads"}'));
    tn := tn || text 'E a new row whose own link has no utm_source takes the leads of both forms; the alias is ignored';
    td := td || format('new row all %s, PMAX Jan all %s', pg_temp.ua_row(r, adx)->>'leads_all', pg_temp.ua_row(r, ad1)->>'leads_all');
    tp := tp || ((pg_temp.ua_row(r, adx)->>'leads_all')::int = 4 and (pg_temp.ua_row(r, ad1)->>'leads_all')::int = 0);
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_perf', '{"channel":"ads","from":"2090-01-01","to":"2090-02-28"}'));
    select coalesce(sum((v->>'leads')::int), 0) into n from jsonb_array_elements(r->'rows') v where (v->>'id')::uuid in (ad1, ad2, ad3, adx);
    tn := tn || text 'E performance still adds up to 4 leads'; td := td || n::text; tp := tp || (n = 4);
    update public.growth_ad_rows set deleted_at = now() where id = adx;
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_rows_list', '{"channel":"ads"}'));
    tn := tn || text 'E that row moved to Trash: the alias works again'; td := td || coalesce(pg_temp.ua_row(r, ad1)->>'leads_all', 'none');
    tp := tp || ((pg_temp.ua_row(r, ad1)->>'leads_all')::int = 4);

    -- ════ F. influencers ════
    insert into public.growth_influencers (name) values ('ZZTEST UA creator') returning id into infl;
    insert into public.growth_infl_posts (influencer_id, platform, live_date, utm_link, cost, live_status, campaign_id)
    values (infl, 'YouTube - Dedicated', '2090-01-01', 'https://one.vedam.org/apply?utm_source=YouTube&utm_medium=Influencer&utm_campaign=ZZTEST_creator_ua', 100, 'Live', c1)
    returning id into post;
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'influencers', 'row_id', post, 'keys', '["YouTube/ZZTEST_creator_ua"]'::jsonb)));
    r := pg_temp.ua_call(adm, pg_temp.ua_rpc('growth_rows_list', '{"channel":"influencers"}'));
    tn := tn || text 'F an Influencer post alias counts its lead (1)'; td := td || coalesce(pg_temp.ua_row(r, post)->>'leads_all', left(r::text, 200));
    tp := tp || ((pg_temp.ua_row(r, post)->>'leads_all')::int = 1);

    -- ════ H. forms helper ════
    select string_agg(f, ' ' order by f collate "C") into s from public.growth__key_forms('google/x') f;
    tn := tn || text 'H forms of google/x: itself, /google/x, google//x, google/x/'; td := td || s;
    tp := tp || (s = '/google/x google//x google/x google/x/');
    select string_agg(f, ' ' order by f collate "C") into s from public.growth__key_forms('paid/google/x') f;
    tn := tn || text 'H a key with all three parts has one form (so existing rows count exactly as before)'; td := td || s;
    tp := tp || (s = 'paid/google/x');

    -- ════ G. security ════
    r := pg_temp.ua_call(usr, pg_temp.ua_rpc('growth_unmatched_utms', '{"channel":"ads"}'));
    tn := tn || text 'G a signed-in non-admin cannot read the warning (FORBIDDEN)'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.ua_call(usr, pg_temp.ua_rpc('growth_row_aliases_save', jsonb_build_object('channel', 'ads', 'row_id', ad1, 'keys', '[]'::jsonb)));
    tn := tn || text 'G a signed-in non-admin cannot save aliases (FORBIDDEN)'; td := td || coalesce(r->>'message', r::text); tp := tp || (r->>'message' = 'FORBIDDEN');
    r := pg_temp.ua_call(null, pg_temp.ua_rpc('growth_unmatched_utms', '{"channel":"ads"}'), true);
    tn := tn || text 'G anon cannot call growth_unmatched_utms'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.ua_call(null, pg_temp.ua_rpc('growth_row_aliases_save', '{"channel":"ads"}'::jsonb), true);
    tn := tn || text 'G anon cannot call growth_row_aliases_save'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.ua_call(adm, 'select to_jsonb(count(*)) from public.growth_utm_aliases');
    tn := tn || text 'G the alias table is not readable from the browser (even by an admin)'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.ua_call(adm, 'select to_jsonb(count(*)) from public.growth__alias_map()');
    tn := tn || text 'G growth__alias_map is private'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    r := pg_temp.ua_call(adm, 'select to_jsonb(count(*)) from public.growth__leads(array[''x''])');
    tn := tn || text 'G growth__leads is still private'; td := td || r::text; tp := tp || (r->>'sqlstate' = '42501');
    select count(*) into n from pg_proc p where p.pronamespace = 'public'::regnamespace
       and p.proname in ('growth__leads', 'growth__alias_map', 'growth__row_keys', 'growth_row_aliases_save', 'growth_unmatched_utms')
       and p.prosecdef and p.proconfig = array['search_path=""'];
    tn := tn || text 'G all five DB-reading functions are SECURITY DEFINER with search_path empty'; td := td || n::text; tp := tp || (n = 5);
    select relrowsecurity::int into n from pg_class where oid = 'public.growth_utm_aliases'::regclass;
    tn := tn || text 'G RLS is on for growth_utm_aliases (no policies)';
    td := td || format('rls %s, policies %s', n, (select count(*) from pg_policies where tablename = 'growth_utm_aliases'));
    tp := tp || (n = 1 and not exists (select 1 from pg_policies where tablename = 'growth_utm_aliases'));
    tn := tn || text 'G grants: the two RPCs for logged-in only; helpers for nobody in the browser'; td := td || text 'see test';
    tp := tp || (has_function_privilege('authenticated', 'public.growth_unmatched_utms(jsonb)', 'execute')
             and has_function_privilege('authenticated', 'public.growth_row_aliases_save(jsonb)', 'execute')
             and not has_function_privilege('anon', 'public.growth_unmatched_utms(jsonb)', 'execute')
             and not has_function_privilege('anon', 'public.growth_row_aliases_save(jsonb)', 'execute')
             and not has_function_privilege('authenticated', 'public.growth__alias_map()', 'execute')
             and not has_function_privilege('authenticated', 'public.growth__row_keys()', 'execute')
             and not has_function_privilege('authenticated', 'public.growth__alias_norm(text)', 'execute')
             and not has_function_privilege('authenticated', 'public.growth__key_forms(text)', 'execute')
             and not has_function_privilege('authenticated', 'public.growth__key_clean(text)', 'execute')
             and not has_function_privilege('authenticated', 'public.growth__leads(text[])', 'execute'));

    raise exception using errcode = 'ZDONE';
  exception when sqlstate 'ZDONE' then null;
  end;
  return query select * from unnest(tn, tp, td);
end $$;

select * from pg_temp.run_ads_utm_alias_tests();
