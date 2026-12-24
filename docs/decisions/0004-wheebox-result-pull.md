# 0004 · Wheebox result pull: ask for every attempt, store it like the callback

- **Status:** Accepted (staging). Production: not applied — needs explicit approval.
- **Date:** 24 Dec 2026
- **Owner:** (fill in before merge)
- **Migrations:** none
- **Rollback:** revert the commit. No data or schema change.

## Context

- "Pull results" (Exam Center → Exam dates, Exam Evaluation, and the mock pull) never stored a result on production. On 24 Dec 2026 all 104 rows of `vsat_exam_results` were callback-shaped (`OVERALL` at the root); none came from a pull.
- The result callback stopped arriving after 14 Dec 2026. VSAT-2 (23 and 24 Dec, Wheebox test 172202) had no result in the app while Wheebox held the results.
- A developer verified a working call against the live account (company 1553000, `wgc.wheebox.com`) on 24 Dec 2026. It differs from what we sent in three ways:

  | | Working call | What we sent |
  |---|---|---|
  | Header | `Content-Type: application/json` (415 without it) | no Content-Type |
  | `dateOfExam` | blank = every attempt; a date only matches an attempt's exact end time | `YYYY-MM-DD` |
  | Format | `OS` | the `osr_format` setting (`osr`) |

- We could not call Wheebox ourselves to see which of the three is fatal, so the pull now matches the working call in all three.
- The route reported every failure as "no result yet", so a refused call looked like "the student has not submitted".
- The answer is `{ "status": "success", "result": [ … ] }`, one element per attempt, each in the callback's shape. A student with no attempt gets one element with only their details. Errors are an AES-hex body.

## Decision

1. `fetchResult` sends `Content-Type: application/json`, and keeps the HTTP status when the body cannot be read.
2. The pulls use `fetchAllResults`: format `OS`, blank `dateOfExam`.
3. `resultAttempts` returns the submitted attempts, oldest first. Main VSAT keeps the attempts that ended on the exam date's day (IST), because two VSAT dates can share one Wheebox test (23 and 24 Dec 2026 both used 172202). The mock keeps all attempts.
4. Attempts are stored oldest first, exactly as the callback would have delivered them. Each attempt is one ledger row whose `raw` is the attempt itself, and the application is updated each time, so it ends on the latest attempt. Because `OVERALL` is at the root of `raw`, the admin tables (0172) and the student drawer (0212) read a pulled result like a pushed one.
5. A pull that stores nothing says why: `no result yet`, `wheebox http <status>` or `wheebox: <message>`. These routes are admin-only.
6. No database change. `osr_format` still drives the test link, and so the callback's payload. The pulls no longer read it.

## Alternatives considered

- **Store only the latest attempt.** Simpler, but the earlier attempt would not be in the ledger, and a pulled student would look different from a pushed one.
- **Send the configured format (`osr`).** Not verified on the result API; `OS` is. The cost is that a pulled result has no `reportLink`. Worth trying `OSR` on staging later.
- **Send the exam date.** The API matches the date against the attempt's exact end time, which we do not know before the pull.
- **Match attempts by the slot's start and end time instead of the day.** Stricter, but a late submission would be dropped. The day is what the old code meant to send.

## Consequences

- A student with two attempts on the exam day shows the later attempt in the app, the same as with the callback. Which attempt counts is an admissions decision; both attempts stay in the ledger.
- A pulled result has no `reportLink` (no proctoring report link).
- The bulk pull still skips a student who already has a ledger row for the date's test id. If a student moved between two dates that share a test and already has a row from the first date, use the single-student pull.
- The ledger insert and the application update are two separate writes, as before. If the second fails, the ledger row exists and the next bulk pull skips the student; use the single-student pull to repair.
- Until the staging test passes, this is verified only against a fake Wheebox that behaves as the live API was seen to behave (`src/app/api/vsat/exam/pull-routes.test.ts`).
