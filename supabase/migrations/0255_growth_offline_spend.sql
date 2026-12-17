-- 0255 · Growth → School Connect → Spend, and Online / Offline spend on the Season Dashboard
--
-- Why (Ranita Ma'am, 17 Dec 2026): the Online vs Offline chart shows spend too, as an Online total and an Offline total.
--   School Connect and Education Fair costs are not recorded anywhere, so they are filled in by hand; until someone
--   does, they count as ₹0. An entry is not fixed to a month: one day, a few days (a fair) or any longer period.
--
-- What:
--   • Table growth_offline_spend: channel (school_connect | education_fair), date_from, date_to (= date_from for one
--     day; at most 366 days), amount in ₹ (0 – 1,00,00,00,000, 2 decimals), note (≤ 300), who / when, soft delete.
--     RLS on, no policies, no table grants: only the functions below touch it. audit_trigger() logs every change.
--   • growth_offline_spend_list(p)   → { rows: [...], totals: { school_connect, education_fair, all } } (live rows)
--     growth_offline_spend_save(p)   → { id }   (add, or change a live row by id)
--     growth_offline_spend_delete(p) → { deleted: 1 }   (soft delete; the row stays in the table and audit_log)
--   • growth__offline_spend(from, to) (private): each live entry counts by the days it shares with the window:
--       amount × (days inside the window) ÷ (days of the entry), rounded to the paisa.
--     e.g. ₹30,000 over 10–12 Dec is ₹10,000 a day, so a 11–22 Dec window counts ₹20,000.
--   • growth_season_spend(p): same answer as 0225 plus
--       manual  { school_connect, education_fair }   the entries above, for the window
--       by_mode { online, offline }
--         online  = ads + influencers + telegram + vedantu
--         offline = consultants + school_connect + education_fair
--       spend   = by_channel total + manual total  (= online + offline)
--     by_channel keeps its five keys and values (0225), so nothing that reads it changes.
--
-- Not changed: growth__season_spend (0225), every table but the new one, every other function.
-- Cost: one indexed range read of the (few) live entries per call: O(entries in the window).
-- Security: every RPC calls growth__admin() first (admin or Growth role, 0237); SECURITY DEFINER, search_path '';
--   revoked from public / anon, granted to authenticated; private helper revoked from everyone. Requests take only the
--   keys listed (UNKNOWN_KEY otherwise); values are checked in the database (BAD_VALUE / REQUIRED / NOT_FOUND).
--   created_by / updated_by / deleted_by come from auth.uid(), never from the request.
-- Rollback: supabase/rollback/0255_growth_offline_spend_down.sql
-- Tests:    supabase/tests/growth_offline_spend.test.sql

-- ═══════════════════════════════ table ═══════════════════════════════
create table if not exists public.growth_offline_spend (
  id          uuid primary key default gen_random_uuid(),
  channel     text not null check (channel in ('school_connect', 'education_fair')),
  date_from   date not null,
  date_to     date not null,
  amount      numeric(14, 2) not null check (amount >= 0 and amount <= 1000000000),
  note        text check (note is null or char_length(note) <= 300),
  created_by  uuid,
  created_at  timestamptz not null default now(),
  updated_by  uuid,
  updated_at  timestamptz not null default now(),
  deleted_by  uuid,
  deleted_at  timestamptz,
  check (date_to >= date_from and date_to - date_from <= 366)
);
create index if not exists growth_offline_spend_live on public.growth_offline_spend (date_from, date_to) where deleted_at is null;

alter table public.growth_offline_spend enable row level security;
revoke all on table public.growth_offline_spend from public, anon, authenticated;

drop trigger if exists trg_audit_growth_offline_spend on public.growth_offline_spend;
create trigger trg_audit_growth_offline_spend
  after insert or update or delete on public.growth_offline_spend
  for each row execute function public.audit_trigger();

-- ═══════════════════════════════ private: the entries of a window, split by day ═══════════════════════════════
create or replace function public.growth__offline_spend(p_from date, p_to date)
returns table (channel text, amount numeric)
language sql stable security definer set search_path to '' as $fn$
  select c.channel,
         coalesce(sum(round(s.amount * (least(s.date_to, p_to) - greatest(s.date_from, p_from) + 1)::numeric
                                     / (s.date_to - s.date_from + 1), 2)), 0)::numeric
    from (values ('school_connect'), ('education_fair')) c (channel)
    left join public.growth_offline_spend s
      on s.channel = c.channel and s.deleted_at is null and s.date_from <= p_to and s.date_to >= p_from
   group by c.channel;
$fn$;

-- ═══════════════════════════════ public: list ═══════════════════════════════
create or replace function public.growth_offline_spend_list(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_rows jsonb; v_tot jsonb;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array[]::text[]);
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', s.id, 'channel', s.channel, 'date_from', s.date_from, 'date_to', s.date_to,
           'amount', s.amount, 'note', s.note, 'updated_at', s.updated_at)
           order by s.date_from desc, s.created_at desc), '[]'::jsonb)
    into v_rows
    from (select * from public.growth_offline_spend where deleted_at is null
           order by date_from desc, created_at desc limit 5000) s;
  select jsonb_build_object(
           'school_connect', coalesce(sum(amount) filter (where channel = 'school_connect'), 0),
           'education_fair', coalesce(sum(amount) filter (where channel = 'education_fair'), 0),
           'all',            coalesce(sum(amount), 0))
    into v_tot
    from public.growth_offline_spend where deleted_at is null;
  return jsonb_build_object('rows', v_rows, 'totals', v_tot);
