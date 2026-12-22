-- 0272 · Ved chatbot: the FAQ list moves into the database — STAGING FIRST; production only with the owner's OK.
-- Decision record: docs/decisions/0003-ved-chatbot.md (D6 changed by the owner on 22 Dec 2026: database + admin page,
-- not a published Google Sheet).
--
-- Why: no "publish to web" sheet to set up or to break, Ved does not depend on Google, the sheet file (which also
--   holds student phone numbers and IPs in other tabs) is never linked anywhere, and the team adds a FAQ in the
--   same admin page where it sees the questions Ved could not answer.
--
-- What
--   ved_faq                     one row per FAQ. id = the FAQ ID the AI answers with (e.g. FAQ-025).
--                               Ved uses a row only when it is active AND has an answer.
--   ved_faq_for_chat()          server only (service_role): the rows Ved may use, in order
--   ved_admin_faq_list(p)       admin: every row + counts
--   ved_admin_faq_save(p)       admin: add one (the next FAQ-NNN id is made here) or change one
--   ved_admin_faq_import(p)     admin: add / update many rows from the team's sheet (CSV export)
--
-- Not touched: public.faqs (the FAQ accordion of the Vedam One site, read by browsers through its own policies).
--   It is a different list with a different access model; mixing them would change that page.
--
-- Rules
--   * RLS on, no policies, no table grants (not even service_role): functions only.
--   * Admin functions check is_admin() in the database. Unknown request keys and wrong types → BAD_REQUEST.
--   * Text is stored as plain text: control characters removed, runs of white space made one space, trimmed.
--   * An import never wipes an answer: a row whose answer is empty in the file keeps the answer already stored.
--     An import never hides or deletes a row either.
--   * FAQ IDs NONE and FEES are refused (the AI uses those words to say "no FAQ" / "fee question").
--   * Rows are hidden (active = false), not deleted: ved_messages.faq_id of old chats keeps its meaning.
--
-- Data structure / cost: primary key b-tree on id → O(log n) per save; the chat read is one ordered scan of
--   ~100 short rows, done by the server at most once every 2 minutes per instance (cached in a Map, O(1) lookups).
--   Not used: reading the table on every chat message (an extra query per message for data that changes a few
--   times a month); keeping the FAQ in code or in this migration (the team could not edit it).
--
-- Seed: scripts/ved/seed-faq.sql (the team's 75 rows of 22 Dec 2026; safe to re-run, never overwrites an edit).
-- Rollback: supabase/rollback/0272_ved_faq_down.sql · Tests: supabase/tests/ved_faq.test.sql

-- ── 1. table ──────────────────────────────────────────────────────────────────
create table if not exists public.ved_faq (
  id          text primary key check (id ~ '^[A-Za-z0-9_-]{1,32}$' and upper(id) not in ('NONE', 'FEES')),
  stage       text not null default '' check (char_length(stage) <= 60),
  question    text not null check (char_length(question) between 1 and 300),
  answer      text not null default '' check (char_length(answer) <= 1500),
  active      boolean not null default true,
  sort        integer not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  updated_by  uuid
);
create index if not exists ved_faq_sort on public.ved_faq (sort, id);

alter table public.ved_faq enable row level security;
revoke all on table public.ved_faq from public, anon, authenticated, service_role;
comment on table public.ved_faq is 'Ved chatbot (0272): the FAQ list Ved answers from. RLS on, no policies; ved_* functions only.';

-- plain text for a cell: control characters out, white space runs → one space, trimmed
create or replace function public.ved__clean(p text)
returns text language sql immutable set search_path to '' as $fn$
  select btrim(regexp_replace(regexp_replace(coalesce(p, ''), '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '', 'g'), '\s+', ' ', 'g'));
$fn$;

-- "FAQ-025" → 25 (for the order of the list); other ids → 0
create or replace function public.ved__faq_sort(p_id text)
returns integer language sql immutable set search_path to '' as $fn$
  select case when p_id ~ '^FAQ-[0-9]{1,6}$' then substr(p_id, 5)::integer else 0 end;
$fn$;

-- ── 2. server: the rows Ved may use ───────────────────────────────────────────
create or replace function public.ved_faq_for_chat()
returns jsonb language sql stable security definer set search_path to '' as $fn$
  select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'stage', f.stage, 'question', f.question, 'answer', f.answer)
                            order by f.sort, f.id), '[]'::jsonb)
    from public.ved_faq f
   where f.active and f.answer <> '';
$fn$;

-- ── 3. admin: list ────────────────────────────────────────────────────────────
-- p: { filter?: 'all' | 'live' | 'draft' | 'hidden' (default 'all') }
--    live = active with an answer (Ved uses it) · draft = active, no answer yet · hidden = switched off
create or replace function public.ved_admin_faq_list(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_filter text; v_rows jsonb; v_counts jsonb;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if not public.is_admin() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;
  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key <> 'filter')
     or coalesce(jsonb_typeof(p->'filter'), 'string') <> 'string' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_filter := coalesce(p->>'filter', 'all');
  if v_filter not in ('all', 'live', 'draft', 'hidden') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', f.id, 'stage', f.stage, 'question', f.question, 'answer', f.answer, 'active', f.active,
           'updated_at', f.updated_at, 'updated_by', ub.email) order by f.sort, f.id), '[]'::jsonb)
    into v_rows
    from public.ved_faq f
    left join public.profiles ub on ub.id = f.updated_by
   where case v_filter when 'live' then f.active and f.answer <> ''
                       when 'draft' then f.active and f.answer = ''
                       when 'hidden' then not f.active
                       else true end;

  select jsonb_build_object(
           'live', count(*) filter (where active and answer <> ''),
           'draft', count(*) filter (where active and answer = ''),
           'hidden', count(*) filter (where not active),
           'all', count(*))
    into v_counts from public.ved_faq;

  return jsonb_build_object('ok', true, 'code', 'OK', 'rows', v_rows, 'counts', v_counts);
