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
- No Calling CRM link yet, no `utm_medium` written: nothing goes to Elevate. Phase 2 adds the calling queue.

## Admin
Growth → Calling → **Callback Requests** (admins only): Waiting / Open / No answer / Called / Closed / All,
Called · No answer · Close · Re-open, a note per request, Export CSV.

## Tests
- `src/lib/counsellor/request.test.ts`, `src/app/api/counsellor/request/route.test.ts`
- `supabase/tests/ctc_requests.test.sql` (staging only, rolls itself back)
- Rollback: `supabase/rollback/0258_talk_to_counsellor_down.sql` (drops the table: export the CSV first).
