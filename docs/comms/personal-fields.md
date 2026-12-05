# Personal fields in Send Communication (0202)

Asked by the admissions team on 5 Dec 2026: put the student's own details in a bulk email, e.g. "Hey {{first_name}}".

## How it works

- In **Communication Manager → Templates → + Build new**, click a field chip under the message to add it. Fields work
  in the subject, the message, and button labels / links. Write them with double braces: `{{name}}` (any case, spaces allowed).
- When sending (VSAT Applications, VSAT Leads, Product Users, the Communication hub), the **server** fills each
  recipient's own values from the database (`comms_merge_fields`). Nothing typed in the browser is used.
- Before sending, the screen checks every recipient. Anyone missing a value (e.g. no VPS yet, no interview booked) is
  **skipped** and listed; the button says `Send to N (skip M)`. Nobody gets a raw `{{vps}}` or an empty gap.
- A field the app doesn't know (e.g. `{{score}}`) blocks saving the template and blocks sending it.
- Preview and "Send test to myself" in the template builder use sample values; the Send screen previews the first real recipient.

| Field | Value |
|---|---|
| `{{name}}` / `{{first_name}}` | Registered name, tidied ("  riya  SHARMA" → "Riya Sharma"); without an application, the profile name |
| `{{application_id}}` | e.g. VDM-AB12CD34 |
| `{{vsat_name}}` / `{{exam_date}}` | The student's VSAT and its start in IST ("Thu, 3 Dec 2026, 3:00 pm") |
| `{{vps}}` | The VPS the admin grid shows: staff override, else calculated (2 decimals) |
| `{{campus}}` | The campus the student chose |
| `{{interview_time}}` / `{{interview_link}}` | The student's current, not-cancelled interview booking |

Matching a recipient: from VSAT Applications the application ID is sent and the database checks the email belongs to it
(registered or login email). Elsewhere the email must match exactly one application; an email on two applications gets
no VSAT values (skipped) — fix the duplicate first.

## Release to production (only with the owner's OK)

1. Apply `supabase/migrations/0202_comms_merge_fields.sql` on production. It needs only tables production already has
   (`cancelled_at` is read safely, so it works before the interview-scheduling release too).
2. Merge the app change to `main`.
3. Rollback: `supabase/rollback/0202_comms_merge_fields_down.sql` (templates with fields then can't be sent; others unaffected).

Tests: `src/lib/email/merge-fields.test.ts`, `src/app/api/events/send-campaign/route.test.ts`,
`supabase/tests/comms_merge_fields.test.sql` (15 checks, staging).