end $fn$;

-- ═══════════════════════════════ public: add / change ═══════════════════════════════
create or replace function public.growth_offline_spend_save(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare v_id uuid; v_ch text; v_from date; v_to date; v_amt numeric; v_note text; n int;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['id', 'channel', 'date_from', 'date_to', 'amount', 'note']);

  if p ? 'id' and jsonb_typeof(p->'id') <> 'null' then
    begin v_id := (p->>'id')::uuid; exception when others then raise exception 'BAD_VALUE: id' using errcode = '22023'; end;
  end if;

  v_ch := public.growth__txt(p, 'channel', 40);
  if v_ch is null then raise exception 'REQUIRED: channel' using errcode = '22023'; end if;
  if v_ch not in ('school_connect', 'education_fair') then raise exception 'BAD_VALUE: channel' using errcode = '22023'; end if;

  v_from := public.growth__date(p, 'date_from');
  if v_from is null then raise exception 'REQUIRED: date_from' using errcode = '22023'; end if;
  v_to := coalesce(public.growth__date(p, 'date_to'), v_from);
  if v_to < v_from or v_to - v_from > 366 then raise exception 'BAD_VALUE: date_to' using errcode = '22023'; end if;

  v_amt := public.growth__num(p, 'amount', 0, 1000000000);
  if v_amt is null then raise exception 'REQUIRED: amount' using errcode = '22023'; end if;
  v_amt := round(v_amt, 2);

  v_note := public.growth__txt(p, 'note', 300);

  if v_id is null then
    insert into public.growth_offline_spend (channel, date_from, date_to, amount, note, created_by, updated_by)
    values (v_ch, v_from, v_to, v_amt, v_note, auth.uid(), auth.uid())
    returning id into v_id;
  else
    update public.growth_offline_spend
       set channel = v_ch, date_from = v_from, date_to = v_to, amount = v_amt, note = v_note,
           updated_by = auth.uid(), updated_at = now()
     where id = v_id and deleted_at is null;
    get diagnostics n = row_count;
    if n = 0 then raise exception 'NOT_FOUND' using errcode = '22023'; end if;
  end if;
  return jsonb_build_object('id', v_id);
end $fn$;

-- ═══════════════════════════════ public: delete (soft) ═══════════════════════════════
create or replace function public.growth_offline_spend_delete(p jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare v_id uuid; n int;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['id']);
  begin v_id := (p->>'id')::uuid; exception when others then raise exception 'BAD_VALUE: id' using errcode = '22023'; end;
  if v_id is null then raise exception 'REQUIRED: id' using errcode = '22023'; end if;
  update public.growth_offline_spend
     set deleted_at = now(), deleted_by = auth.uid(), updated_at = now()
   where id = v_id and deleted_at is null;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'NOT_FOUND' using errcode = '22023'; end if;
  return jsonb_build_object('deleted', 1);
end $fn$;

-- ═══════════════════════════════ public: Season spend, now with manual entries and Online / Offline ═══════════════════════════════
create or replace function public.growth_season_spend(p jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare w record; v_by jsonb; v_total numeric; v_man jsonb; v_man_total numeric;
begin
  perform public.growth__admin();
  perform public.growth__keys(p, array['from', 'to', 'campaign_id']);
  select * into w from public.growth__season_window(p);
  select coalesce(jsonb_object_agg(s.channel, s.amount), '{}'::jsonb), coalesce(sum(s.amount), 0)
    into v_by, v_total
    from public.growth__season_spend(w.d_from, w.d_to) s;
  select coalesce(jsonb_object_agg(m.channel, m.amount), '{}'::jsonb), coalesce(sum(m.amount), 0)
    into v_man, v_man_total
    from public.growth__offline_spend(w.d_from, w.d_to) m;
  return jsonb_build_object(
    'spend', v_total + v_man_total,
    'by_channel', v_by,
    'manual', v_man,
    'by_mode', jsonb_build_object(
      'online',  coalesce((v_by->>'ads')::numeric, 0) + coalesce((v_by->>'influencers')::numeric, 0)
               + coalesce((v_by->>'telegram')::numeric, 0) + coalesce((v_by->>'vedantu')::numeric, 0),
      'offline', coalesce((v_by->>'consultants')::numeric, 0) + v_man_total),
    'from', w.d_from, 'to', w.d_to, 'locked', w.locked, 'campaign', w.camp_name);
end $fn$;

-- ═══════════════════════════════ grants ═══════════════════════════════
revoke all on function public.growth__offline_spend(date, date)   from public, anon, authenticated;
revoke all on function public.growth_offline_spend_list(jsonb)    from public, anon;
revoke all on function public.growth_offline_spend_save(jsonb)    from public, anon;
revoke all on function public.growth_offline_spend_delete(jsonb)  from public, anon;
revoke all on function public.growth_season_spend(jsonb)          from public, anon;
grant execute on function public.growth_offline_spend_list(jsonb)   to authenticated;
grant execute on function public.growth_offline_spend_save(jsonb)   to authenticated;
grant execute on function public.growth_offline_spend_delete(jsonb) to authenticated;
grant execute on function public.growth_season_spend(jsonb)         to authenticated;
