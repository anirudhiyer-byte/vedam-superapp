-- 0205 · Growth → School Connect: Listing rows are created automatically from Elevate pushes
--
-- Why: Elevate pushes School Connect leads into partner_leads and the students reach Vedam One, but the School
-- Connect Listing / Performance counts sign-ups per LISTING ROW, and rows were only added by hand. With no row for a
-- school session, the module showed 0 for students that were really there.
--
-- What: a background job (pg_cron, every 15 minutes) that adds the missing Listing rows. It is NOT a trigger on
-- partner_leads: an error in a trigger would fail Elevate's push; an error here only skips that one row.
--
-- public.growth__auto_sc_sync() → jsonb {"created", "skipped", "failed"}
--   (named growth__auto_… on purpose: the 0146 test counts the growth__sc… helpers and must keep passing unchanged)
--   A "session" is the School Connect UTM key of a push (source/medium/campaign, lower-cased and trimmed, with
--   0197's rule: source "schoolconnect" is read as "school connect"). Other sources (consultant, education_fair …)
--   are ignored. Pushes are grouped by session and by the VSAT campaign their push day (IST) falls in
--   (growth__vd_campaign), so a session gets one row per VSAT, like a hand-made row.
--   For each group, in this order:
--     1. made before for this session in this VSAT (growth_sc_auto_seen)?           → skip. An auto row is made once
--        only; after an admin trashes it (or the 30-day purge deletes it) it never comes back.
--     2. a live row with the same UTM in the same VSAT (growth__sc_utm_owner, 0197)? → skip. A hand-made row wins.
--     3. otherwise one row: channel "School Connect", the session's UTM link, Live Date = the first push day (IST)
--        in that VSAT, notes "Auto from Elevate". Written straight into growth_sc_rows (growth_sc_save needs an admin
--        session and the required custom columns). The same advisory lock as growth__sc_save is held, so a row saved
--        by an admin at the same moment cannot become a duplicate.
--   Each group runs in its own block: one that fails is counted, logged as a warning, and tried again next run.
--   A session whose values cannot be written as a link that reads back to the same key (an "&" or "#" inside a
--   value) is such a failure: no row is made that could never match its students.
--
-- public.growth_sc_auto_seen — what the job has made: (session key, VSAT campaign) → row id + its Live Date.
--   No foreign key to growth_sc_rows, so the trash purge (growth__sc_purge_old) keeps working. The Live Date lets
--   step 1 also recognise a row made before its VSAT campaign existed (campaign added or re-dated afterwards).
--
-- NOT changed: /api/partner/lead, partner_* functions, partner_leads (read only), vsat__norm_utm, growth__utm_key,
-- every 0146 / 0197 function, Season Dashboard, Insights, the UI.
--
-- Security: the table has RLS on, no policies, no browser grants. The function is SECURITY DEFINER, search_path '',
-- not callable by public / anon / authenticated (pg_cron runs it as the owner).
--
-- Rollback: supabase/rollback/0205_growth_sc_auto_rows_down.sql
-- Tests:    supabase/tests/growth_sc_auto_rows.test.sql (growth_schoolconnect.test.sql and
--           growth_sc_source_alias.test.sql must still pass)

create table if not exists public.growth_sc_auto_seen (
  utm_key     text not null,
  campaign_id uuid,                               -- VSAT campaign of the pushes when the row was made (null = none)
  row_id      uuid not null,                      -- the growth_sc_rows row that was made (no FK on purpose)
  live_date   date not null,                      -- that row's Live Date as made
  created_at  timestamptz not null default now()
);
create unique index if not exists growth_sc_auto_seen_uq
  on public.growth_sc_auto_seen (utm_key, coalesce(campaign_id::text, ''));

alter table public.growth_sc_auto_seen enable row level security;
revoke all on table public.growth_sc_auto_seen from public, anon, authenticated;

create or replace function public.growth__auto_sc_sync()
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare g record; v_link text; v_id uuid; v_new int := 0; v_skip int := 0; v_fail int := 0;
begin
  for g in
    with p as (
      select regexp_replace(public.vsat__norm_utm(public.utm_triple(pl.utm_source, pl.utm_medium, pl.utm_campaign)),
                            '^schoolconnect(/|$)', 'school connect\1') as k,
             (pl.created_at at time zone 'Asia/Kolkata')::date as d
        from public.partner_leads pl)
    select p.k, public.growth__vd_campaign(p.d) as cid, min(p.d) as live_d
      from p
     where p.k = 'school connect' or p.k like 'school connect/%'
     group by p.k, public.growth__vd_campaign(p.d)
     order by min(p.d), p.k
  loop
    begin
      -- 1. made before for this session in this VSAT (as stored, or as the campaigns stand today)
      if exists (select 1 from public.growth_sc_auto_seen s
                  where s.utm_key = g.k
                    and (s.campaign_id is not distinct from g.cid
                         or public.growth__vd_campaign(s.live_date) is not distinct from g.cid)) then
        v_skip := v_skip + 1; continue;
      end if;

      v_link := 'https://one.vedam.org/apply?utm_source=school%20connect'
             || coalesce('&utm_medium='   || replace(nullif(split_part(g.k, '/', 2), ''), ' ', '%20'), '')
             || coalesce('&utm_campaign=' || replace(nullif(split_part(g.k, '/', 3), ''), ' ', '%20'), '');
      if regexp_replace(public.growth__utm_key(v_link), '^schoolconnect(/|$)', 'school connect\1') is distinct from g.k then
        raise exception 'the UTM values cannot be written as a link that reads back to the same key';
      end if;

      -- same lock as growth__sc_save, then both checks again under it
      perform pg_advisory_xact_lock(hashtextextended(g.k, 0));
      if exists (select 1 from public.growth_sc_auto_seen s
                  where s.utm_key = g.k
                    and (s.campaign_id is not distinct from g.cid
                         or public.growth__vd_campaign(s.live_date) is not distinct from g.cid)) then
        v_skip := v_skip + 1; continue;
      end if;
      -- 2. a live row with this UTM in this VSAT wins
      if public.growth__sc_utm_owner(v_link, g.live_d, null) is not null then
        v_skip := v_skip + 1; continue;
      end if;

      -- 3. the row, and the note that it was made
      insert into public.growth_sc_rows (channel, utm_link, live_date, notes, extra, created_by)
      values ('School Connect', v_link, g.live_d, 'Auto from Elevate', '{}'::jsonb, null)
      returning id into v_id;
      insert into public.growth_sc_auto_seen (utm_key, campaign_id, row_id, live_date)
      values (g.k, g.cid, v_id, g.live_d);
      v_new := v_new + 1;
    exception when others then
      v_fail := v_fail + 1;
      raise warning 'growth__auto_sc_sync: no row for "%" (campaign %): %', left(g.k, 200), coalesce(g.cid::text, 'none'), sqlerrm;
    end;
  end loop;
  return jsonb_build_object('created', v_new, 'skipped', v_skip, 'failed', v_fail);
end $fn$;
revoke all on function public.growth__auto_sc_sync() from public, anon, authenticated;

-- every 15 minutes
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('growth-sc-auto-sync', '*/15 * * * *', 'select public.growth__auto_sc_sync()');
  else
    raise notice 'pg_cron is not installed: run select public.growth__auto_sc_sync() every 15 minutes some other way';
  end if;
end $$;

-- once now: rows for the sessions already pushed
select public.growth__auto_sc_sync();
