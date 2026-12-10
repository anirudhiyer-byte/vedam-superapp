-- 0216 · Growth → Ads / Influencers: extra UTM keys per row + "unmatched paid leads" warning
--
-- Why (production, 10 Dec 2026): the Google PMAX ad row's link is ?utm_source=Paid&utm_medium=Google&utm_campaign=VSAT_27_PMAX
-- (key paid/google/vsat_27_pmax), but the live ad sends no utm_source, so its leads arrive with primary_utm
-- "Google/VSAT_27_PMAX" (key google/vsat_27_pmax). The match is exact, so Listing and Performance showed 0 leads for
-- the row while 9 leads were in lead_manager, and the campaign was paused as "not working".
--
-- 1. Extra UTM keys (aliases) per Ads / Influencers row — growth_utm_aliases.
--    A lead whose first-touch key is an alias of a row counts as a lead of that row's own key. The mapping happens
--    once, in growth__leads, so every reader follows without change: growth__row_attr / growth_rows_list (listing),
--    growth__owned_leads → growth_perf, growth_weekly, growth_lead_timing.
--    Rules (checked in growth_row_aliases_save, and again when read in growth__alias_map):
--      * at most 5 per row; typed as "Google/VSAT_27_PMAX" or pasted as a full UTM link; stored in clean form
--        (vsat__norm_utm, empty parts dropped: growth__key_clean)
--      * a missing utm_* part is stored two ways in lead_manager.primary_utm: "Google/VSAT_27_PMAX" (empty part left out)
--        or "/Google/VSAT_27_PMAX" (empty part kept; also "a//c", "a/b/"). An alias matches every such form
--        (growth__key_forms), so the team types it once as the leads sheet shows it
--      * not the row's own key, not the key of any active Ads / Influencers row (that would take its leads),
--        and one alias belongs to one row only (unique)
--      * an alias whose key later becomes an active row's own key is ignored (the row wins), so a lead is never
--        counted twice
--    The same forms rule applies to a row's own key: a row whose link has only two parts (e.g. no utm_source) now also
--    finds the leads stored as "/Google/…". A key with all three parts has one form, so those rows count exactly as before.
--    growth__leads is also read by Consultants, Telegram and Vedantu; the same rule applies there, again only to keys with a
--    missing part (none of the active Growth rows in production had one on 10 Dec 2026, so no number there changes).
-- 2. growth_unmatched_utms — first-touch keys (clean form) that look paid (Ads) or influencer (Influencers), have leads in the
--    date range, and match no row or alias of any Growth channel. With a suggested row (same campaign part) so the
--    team can link it in one click. Same lead rule as the pages (registration day IST, internal emails left out).
--
-- Not changed: lead capture / primary_utm, vsat__norm_utm, growth__utm_key, growth__owned_leads, growth_perf,
-- growth_rows_list, the Overview / Season / Insights dashboards, School Connect.
-- Security: table has RLS on and no policies, no browser grants; every function SECURITY DEFINER + search_path '';
-- the two public RPCs are admin-only (growth__admin) and refuse unknown request keys.
--
-- Rollback: supabase/rollback/0216_growth_ads_utm_alias_down.sql
-- Tests:    supabase/tests/growth_ads_utm_alias.test.sql (growth_ads_lead_rule.test.sql must still pass)

-- ═══════════════════════════════ table ═══════════════════════════════

create table if not exists public.growth_utm_aliases (
  id          uuid primary key default gen_random_uuid(),
  channel     text not null check (channel in ('ads', 'influencers')),
  row_id      uuid not null,
  alias_key   text not null check (char_length(alias_key) between 1 and 300),
  created_by  uuid,
  created_at  timestamptz not null default now()
);
create unique index if not exists growth_utm_aliases_key on public.growth_utm_aliases (alias_key);
create index if not exists growth_utm_aliases_row on public.growth_utm_aliases (channel, row_id);

alter table public.growth_utm_aliases enable row level security;
revoke all on table public.growth_utm_aliases from public, anon, authenticated;

drop trigger if exists trg_audit_growth_utm_aliases on public.growth_utm_aliases;
create trigger trg_audit_growth_utm_aliases
  after insert or update or delete on public.growth_utm_aliases
  for each row execute function public.audit_trigger();

-- ═══════════════════════════════ helpers ═══════════════════════════════

-- a key without empty parts: "/google/x" , "google//x", "google/x/" → "google/x"; '' → null
create or replace function public.growth__key_clean(p text)
returns text language sql immutable set search_path to '' as $fn$
  select nullif(regexp_replace(regexp_replace(p, '/{2,}', '/', 'g'), '^/|/$', '', 'g'), '');