end $fn$;

-- ── 4. admin: add or change one ───────────────────────────────────────────────
-- p: { id?: string (absent = a new FAQ; the next FAQ-NNN is made here), question: string (1..300),
--      answer?: string (≤ 1500), stage?: string (≤ 60), active?: boolean }
-- → { ok, code: OK | NOT_FOUND | BAD_REQUEST | QUESTION_LENGTH | ANSWER_LENGTH | FORBIDDEN | NOT_LOGGED_IN, id? }
create or replace function public.ved_admin_faq_save(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_id text; v_q text; v_a text; v_stage text; v_next int;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if not public.is_admin() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;

  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key not in ('id', 'question', 'answer', 'stage', 'active'))
     or coalesce(jsonb_typeof(p->'id'), 'string') <> 'string'
     or jsonb_typeof(p->'question') is distinct from 'string'
     or coalesce(jsonb_typeof(p->'answer'), 'string') <> 'string'
     or coalesce(jsonb_typeof(p->'stage'), 'string') <> 'string'
     or coalesce(jsonb_typeof(p->'active'), 'boolean') <> 'boolean' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_id := p->>'id';
  if v_id is not null and (v_id !~ '^[A-Za-z0-9_-]{1,32}$' or upper(v_id) in ('NONE', 'FEES')) then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_q := public.ved__clean(p->>'question');
  if char_length(v_q) < 1 or char_length(v_q) > 300 then
    return jsonb_build_object('ok', false, 'code', 'QUESTION_LENGTH');
  end if;
  if p ? 'answer' then
    v_a := public.ved__clean(p->>'answer');
    if char_length(v_a) > 1500 then return jsonb_build_object('ok', false, 'code', 'ANSWER_LENGTH'); end if;
  end if;
  if p ? 'stage' then
    v_stage := public.ved__clean(p->>'stage');
    if char_length(v_stage) > 60 then return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST'); end if;
  end if;

  if v_id is null then
    -- one new id at a time, so two admins adding together cannot get the same FAQ-NNN
    perform pg_advisory_xact_lock(hashtext('ved_faq_new_id'));
    select coalesce(max(public.ved__faq_sort(f.id)), 0) + 1 into v_next from public.ved_faq f;
    v_id := 'FAQ-' || lpad(v_next::text, 3, '0');
    insert into public.ved_faq (id, stage, question, answer, active, sort, updated_by)
    values (v_id, coalesce(v_stage, ''), v_q, coalesce(v_a, ''), coalesce((p->>'active')::boolean, true), v_next, v_uid);
    return jsonb_build_object('ok', true, 'code', 'OK', 'id', v_id, 'created', true);
  end if;

  update public.ved_faq f
     set question = v_q,
         answer = case when p ? 'answer' then v_a else f.answer end,
         stage = case when p ? 'stage' then v_stage else f.stage end,
         active = case when p ? 'active' then (p->>'active')::boolean else f.active end,
         updated_at = now(), updated_by = v_uid
   where f.id = v_id;
  if not found then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;
  return jsonb_build_object('ok', true, 'code', 'OK', 'id', v_id, 'created', false);
