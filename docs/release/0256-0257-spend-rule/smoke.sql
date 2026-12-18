-- 0256 + 0257 · production SMOKE · read only. Invariants (a)–(d) from README.md, no fixed amounts.
-- Picks the campaign with the latest start date; to check another, replace the select in step 0 with its id.
-- Counts and amounts only. Everything runs in one read-only transaction and is rolled back.
begin read only;

-- 0. the campaign C and today (IST)
select set_config('smoke.c', (select id::text from public.vsat_campaigns
                                where campaign_start is not null and campaign_end is not null
                                order by campaign_start desc, id limit 1), true);
select set_config('smoke.t', ((now() at time zone 'Asia/Kolkata')::date)::text, true);

-- 1. table-side numbers, read as the owner, kept for the checks below
select set_config('smoke.a_expect', (
  select coalesce(sum(a.cost), 0)::text from public.growth_infl_posts a, public.vsat_campaigns c
   where c.id = current_setting('smoke.c')::uuid and a.deleted_at is null and a.live_status = 'Live'
     and a.live_date between c.campaign_start and least(c.campaign_end, current_setting('smoke.t')::date)), true);
select set_config('smoke.d_untagged_in_window', (
  select count(*)::text from public.growth_infl_posts a, public.vsat_campaigns c
   where c.id = current_setting('smoke.c')::uuid and a.deleted_at is null
     and a.live_date between c.campaign_start and c.campaign_end and a.campaign_id is distinct from c.id), true);
select set_config('smoke.d_tagged_outside', (
  select count(*)::text from public.growth_infl_posts a, public.vsat_campaigns c
   where c.id = current_setting('smoke.c')::uuid and a.deleted_at is null and a.campaign_id = c.id and a.live_status = 'Live'
     and a.live_date <= current_setting('smoke.t')::date and a.live_date not between c.campaign_start and c.campaign_end), true);
select set_config('smoke.c_from', (select campaign_start::text from public.vsat_campaigns where id = current_setting('smoke.c')::uuid), true);
select set_config('smoke.c_to',   (select campaign_end::text   from public.vsat_campaigns where id = current_setting('smoke.c')::uuid), true);

-- 2. as an admin (the browser path)
select set_config('request.jwt.claims', json_build_object('sub', (select user_id from public.user_roles where role = 'admin' limit 1),
                                                           'role', 'authenticated')::text, true);
set local role authenticated;

with
  c  as (select current_setting('smoke.c')::uuid id, current_setting('smoke.c_from')::date s, current_setting('smoke.c_to')::date e,
                current_setting('smoke.t')::date t),
  sc as (select public.growth_season_spend(jsonb_build_object('campaign_id', c.id)) j from c),
  sd as (select public.growth_season_spend(jsonb_build_object('from', c.s, 'to', c.e)) j from c),
  sw as (select public.growth_season_spend(jsonb_build_object('from', c.s - 7, 'to', c.e + 7)) j from c),
  pf as (select public.growth_perf(jsonb_build_object('channel', 'influencers', 'campaign_ids', jsonb_build_array(c.id), 'live', 'live')) j from c),
  pf_sum as (select coalesce(sum((pr->>'cost')::numeric), 0) v
               from pf, c, jsonb_array_elements(pf.j->'rows') pr
              where pr->>'status' = 'Live' and (pr->>'live_date') is not null and (pr->>'live_date')::date <= c.t)
select 'a' inv, 'Season influencer spend for C = Live posts dated in C up to today' "check",
       case when (sc.j->'by_channel'->>'influencers')::numeric = current_setting('smoke.a_expect')::numeric then 'ok' else 'ROLLBACK' end status,
       (sc.j->'by_channel'->>'influencers') || ' vs ' || current_setting('smoke.a_expect') detail
  from sc
union all
select 'b', '"No campaign" with C''s dates = C (spend, by_channel, manual, by_mode)',
       case when sd.j->'spend' = sc.j->'spend' and sd.j->'by_channel' = sc.j->'by_channel'
             and sd.j->'manual' = sc.j->'manual' and sd.j->'by_mode' = sc.j->'by_mode' then 'ok' else 'ROLLBACK' end,
       (sd.j->>'spend') || ' vs ' || (sc.j->>'spend')
  from sc, sd
union all
select 'c', 'a window containing C''s dates (±7 days) >= C''s spend',
       case when (sw.j->>'spend')::numeric >= (sc.j->>'spend')::numeric then 'ok' else 'ROLLBACK' end,
       (sw.j->>'spend') || ' >= ' || (sc.j->>'spend')
  from sc, sw
union all
select 'd', 'Influencer Performance (Live, campaign C, S3 rule) = Season influencer spend for C',
       case when current_setting('smoke.d_untagged_in_window')::int > 0 or current_setting('smoke.d_tagged_outside')::int > 0 then 'info'
            when pf_sum.v = (sc.j->'by_channel'->>'influencers')::numeric then 'ok' else 'DECIDE' end,
       case when current_setting('smoke.d_untagged_in_window')::int > 0 or current_setting('smoke.d_tagged_outside')::int > 0
            then 'condition not met: ' || current_setting('smoke.d_untagged_in_window') || ' post(s) in the window not tagged C, '
                 || current_setting('smoke.d_tagged_outside') || ' Live post(s) tagged C dated outside it'
            else pf_sum.v || ' vs ' || (sc.j->'by_channel'->>'influencers') end
  from sc, pf_sum;

rollback;