$fn$;

-- every stored form of a clean key with fewer than 3 parts: itself, plus the 3-slot forms with empty parts
--   "a/b" → a/b, /a/b, a//b, a/b/      "a" → a, //a, /a/, a//      "a/b/c" → itself only
create or replace function public.growth__key_forms(p text)
returns setof text language sql immutable set search_path to '' as $fn$
  with x as (select p v, coalesce(array_length(string_to_array(p, '/'), 1), 0) n)
  select v from x where v is not null
  union select '/' || v from x where n = 2
  union select regexp_replace(v, '/', '//') from x where n = 2
  union select v || '/' from x where n = 2
  union select '//' || v from x where n = 1
  union select '/' || v || '/' from x where n = 1
  union select v || '//' from x where n = 1;
$fn$;

-- typed alias → stored form: a link gives its source/medium/campaign key; text is normalised; clean form; '' → null
create or replace function public.growth__alias_norm(p text)
returns text language sql immutable set search_path to '' as $fn$
  select public.growth__key_clean(
           case when p ~* '[?&]utm_(source|medium|campaign)=' then public.growth__utm_key(p)
                else public.vsat__norm_utm(btrim(p)) end);
$fn$;

-- the active Ads / Influencers row keys (aliases must never take one of them)
create or replace function public.growth__row_keys()
returns table (k text)
language sql stable security definer set search_path to '' as $fn$
  select distinct x.k from (
    select public.growth__utm_key(a.utm_link) k from public.growth_ad_rows a where a.deleted_at is null
    union all
    select public.growth__utm_key(a.utm_link) from public.growth_infl_posts a where a.deleted_at is null
  ) x where x.k is not null;
$fn$;

-- alias key → the key of the row it belongs to (row of any state, so the Trash view counts the same way);
-- lk = each stored form of the alias to look up in lead_manager
create or replace function public.growth__alias_map()
returns table (alias_key text, lk text, k text, channel text, row_id uuid)
language sql stable security definer set search_path to '' as $fn$
  with rk as materialized (select k from public.growth__row_keys())
  select a.alias_key, f.lk, t.k, a.channel, a.row_id
    from public.growth_utm_aliases a
    cross join lateral public.growth__key_forms(a.alias_key) f(lk)
    cross join lateral (
      select public.growth__utm_key(r.utm_link) k from public.growth_ad_rows r where a.channel = 'ads' and r.id = a.row_id
      union all
      select public.growth__utm_key(r.utm_link) from public.growth_infl_posts r where a.channel = 'influencers' and r.id = a.row_id
    ) t
   where t.k is not null and t.k <> a.alias_key
     and a.alias_key not in (select k from rk)    -- an active row's own key always wins
     and f.lk not in (select k from rk);
$fn$;

-- ═══════════════════════════════ growth__leads (0142 text + forms + aliases) ═══════════════════════════════
-- one line per lead whose primary UTM is one of p_keys in any stored form, or an alias of one of them
-- (k = the asked key). Keys with all three parts have one form only, so they match exactly as before.

create or replace function public.growth__leads(p_keys text[])
returns table (lead_id uuid, k text, created_d date, paid_d date, enrolled_d date)
language sql stable security definer set search_path to '' as $fn$
  with d as (select distinct u.k from unnest(p_keys) u(k) where u.k is not null),
  direct as (select d.k, f.lk from d cross join lateral public.growth__key_forms(d.k) f(lk)),   -- 0216: "google/x" also finds "/google/x"
  q as (
    select direct.k, direct.lk from direct
    union
    select m.k, m.lk from public.growth__alias_map() m                                          -- 0216: aliases of the asked keys
     where m.k in (select d.k from d) and m.lk not in (select direct.lk from direct)            -- a form asked for directly is never also an alias
  )
  select lm.lead_id, q.k,
         (coalesce(lm.user_registration_date, lm.created_at) at time zone 'Asia/Kolkata')::date,   -- 0122: registration day (creation day when empty)
         (select (min(vp.paid_at) at time zone 'Asia/Kolkata')::date from public.vsat_payments vp where vp.lead_id = lm.lead_id),
         (select (min(coalesce(am.enrollment_paid_at, am.last_updated_date)) at time zone 'Asia/Kolkata')::date
            from public.application_manager am where am.lead_id = lm.lead_id and am.enrollment_stage = 'approved')
    from q
   cross join lateral (select l.* from public.lead_manager l where public.vsat__norm_utm(l.primary_utm) = q.lk) lm   -- index lookup per key
   where not public.app__is_internal_email(lm.registered_email);   -- 0142: staff / internal test are not leads