end $fn$;

-- ── 5. admin: import many (from the team's sheet) ─────────────────────────────
-- p: { rows: [ { id: string, question: string, answer?: string, stage?: string }, … ] }   at most 400 rows
-- → { ok, code, added, updated, unchanged, skipped }
--   skipped = a row with a bad id, a reserved id, no question, or text that is too long (the rest still goes in)
create or replace function public.ved_admin_faq_import(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_uid uuid := auth.uid(); r jsonb; v_id text; v_q text; v_a text; v_stage text;
  n_add int := 0; n_upd int := 0; n_same int := 0; n_skip int := 0; old public.ved_faq%rowtype;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if not public.is_admin() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key <> 'rows')
     or jsonb_typeof(p->'rows') is distinct from 'array'
     or jsonb_array_length(p->'rows') < 1 or jsonb_array_length(p->'rows') > 400 then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  for r in select value from jsonb_array_elements(p->'rows') loop
    if jsonb_typeof(r) <> 'object'
       or jsonb_typeof(r->'id') is distinct from 'string' or jsonb_typeof(r->'question') is distinct from 'string'
       or coalesce(jsonb_typeof(r->'answer'), 'string') <> 'string' or coalesce(jsonb_typeof(r->'stage'), 'string') <> 'string' then
      n_skip := n_skip + 1; continue;
    end if;
    v_id := btrim(r->>'id');
    v_q := public.ved__clean(r->>'question');
    v_a := public.ved__clean(r->>'answer');
    v_stage := public.ved__clean(r->>'stage');
    if v_id !~ '^[A-Za-z0-9_-]{1,32}$' or upper(v_id) in ('NONE', 'FEES')
       or char_length(v_q) < 1 or char_length(v_q) > 300 or char_length(v_a) > 1500 or char_length(v_stage) > 60 then
      n_skip := n_skip + 1; continue;
    end if;

    select * into old from public.ved_faq f where f.id = v_id for update;
    if not found then
      insert into public.ved_faq (id, stage, question, answer, sort, updated_by)
      values (v_id, v_stage, v_q, v_a, public.ved__faq_sort(v_id), v_uid);
      n_add := n_add + 1;
    else
      if v_a = '' then v_a := old.answer; end if;          -- an empty cell never wipes a stored answer
      if old.question = v_q and old.answer = v_a and old.stage = v_stage then
        n_same := n_same + 1;
      else
        update public.ved_faq f set question = v_q, answer = v_a, stage = v_stage, updated_at = now(), updated_by = v_uid
         where f.id = v_id;
        n_upd := n_upd + 1;
      end if;
    end if;
  end loop;

  return jsonb_build_object('ok', true, 'code', 'OK', 'added', n_add, 'updated', n_upd, 'unchanged', n_same, 'skipped', n_skip);
end $fn$;

-- ── 6. grants ─────────────────────────────────────────────────────────────────
revoke all on function public.ved__clean(text) from public, anon, authenticated;
revoke all on function public.ved__faq_sort(text) from public, anon, authenticated;
revoke all on function public.ved_faq_for_chat() from public, anon, authenticated;
grant execute on function public.ved_faq_for_chat() to service_role;
revoke all on function public.ved_admin_faq_list(jsonb) from public, anon;
revoke all on function public.ved_admin_faq_save(jsonb) from public, anon;
revoke all on function public.ved_admin_faq_import(jsonb) from public, anon;
grant execute on function public.ved_admin_faq_list(jsonb) to authenticated;
grant execute on function public.ved_admin_faq_save(jsonb) to authenticated;
grant execute on function public.ved_admin_faq_import(jsonb) to authenticated;
