# Talk to your Counsellor (Phase 1)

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

## Admin
Growth → Calling → **Callback Requests** (admins only): Waiting / Open / No answer / Called / Closed / All,
Called · No answer · Close · Re-open, a note per request, a **Calling** column (queue position, caller, last outcome),
Export CSV.

## Tests
- `src/lib/counsellor/request.test.ts`, `src/app/api/counsellor/request/route.test.ts`
- `supabase/tests/ctc_requests.test.sql` (Phase 1) and `supabase/tests/ctc_calling_link.test.sql` (Phase 2, runs the
  real `calling_dispose`); staging only, both roll themselves back
- Rollback: `supabase/rollback/0260_ctc_calling_link_down.sql` first, then `0258_talk_to_counsellor_down.sql`
  (drops the table: export the CSV first).