$fn$;

-- ═══════════════════════════════ public RPCs ═══════════════════════════════

-- replace a row's extra UTM keys: { channel, row_id, keys: [text, …] }  (keys: [] removes them all)
create or replace function public.growth_row_aliases_save(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare ch text; v_row uuid; v_own text; v_keys text[] := '{}'; v_raw text; v_k text; v_n int;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['channel', 'row_id', 'keys']);
  ch := public.growth__channel(p);
  begin v_row := (p->>'row_id')::uuid;
  exception when others then raise exception 'BAD_VALUE: row_id' using errcode = '22023'; end;
  if v_row is null then raise exception 'REQUIRED: row_id' using errcode = '22023'; end if;
  if jsonb_typeof(p->'keys') is distinct from 'array' then raise exception 'BAD_VALUE: keys' using errcode = '22023'; end if;
  if jsonb_array_length(p->'keys') > 5 then raise exception 'ALIAS_TOO_MANY' using errcode = '22023'; end if;

  if ch = 'ads' then select public.growth__utm_key(utm_link) into v_own from public.growth_ad_rows where id = v_row and deleted_at is null;
  else select public.growth__utm_key(utm_link) into v_own from public.growth_infl_posts where id = v_row and deleted_at is null; end if;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if v_own is null and jsonb_array_length(p->'keys') > 0 then raise exception 'REQUIRED: utm_link' using errcode = '22023'; end if;

  if exists (select 1 from jsonb_array_elements(p->'keys') e(x) where jsonb_typeof(e.x) <> 'string') then
    raise exception 'BAD_VALUE: keys' using errcode = '22023';
  end if;
  for v_raw in select e.v from jsonb_array_elements_text(p->'keys') e(v) loop
    if v_raw is null or char_length(v_raw) > 2000 then raise exception 'BAD_VALUE: keys' using errcode = '22023'; end if;
    v_k := public.growth__alias_norm(v_raw);
    if v_k is null then continue; end if;                                   -- blank entries are dropped
    if char_length(v_k) > 300 then raise exception 'BAD_VALUE: keys' using errcode = '22023'; end if;
    if v_k = v_own then raise exception 'ALIAS_OWN_KEY' using errcode = '22023'; end if;
    if exists (select 1 from public.growth__row_keys() r where r.k = v_k) then raise exception 'ALIAS_IS_ROW_KEY' using errcode = '22023'; end if;
    if not (v_k = any (v_keys)) then v_keys := v_keys || v_k; end if;
  end loop;

  perform pg_advisory_xact_lock(hashtext('growth_utm_aliases'));
  -- aliases left by a row that no longer exists free their key
  delete from public.growth_utm_aliases a
   where a.alias_key = any (v_keys)
     and not exists (select 1 from public.growth_ad_rows r where a.channel = 'ads' and r.id = a.row_id)
     and not exists (select 1 from public.growth_infl_posts r where a.channel = 'influencers' and r.id = a.row_id);
  if exists (select 1 from public.growth_utm_aliases a where a.alias_key = any (v_keys) and not (a.channel = ch and a.row_id = v_row)) then
    raise exception 'ALIAS_TAKEN' using errcode = '23505';
  end if;
  delete from public.growth_utm_aliases where channel = ch and row_id = v_row and not (alias_key = any (v_keys));
  insert into public.growth_utm_aliases (channel, row_id, alias_key, created_by)
  select ch, v_row, k, auth.uid() from unnest(v_keys) k
  on conflict (alias_key) do nothing;
  get diagnostics v_n = row_count;
  return jsonb_build_object('aliases', to_jsonb(v_keys), 'added', v_n);
end $fn$;

