# Talk to your Counsellor

A student asks a question and a counsellor calls them back. Migration `0258_talk_to_counsellor.sql`.

## Where the button is
- Vedam One: home page hero, next to "Start Building" → `/talk-to-counsellor`.
- vedam.org: link the button to `https://one.vedam.org/talk-to-counsellor?from=vedam_org` (staging:
  `…/talk-to-counsellor?from=vedam_org`). The request then shows "vedam.org" under From.
- **Not on the Apply page** (owner's instruction, 18 Dec 2026).

## Flow
- Not logged in → name, email, phone → phone OTP → lead (`/api/vsat/lead`, `lead_source = talk_to_counsellor`, same as
  Apply part 1, so the usual first-step message goes out) → question.
- Logged in, already a lead → question straight away. Logged in, not a lead → same form, no OTP if the phone is verified.
- A request already waiting → "Your question is with us. A counsellor will give you a call back."

## Rules (in the database)
- `counsellor_requests`: RLS on, no policies. Only `ctc_*` functions (`SECURITY DEFINER`, `search_path ''`, anon refused).
- Who asks = `auth.uid()`; name / phone / email are read from `lead_manager` / `profiles` at list time.
- Question 10–500 characters, plain text. Only `question` and `source` are accepted.
- One waiting request per student (`open` or `no_answer`; partial unique index). Asking again works after
  **Called** or **Closed**.
- 5 tries an hour per student (database) + 60 an hour per IP (`/api/counsellor/request`).
- No `utm_medium` is ever written: nothing goes to Elevate.

## Calling CRM (Phase 2, migration `0260_ctc_calling_link.sql`)
- A new request finds the student's calling lead (by login, then by phone) or creates one: `source = inbound`,
  `utm_source = talk_to_counsellor`, no `utm_medium`. One live lead per phone (existing unique index).
- The lead goes to the top of the queue: `hold = priority`, level 1, rank `1e10 − asked` (oldest request first, above
  every other level-1 lead). The question shows on the lead card notes ("Talk to your Counsellor: …").
- Closed by a caller/admin earlier → opened again. Closed by its VSAT stage (enrolled, offer lapsed, …) → not queued
  (`calling__tick` would close it again); the admin list says "Not queued: closed by VSAT stage". A promised callback stays.
- Call outcome (`calling_dispose`, unchanged) → request: connected / interested / not interested / callback → Called ·
  not connected → No answer (usual retry rules) · wrong number / DND → Closed.
- Admin marks Called / Close → priority off; Re-open → priority back.
- Callers only see it when `calling_autofill` + `calling_next_lead` are on (owner's switch, Gate 2). Until then the lead
  and its priority are ready and visible in Calling Data.
- Linking never blocks the student: on any error the request is saved with `calling_skip = error`.

## Topics, FAQs, call timing and the 24-hour reminder (migration `0261_ctc_topics_reminders_sla.sql`)
- **Topics (decision 5):** the question step asks for a topic first — Fees, Scholarship, VSAT exam, Campus, Other
  (`topic` column, optional in the database so old clients still work). Each topic shows short answers
  (`src/lib/counsellor/faqs.ts`, written from https://www.vedam.org/faqs; no fee amounts, degree from the partner
  universities) and a link to the full FAQ page. The topic goes into the calling note: "Talk to your Counsellor
  (Scholarship): …".
- **Call timing (decision 6):** the end screen says when to expect a call, from the calling hours in
  `calling_settings` (9 am – 9 pm). Inside the hours: "within 24 hours"; before 9 am: "after 9 am today"; after
  9 pm: "after 9 am tomorrow" (`callTimingLine`, India time whatever the browser's zone).
- **Student reminder:** while a request waits, the student sees when they asked. 24 hours after asking (or after
  their last reminder) they can send a reminder (`/api/counsellor/reminder` → `ctc_send_reminder`, 10–500 chars,
  same CSRF / IP limit / rate limit as the request). The database refuses earlier reminders (`TOO_SOON` with the
  time it opens). A reminder stays on the same request, puts the lead back at the top of the queue, and shows as an
  **alert** on the caller's card ("reminder after 24 h: …").
- **Counsellor alert:** pg_cron `ctc-sla-sweep` (every 15 min) flags any waiting request with no call for 24 hours
  (since the request or the last reminder): one `callback_overdue` alert per 24-hour window in the calling CRM.

## Admin
Growth → Calling → **Callback Requests** (admins only):
- The four success numbers for the last 7 / 14 / 30 days (`ctc_admin_stats`): requests per day, called within
  24 hours, new leads from this page, moved to application.
- Waiting / Open / No answer / Called / Closed / All. Waiting lists are **oldest first**; the rest newest first.
- A red **"N waiting over 24 h"** count, and an **Over 24 h** mark on those rows; topic tag and reminder count per row.
- Called · No answer · Close · Re-open, a note per request, a **Calling** column (queue position, caller, last
  outcome), Export CSV (now with Topic, Reminders, Over 24 h).

## Tests
- `src/lib/counsellor/request.test.ts`, `src/app/api/counsellor/request/route.test.ts`,
  `src/app/api/counsellor/reminder/route.test.ts`
- `supabase/tests/ctc_requests.test.sql` (Phase 1), `supabase/tests/ctc_calling_link.test.sql` (Phase 2, runs the
  real `calling_dispose`) and `supabase/tests/ctc_topics_reminders.test.sql` (0261); staging only, all roll
  themselves back
- Rollback: `0261_ctc_topics_reminders_sla_down.sql`, then `0260_ctc_calling_link_down.sql`, then
  `0258_talk_to_counsellor_down.sql` (drops the table: export the CSV first).
