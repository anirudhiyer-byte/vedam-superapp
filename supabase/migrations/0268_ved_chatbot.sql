-- 0268 · Ved — admissions chatbot for vedam.org (database part) — STAGING FIRST; production only with the owner's OK.
-- Decision record: docs/decisions/0003-ved-chatbot.md
--
-- What
--   Tables (RLS on, no policies, no table grants to anyone, not even service_role: only the functions below):
--     ved_sessions     one chat window. Found by the SHA-256 of a random 256-bit cookie token (the token itself is
--                      never stored). user_id is set once the student logs in.
--     ved_messages     the student's messages and Ved's replies (one reply per student message). Deleted after 90 days.
--     ved_unanswered   questions Ved could not answer from the FAQ, for the admin list (the team adds FAQs from it).
--     ved_ai_usage     AI calls and tokens per India day (daily cap).
--   Flags (app_flags): ved_chat = 'off' | 'on' (seeded 'off'; admins can chat while 'off', to test before opening)
--                      ved_daily_ai_calls = AI answers allowed per India day (seeded 3000)
--   Functions
--     ved_chat_begin(p)               server only (service_role): checks + stores the student's message
--     ved_chat_finish(p)              server only (service_role): stores Ved's reply, unanswered row, token usage
--     ved_admin_unanswered_list(p)    admin (authenticated + is_admin())
--     ved_admin_unanswered_set(p)     admin (authenticated + is_admin())
--     ved__cleanup()                  pg_cron 'ved-cleanup', daily
--
-- Why server only for the chat functions: visitors on vedam.org are not logged in (no auth.uid()), and the reply
--   must be exactly what the AI returned, so browsers must never write it. The API route (/api/ved/chat) checks the
--   login itself (supabase.auth.getUser) and passes user_id; it never takes user_id from the browser.
--
-- Rules (all in the database)
--   * First question free per chat window when not logged in. The next question → SIGNUP_REQUIRED; that question is
--     kept as "pending" and answered after login with {resume: true}. At most 5 free questions per visitor IP per day
--     (IP arrives as a SHA-256 hash, never in clear). Greetings do not use the free question.
--   * Logged in: 30 questions a day per student (admins: no daily limit). Any window: 20 messages an hour.
--   * Abusive message (found by the server's filter): stored as '[filtered]', 3 strikes → 10-minute cool-down.
--   * AI calls per India day ≤ ved_daily_ai_calls → else BUDGET (the route shows the counsellor card).
--   * A window that belongs to one user is never used by another user or by a logged-out visitor (SESSION_MISMATCH:
--     the route starts a new window).
--   * Unknown request keys and wrong types are refused (BAD_REQUEST).
--
-- Data structures / cost (per message)
--   session by token_hash: unique b-tree, O(log n) · history: (session_id, id desc) index, last 4 rows, O(log n)
--   rate limits: pp_rate_hit (0033), one upsert on its primary key, O(1) · usage: one upsert on the day key, O(1)
--   Considered and not used: history as a jsonb array on the session row (rewrites a growing row every message, harder
--   90-day clean-up); a signed cookie with the session id (needs a secret, cannot be revoked; a random token stored
--   hashed does the same job with nothing to configure).
--
-- Rollback: supabase/rollback/0268_ved_chatbot_down.sql · Tests: supabase/tests/ved_chatbot.test.sql

-- ── 1. tables ─────────────────────────────────────────────────────────────────
create table if not exists public.ved_sessions (
  id                 uuid primary key default gen_random_uuid(),
  token_hash         text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  user_id            uuid references public.profiles (id) on delete cascade,
  source             text not null default 'vedam_org' check (source in ('vedam_org', 'vedam_one')),
  free_used          boolean not null default false,
  strikes            smallint not null default 0 check (strikes between 0 and 10),
  cooled_until       timestamptz,
  pending_message_id bigint,
  created_at         timestamptz not null default now(),
  last_at            timestamptz not null default now()
);
create index if not exists ved_sessions_user on public.ved_sessions (user_id) where user_id is not null;
create index if not exists ved_sessions_last on public.ved_sessions (last_at);

create table if not exists public.ved_messages (
  id                 bigint generated always as identity primary key,
  session_id         uuid not null references public.ved_sessions (id) on delete cascade,
  role               text not null check (role in ('student', 'ved')),
  kind               text not null check (kind in ('question', 'greeting', 'fees', 'abuse', 'answer', 'unanswered', 'error')),
  reply_to           bigint references public.ved_messages (id) on delete cascade,
  text               text not null check (char_length(text) between 1 and 2000),
  faq_id             text check (faq_id ~ '^[A-Za-z0-9_-]{1,32}$'),
  model              text check (char_length(model) <= 64),
  input_tokens       integer check (input_tokens >= 0),
  output_tokens      integer check (output_tokens >= 0),
  cache_read_tokens  integer check (cache_read_tokens >= 0),
  cache_write_tokens integer check (cache_write_tokens >= 0),
  created_at         timestamptz not null default now(),
  constraint ved_messages_role_kind check (
    (role = 'student' and kind in ('question', 'greeting', 'fees', 'abuse') and reply_to is null and char_length(text) <= 500)
    or (role = 'ved' and kind in ('answer', 'unanswered', 'fees', 'greeting', 'error') and reply_to is not null))
);
create unique index if not exists ved_messages_one_reply on public.ved_messages (reply_to) where reply_to is not null;
create index if not exists ved_messages_session on public.ved_messages (session_id, id desc);
create index if not exists ved_messages_created on public.ved_messages (created_at);

alter table public.ved_sessions drop constraint if exists ved_sessions_pending_fk;
alter table public.ved_sessions add constraint ved_sessions_pending_fk
  foreign key (pending_message_id) references public.ved_messages (id) on delete set null;

create table if not exists public.ved_unanswered (
  id          bigint generated always as identity primary key,
  message_id  bigint unique references public.ved_messages (id) on delete set null,
  question    text not null check (char_length(question) between 1 and 500),
  status      text not null default 'new' check (status in ('new', 'added_to_faq', 'ignored')),
  note        text check (note is null or char_length(note) <= 500),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  handled_at  timestamptz,
  handled_by  uuid
);
create index if not exists ved_unanswered_status_created on public.ved_unanswered (status, created_at desc);

create table if not exists public.ved_ai_usage (
  day                date primary key,
  calls              integer not null default 0,
  input_tokens       bigint not null default 0,
  output_tokens      bigint not null default 0,
  cache_read_tokens  bigint not null default 0,
  cache_write_tokens bigint not null default 0
);

alter table public.ved_sessions   enable row level security;
alter table public.ved_messages   enable row level security;
alter table public.ved_unanswered enable row level security;
alter table public.ved_ai_usage   enable row level security;
revoke all on table public.ved_sessions, public.ved_messages, public.ved_unanswered, public.ved_ai_usage
  from public, anon, authenticated, service_role;

comment on table public.ved_sessions   is 'Ved chatbot (0268): chat windows. RLS on, no policies; ved_* functions only.';
comment on table public.ved_messages   is 'Ved chatbot (0268): messages, deleted after 90 days. RLS on, no policies; ved_* functions only.';
comment on table public.ved_unanswered is 'Ved chatbot (0268): questions Ved could not answer. RLS on, no policies; ved_* functions only.';
comment on table public.ved_ai_usage   is 'Ved chatbot (0268): AI calls and tokens per India day. RLS on, no policies; ved_* functions only.';

-- ── 2. flags (a fresh database starts closed) ─────────────────────────────────
insert into public.app_flags (key, value, updated_at, updated_by)
values ('ved_chat', 'off', now(), '0268'),
       ('ved_daily_ai_calls', '3000', now(), '0268')
on conflict (key) do nothing;

-- ── 3. server: begin a message ────────────────────────────────────────────────
-- p: { token_hash: 64 hex, user_id?: uuid|null, ip_hash?: 64 hex|null, source?: 'vedam_org'|'vedam_one',
--      kind: 'question'|'greeting'|'fees'|'abuse', text: string }      — a new message
--  or { token_hash, user_id, ip_hash?, source?, resume: true }          — answer the pending question after login
-- → { ok, code, ... }   codes: OK, ABUSE, SIGNUP_REQUIRED, NOTHING_PENDING, COOL_DOWN, RATE_LIMITED, DAILY_LIMIT,
--                              BUDGET, OFF, SESSION_MISMATCH, NOT_LOGGED_IN, TEXT_LENGTH, BAD_REQUEST
create or replace function public.ved_chat_begin(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_uuid_re constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_token text; v_uid uuid; v_ip text; v_src text; v_kind text; v_text text; v_resume boolean;
  v_admin boolean := false; v_cap int; v_cap_txt text; v_calls int; v_free boolean := false;
  v_msg bigint; v_hist jsonb; v_until timestamptz;
  s public.ved_sessions%rowtype;
begin
  -- request shape
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e
                 where e.key not in ('token_hash', 'user_id', 'ip_hash', 'source', 'kind', 'text', 'resume'))
     or jsonb_typeof(p->'token_hash') is distinct from 'string'
     or coalesce(jsonb_typeof(p->'user_id'), 'null') not in ('string', 'null')
     or coalesce(jsonb_typeof(p->'ip_hash'), 'null') not in ('string', 'null')
     or coalesce(jsonb_typeof(p->'source'), 'string') <> 'string'
     or coalesce(jsonb_typeof(p->'resume'), 'boolean') <> 'boolean' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_token  := p->>'token_hash';
  v_ip     := p->>'ip_hash';
  v_src    := coalesce(p->>'source', 'vedam_org');
  v_resume := coalesce((p->>'resume')::boolean, false);
  if v_token !~ '^[0-9a-f]{64}$'
     or (v_ip is not null and v_ip !~ '^[0-9a-f]{64}$')
     or (p->>'user_id' is not null and lower(p->>'user_id') !~ v_uuid_re)
     or v_src not in ('vedam_org', 'vedam_one') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  if v_resume then
    if p ? 'kind' or p ? 'text' then return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST'); end if;
  else
    if jsonb_typeof(p->'kind') is distinct from 'string' or jsonb_typeof(p->'text') is distinct from 'string'
       or (p->>'kind') not in ('question', 'greeting', 'fees', 'abuse') then
      return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
    end if;
    v_kind := p->>'kind';
    -- plain text: control characters out, long runs of new lines shortened, trimmed
    v_text := btrim(regexp_replace(regexp_replace(p->>'text', '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '', 'g'),
                                   '\n{3,}', E'\n\n', 'g'));
    if char_length(v_text) < 1 or char_length(v_text) > 500 then
      return jsonb_build_object('ok', false, 'code', 'TEXT_LENGTH');
    end if;
    if v_kind = 'abuse' then v_text := '[filtered]'; end if;
  end if;
  v_uid := (p->>'user_id')::uuid;

  -- who
  if v_uid is not null then
    if not exists (select 1 from public.profiles pr where pr.id = v_uid) then
      return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN');
    end if;
    v_admin := coalesce(public.has_role(v_uid, 'admin'::public.app_role), false);
  end if;

  -- switch: closed for everyone except admins
  if coalesce((select fl.value from public.app_flags fl where fl.key = 'ved_chat'), 'off') <> 'on' and not v_admin then
    return jsonb_build_object('ok', false, 'code', 'OFF');
  end if;

  -- the chat window (created on first use; locked so two tabs cannot both use the free question)
  insert into public.ved_sessions (token_hash, user_id, source) values (v_token, v_uid, v_src)
  on conflict (token_hash) do nothing;
  select * into s from public.ved_sessions vs where vs.token_hash = v_token for update;
  if s.user_id is not null and s.user_id is distinct from v_uid then
    return jsonb_build_object('ok', false, 'code', 'SESSION_MISMATCH');
  end if;
  if s.user_id is null and v_uid is not null then
    s.user_id := v_uid;
  end if;
  update public.ved_sessions vs set user_id = s.user_id, last_at = now() where vs.id = s.id;

  if s.cooled_until is not null and s.cooled_until > now() then
    return jsonb_build_object('ok', false, 'code', 'COOL_DOWN', 'until', s.cooled_until);
  end if;
  if not public.pp_rate_hit('ved:s:' || s.id::text, 20, 3600) then
    return jsonb_build_object('ok', false, 'code', 'RATE_LIMITED');
  end if;

  -- the message
  if v_resume then
    if s.pending_message_id is null then
      return jsonb_build_object('ok', false, 'code', 'NOTHING_PENDING');
    end if;
    if s.user_id is null then
      return jsonb_build_object('ok', false, 'code', 'SIGNUP_REQUIRED');
    end if;
    select m.id, m.kind, m.text into v_msg, v_kind, v_text
      from public.ved_messages m where m.id = s.pending_message_id;
    update public.ved_sessions vs set pending_message_id = null where vs.id = s.id;
    if v_msg is null or exists (select 1 from public.ved_messages r where r.reply_to = v_msg) then
      return jsonb_build_object('ok', false, 'code', 'NOTHING_PENDING');
    end if;
  else
    insert into public.ved_messages (session_id, role, kind, text)
    values (s.id, 'student', v_kind, v_text)
    returning id into v_msg;
  end if;

  if v_kind = 'abuse' then
    if s.strikes + 1 >= 3 then
      v_until := now() + interval '10 minutes';
      update public.ved_sessions vs set strikes = 0, cooled_until = v_until where vs.id = s.id;
    else
      update public.ved_sessions vs set strikes = s.strikes + 1 where vs.id = s.id;
    end if;
    return jsonb_build_object('ok', false, 'code', 'ABUSE', 'message_id', v_msg, 'cooled_until', v_until);
  end if;

  if v_kind = 'greeting' then
    return jsonb_build_object('ok', true, 'code', 'OK', 'session_id', s.id, 'message_id', v_msg, 'kind', v_kind,
                              'text', v_text, 'history', '[]'::jsonb, 'free', false);
  end if;

  -- question / fees: the account gate
  if s.user_id is null then
    -- nested on purpose: the IP counter only moves when this window still has its free question
    if not s.free_used and v_ip is not null then
      if not public.pp_rate_hit('ved:free:' || v_ip, 5, 86400) then
        s.free_used := true;   -- this IP has had its free questions today
      end if;
    end if;
    if s.free_used then
      update public.ved_sessions vs set pending_message_id = v_msg where vs.id = s.id;
      return jsonb_build_object('ok', false, 'code', 'SIGNUP_REQUIRED', 'message_id', v_msg);
    end if;
    update public.ved_sessions vs set free_used = true where vs.id = s.id;
    v_free := true;
  elsif not v_admin and not public.pp_rate_hit('ved:u:' || s.user_id::text, 30, 86400) then
    return jsonb_build_object('ok', false, 'code', 'DAILY_LIMIT');
  end if;

  -- AI budget (fees replies need no AI call)
  if v_kind = 'question' then
    v_cap_txt := (select fl.value from public.app_flags fl where fl.key = 'ved_daily_ai_calls');
    v_cap := case when v_cap_txt ~ '^[0-9]{1,7}$' then v_cap_txt::int else 3000 end;
    insert into public.ved_ai_usage as u (day, calls)
    values ((now() at time zone 'Asia/Kolkata')::date, 1)
    on conflict (day) do update set calls = u.calls + 1
    returning u.calls into v_calls;
    if v_calls > v_cap then
      return jsonb_build_object('ok', false, 'code', 'BUDGET', 'message_id', v_msg);
    end if;

    -- the last 2 turns of this window, oldest first (never taken from the browser)
    select coalesce(jsonb_agg(jsonb_build_object('role', h.role, 'text', h.text) order by h.id), '[]'::jsonb)
      into v_hist
      from (select m.id, m.role, m.text from public.ved_messages m
             where m.session_id = s.id and m.id < v_msg and m.kind in ('question', 'answer')
             order by m.id desc limit 4) h;
  end if;

  return jsonb_build_object('ok', true, 'code', 'OK', 'session_id', s.id, 'message_id', v_msg, 'kind', v_kind,
                            'text', v_text, 'history', coalesce(v_hist, '[]'::jsonb), 'free', v_free);
end $fn$;

-- ── 4. server: store Ved's reply ──────────────────────────────────────────────
-- p: { message_id: int, kind: 'answer'|'unanswered'|'fees'|'greeting'|'error', text: 1..2000,
--      faq_id?: string (required for 'answer', refused otherwise), model?: string,
--      usage?: { input_tokens, output_tokens, cache_read_tokens, cache_write_tokens } (whole numbers ≥ 0) }
-- → { ok, code: OK | ALREADY_DONE | NOT_FOUND | BAD_REQUEST, reply_id? }
create or replace function public.ved_chat_finish(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare
  v_msg bigint; v_kind text; v_text text; v_faq text; v_model text; u jsonb;
  v_in int := 0; v_out int := 0; v_cr int := 0; v_cw int := 0;
  m record; v_reply bigint;
begin
  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key not in ('message_id', 'kind', 'text', 'faq_id', 'model', 'usage'))
     or jsonb_typeof(p->'message_id') is distinct from 'number'
     or (p->>'message_id') !~ '^[0-9]{1,18}$'
     or jsonb_typeof(p->'kind') is distinct from 'string'
     or (p->>'kind') not in ('answer', 'unanswered', 'fees', 'greeting', 'error')
     or jsonb_typeof(p->'text') is distinct from 'string'
     or coalesce(jsonb_typeof(p->'faq_id'), 'null') not in ('string', 'null')
     or coalesce(jsonb_typeof(p->'model'), 'null') not in ('string', 'null')
     or coalesce(jsonb_typeof(p->'usage'), 'null') not in ('object', 'null') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_msg   := (p->>'message_id')::bigint;
  v_kind  := p->>'kind';
  v_text  := btrim(p->>'text');
  v_faq   := p->>'faq_id';
  v_model := p->>'model';
  if char_length(v_text) < 1 or char_length(v_text) > 2000
     or (v_kind = 'answer') <> (v_faq is not null)
     or (v_faq is not null and v_faq !~ '^[A-Za-z0-9_-]{1,32}$')
     or (v_model is not null and char_length(v_model) > 64) then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  u := p->'usage';
  if u is not null then
    if exists (select 1 from jsonb_each(u) e
                where e.key not in ('input_tokens', 'output_tokens', 'cache_read_tokens', 'cache_write_tokens')
                   or jsonb_typeof(e.value) <> 'number' or (e.value #>> '{}') !~ '^[0-9]{1,9}$') then
      return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
    end if;
    v_in  := coalesce((u->>'input_tokens')::int, 0);
    v_out := coalesce((u->>'output_tokens')::int, 0);
    v_cr  := coalesce((u->>'cache_read_tokens')::int, 0);
    v_cw  := coalesce((u->>'cache_write_tokens')::int, 0);
  end if;

  select sm.id, sm.session_id, sm.kind, sm.text into m
    from public.ved_messages sm where sm.id = v_msg and sm.role = 'student';
  if m.id is null then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;
  -- the reply must fit the question it answers
  if not ((v_kind in ('answer', 'unanswered') and m.kind = 'question')
          or (v_kind = 'fees' and m.kind = 'fees')
          or (v_kind = 'greeting' and m.kind = 'greeting')
          or (v_kind = 'error' and m.kind in ('question', 'fees', 'greeting'))) then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  begin
    insert into public.ved_messages (session_id, role, kind, reply_to, text, faq_id, model,
                                     input_tokens, output_tokens, cache_read_tokens, cache_write_tokens)
    values (m.session_id, 'ved', v_kind, v_msg, v_text, v_faq, v_model,
            case when u is null then null else v_in end, case when u is null then null else v_out end,
            case when u is null then null else v_cr end, case when u is null then null else v_cw end)
    returning id into v_reply;
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'code', 'ALREADY_DONE');
  end;

  if v_kind = 'unanswered' then
    insert into public.ved_unanswered (message_id, question) values (v_msg, m.text)
    on conflict (message_id) do nothing;
  end if;

  if u is not null then
    insert into public.ved_ai_usage as a (day, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens)
    values ((now() at time zone 'Asia/Kolkata')::date, v_in, v_out, v_cr, v_cw)
    on conflict (day) do update
      set input_tokens = a.input_tokens + excluded.input_tokens,
          output_tokens = a.output_tokens + excluded.output_tokens,
          cache_read_tokens = a.cache_read_tokens + excluded.cache_read_tokens,
          cache_write_tokens = a.cache_write_tokens + excluded.cache_write_tokens;
  end if;

  return jsonb_build_object('ok', true, 'code', 'OK', 'reply_id', v_reply);
end $fn$;

-- ── 5. admin: unanswered questions ────────────────────────────────────────────
-- p: { status?: 'new'|'added_to_faq'|'ignored'|'all' (default 'new'), limit?: 1..2000 (default 500) }
create or replace function public.ved_admin_unanswered_list(p jsonb default '{}'::jsonb)
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare v_status text; v_limit int; v_rows jsonb; v_counts jsonb;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if not public.is_admin() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;

  p := coalesce(p, '{}'::jsonb);
  if jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key not in ('status', 'limit'))
     or coalesce(jsonb_typeof(p->'status'), 'string') <> 'string'
     or coalesce(jsonb_typeof(p->'limit'), 'number') <> 'number' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_status := coalesce(p->>'status', 'new');
  if v_status not in ('new', 'added_to_faq', 'ignored', 'all') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  if p ? 'limit' and (p->>'limit') !~ '^[0-9]{1,4}$' then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_limit := least(greatest(coalesce((p->>'limit')::int, 500), 1), 2000);

  select coalesce(jsonb_agg(t.x order by t.at desc, t.id desc), '[]'::jsonb) into v_rows
  from (
    select q.created_at as at, q.id, jsonb_build_object(
             'id', q.id, 'question', q.question, 'status', q.status, 'note', q.note,
             'created_at', q.created_at, 'updated_at', q.updated_at, 'handled_at', q.handled_at,
             'handled_by', hb.email) as x
      from public.ved_unanswered q
      left join public.profiles hb on hb.id = q.handled_by
     where v_status = 'all' or q.status = v_status
     order by q.created_at desc, q.id desc
     limit v_limit
  ) t;

  select jsonb_build_object(
           'new', count(*) filter (where status = 'new'),
           'added_to_faq', count(*) filter (where status = 'added_to_faq'),
           'ignored', count(*) filter (where status = 'ignored'),
           'all', count(*))
    into v_counts from public.ved_unanswered;

  return jsonb_build_object('ok', true, 'code', 'OK', 'rows', v_rows, 'counts', v_counts);
end $fn$;

-- p: { id: int, status: 'new'|'added_to_faq'|'ignored', note?: string|null (≤ 500) }
create or replace function public.ved_admin_unanswered_set(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $fn$
declare v_uid uuid := auth.uid(); v_id bigint; v_status text; v_note text; v_old text;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'code', 'NOT_LOGGED_IN'); end if;
  if not public.is_admin() then return jsonb_build_object('ok', false, 'code', 'FORBIDDEN'); end if;

  if p is null or jsonb_typeof(p) <> 'object'
     or exists (select 1 from jsonb_each(p) e where e.key not in ('id', 'status', 'note'))
     or jsonb_typeof(p->'id') is distinct from 'number'
     or (p->>'id') !~ '^[0-9]{1,18}$'
     or jsonb_typeof(p->'status') is distinct from 'string'
     or (p->>'status') not in ('new', 'added_to_faq', 'ignored')
     or coalesce(jsonb_typeof(p->'note'), 'null') not in ('string', 'null') then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;
  v_id := (p->>'id')::bigint;
  v_status := p->>'status';
  v_note := nullif(btrim(p->>'note'), '');
  if v_note is not null and char_length(v_note) > 500 then
    return jsonb_build_object('ok', false, 'code', 'BAD_REQUEST');
  end if;

  select q.status into v_old from public.ved_unanswered q where q.id = v_id for update;
  if v_old is null then return jsonb_build_object('ok', false, 'code', 'NOT_FOUND'); end if;

  update public.ved_unanswered q
     set status = v_status,
         note = case when p ? 'note' then v_note else q.note end,
         updated_at = now(),
         handled_at = case when v_status = 'new' then null else now() end,
         handled_by = case when v_status = 'new' then null else v_uid end
   where q.id = v_id;

  return jsonb_build_object('ok', true, 'code', 'OK', 'id', v_id, 'status', v_status);
end $fn$;

-- ── 6. daily clean-up ─────────────────────────────────────────────────────────
create or replace function public.ved__cleanup()
returns jsonb language plpgsql security definer set search_path to '' as $fn$
declare n_s int; n_m int; n_u int; n_a int;
begin
  delete from public.ved_sessions where last_at < now() - interval '90 days';        -- their messages go with them
  get diagnostics n_s = row_count;
  delete from public.ved_messages where created_at < now() - interval '90 days';     -- old messages in long windows
  get diagnostics n_m = row_count;
  delete from public.ved_unanswered                                                  -- handled ones only
   where status <> 'new' and coalesce(handled_at, updated_at) < now() - interval '90 days';
  get diagnostics n_u = row_count;
  delete from public.ved_ai_usage where day < (now() at time zone 'Asia/Kolkata')::date - 400;
  get diagnostics n_a = row_count;
  return jsonb_build_object('sessions', n_s, 'messages', n_m, 'unanswered', n_u, 'usage_days', n_a);
end $fn$;

-- ── 7. grants ─────────────────────────────────────────────────────────────────
revoke all on function public.ved_chat_begin(jsonb) from public, anon, authenticated;
revoke all on function public.ved_chat_finish(jsonb) from public, anon, authenticated;
grant execute on function public.ved_chat_begin(jsonb) to service_role;
grant execute on function public.ved_chat_finish(jsonb) to service_role;
revoke all on function public.ved_admin_unanswered_list(jsonb) from public, anon;
revoke all on function public.ved_admin_unanswered_set(jsonb) from public, anon;
grant execute on function public.ved_admin_unanswered_list(jsonb) to authenticated;
grant execute on function public.ved_admin_unanswered_set(jsonb) to authenticated;
revoke all on function public.ved__cleanup() from public, anon, authenticated, service_role;

do $do$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('ved-cleanup', '41 3 * * *', 'select public.ved__cleanup()');
  else
    raise notice 'pg_cron is not installed: run select public.ved__cleanup() daily some other way';
  end if;
end $do$;