-- first-touch keys with leads that match no Growth row or alias: { channel, from?, to? }
--   ads:         a key with a part paid / google / meta / facebook / fb / cpc / ppc / adwords / gads
--   influencers: a key with a part influencer(s) / creator(s) / youtube / yt
-- Also returns this channel's aliases ({row_id, alias_key}) so the listing can show and edit them.
create or replace function public.growth_unmatched_utms(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare ch text; v_from date; v_to date; v_re text; v_keys jsonb; v_alias jsonb;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['channel', 'from', 'to']);
  ch := public.growth__channel(p);
  v_from := public.growth__date(p, 'from'); v_to := public.growth__date(p, 'to');
  if v_from is not null and v_to is not null and v_to < v_from then raise exception 'BAD_VALUE: to' using errcode = '22023'; end if;
  v_re := case when ch = 'ads' then '(^|/)(paid|google|meta|facebook|fb|cpc|ppc|adwords|gads)(/|$)'
               else '(^|/)(influencer|influencers|creator|creators|youtube|yt)(/|$)' end;

  with known as materialized (   -- clean form of every key some Growth row or alias counts
    select public.growth__key_clean(x.k) k from (
      select k from public.growth__row_keys()
      union select alias_key from public.growth_utm_aliases
      union select public.growth__utm_key(utm_link) from public.growth_tg_rows   where deleted_at is null
      union select public.growth__utm_key(utm_link) from public.growth_vd_rows   where deleted_at is null
      union select public.growth__utm_key(utm_link) from public.growth_cons_rows where deleted_at is null
      union select utm_key                          from public.growth_sc_rows   where deleted_at is null
    ) x
  ), l as materialized (
    select public.growth__key_clean(public.vsat__norm_utm(lm.primary_utm)) k,
           (coalesce(lm.user_registration_date, lm.created_at) at time zone 'Asia/Kolkata')::date d,
           exists (select 1 from public.vsat_payments vp where vp.lead_id = lm.lead_id) paid,
           exists (select 1 from public.application_manager am where am.lead_id = lm.lead_id and am.enrollment_stage = 'approved') enrolled
      from public.lead_manager lm
     where lm.primary_utm is not null
       and public.vsat__norm_utm(lm.primary_utm) ~ v_re
       and not public.app__is_internal_email(lm.registered_email)
  ), u as (
    select l.k, count(*)::int leads, count(*) filter (where l.paid)::int payments, count(*) filter (where l.enrolled)::int enrollments,
           min(l.d) first_d, max(l.d) last_d
      from l
     where (v_from is null or l.d >= v_from) and (v_to is null or l.d <= v_to)
       and l.k not in (select k from known where k is not null)
     group by l.k
  ), rows_ as (
    select a.id, a.ad_name label, c.name campaign, c.campaign_start s, public.growth__utm_key(a.utm_link) k
      from public.growth_ad_rows a left join public.vsat_campaigns c on c.id = a.campaign_id
     where ch = 'ads' and a.deleted_at is null
    union all
    select a.id, i.name || ' · ' || a.platform, c.name, c.campaign_start, public.growth__utm_key(a.utm_link)
      from public.growth_infl_posts a join public.growth_influencers i on i.id = a.influencer_id
      left join public.vsat_campaigns c on c.id = a.campaign_id
     where ch = 'influencers' and a.deleted_at is null
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'key', u.k, 'leads', u.leads, 'payments', u.payments, 'enrollments', u.enrollments, 'first_date', u.first_d, 'last_date', u.last_d,
      'suggest', (select coalesce(jsonb_agg(jsonb_build_object('row_id', s.id, 'label', s.label, 'campaign', s.campaign) order by s.s desc nulls last, s.label), '[]'::jsonb)
                    from (select r.* from rows_ r
                           where r.k is not null and regexp_replace(r.k, '^.*/', '') = any (string_to_array(u.k, '/'))
                           order by r.s desc nulls last, r.label limit 3) s))
      order by u.leads desc, u.k), '[]'::jsonb)
    into v_keys from u;

  select coalesce(jsonb_agg(jsonb_build_object('row_id', a.row_id, 'alias_key', a.alias_key) order by a.created_at, a.alias_key), '[]'::jsonb)
    into v_alias from public.growth_utm_aliases a where a.channel = ch;

  return jsonb_build_object('keys', v_keys, 'aliases', v_alias, 'from', v_from, 'to', v_to);
end $fn$;

-- ═══════════════════════════════ grants ═══════════════════════════════

revoke all on function public.growth__key_clean(text) from public, anon, authenticated;
revoke all on function public.growth__key_forms(text) from public, anon, authenticated;
revoke all on function public.growth__alias_norm(text) from public, anon, authenticated;
revoke all on function public.growth__row_keys() from public, anon, authenticated;
revoke all on function public.growth__alias_map() from public, anon, authenticated;
revoke all on function public.growth__leads(text[]) from public, anon, authenticated;
revoke all on function public.growth_row_aliases_save(jsonb) from public, anon;
revoke all on function public.growth_unmatched_utms(jsonb) from public, anon;
grant execute on function public.growth_row_aliases_save(jsonb) to authenticated;
grant execute on function public.growth_unmatched_utms(jsonb) to authenticated;
