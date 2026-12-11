# Release A — release package (VSAT Phases 1–7 + security fixes)

Plan and decisions: the Claude Doc "Release A production plan (VSAT Phases 1-3)" (decided 10 Dec 2026: all phases
together, Phase 4–7 emails off, release only after the rehearsal on a copy of production passes; date in the plan).

| File | When | What |
|---|---|---|
| `precheck.sql` | production, before the migrations (read only) | P1–P8: nothing of Release A ran yet, the earlier production migrations are there, the patched functions are as on 10 Dec, pg_cron, Offer sent students (D6), upcoming interviews (D2), admin roles (D5), live email steps, overrides 0217 will move |
| `postcheck.sql` | production, after the migrations (read only) | Q1–Q7: every migration in the history, every function matches the expected fingerprint, Percentile and AI profile fixed, offer jobs scheduled, security (0208), Release A email steps not live, Override columns |
| `fingerprints.sql` | the rehearsal database, after all migrations | the list `postcheck.sql` Q2 must match — paste its result into `fp_want` (today it holds staging's list, only to test the script) |

Status values: `ok` · `STOP` (do not start) · `DECIDE` (a person decides, then go on) · `ROLLBACK` · `RERUN` ·
`SWITCH OFF` · `info`. Both checks create only a temporary function that disappears when the session ends.

Tested on staging, 10 Dec 2026: both scripts run without errors; the post-check's fingerprint check passed with staging's
list and caught one changed value. (On staging P1, P2 and P3 show STOP by design: staging already has the release.)

## Migrations, in this order (31)

0140, 0143, 0144, 0145, 0156, 0157, 0158, 0165, 0166, 0167, 0168, 0169, 0172, 0173, 0177, 0179, 0180, 0184, 0186, 0188,
0189, 0190, 0191, 0192, 0193, 0195, 0209, 0208, 0217, 0219, 0220 — each by its full name (see `precheck.sql`).
Not in the list: 0187, 0215 and 0218 (already on production, 10 Dec). 0219 puts the whole-number Percentile back after
0193; 0220 puts the AI profile's real VSAT maximums back after 0191.

## The code cut (rebuilt 11 Dec 2026, evening)

Built from `main` (after release #452) plus staging's version of every file that differs, with staging #453 (Counselling
panel: "Scholarship category" off by default) and this package: 279 files (201 new, 78 changed). It passes `pnpm test`
(124 files, 1869 tests + 17 node tests) and typecheck (the 13 known errors only) — CI's `pnpm build` runs on the release PR.

- Counselling panel default columns: sir's "Selected for counselling" sheet without "Scholarship category" (owner, 11 Dec),
  instead of production's interim 9-column list (#435 / #436). Production's test "Calculated % right before Scholarship %"
  goes with that list: in the sheet's layout the ±5 and the Override sit between the two (staging's 0184 / 0217 tests).

- Left as `main` has them: the release notes and scripts of earlier releases (`docs/release/*`, `scripts/release/*`, 21
  files only `main` has), `src/lib/vsat/counselling-override.ts` (production's interim override helper; Release A's drawer
  no longer uses it), and `supabase/tests/growth_consultants_listing.test.sql` (a Growth test changed on staging, not part
  of this release).
- In it besides VSAT: the 0208 security fixes (they touch the Growth, Insights, PeerPath, PYQ, apply and admin pages —
  decided D5), the Calling Data stage columns, the Wheebox name clean-up, and "links in a saved email open in a new tab".
- `vercel.json` adds the `/api/cron/vsat-interviews` job (every 10 minutes).

The cut is rebuilt on release day from the latest staging, after the last staging merges.

## Rehearsal (11 Dec 2026) — passed, with four changes to the plan

Production's structure was copied **read-only** (catalog queries; no student data) into a throwaway PostgreSQL 17.6
(same version as production), with Supabase's auth / pg_cron / pg_net / realtime shapes stubbed. The copy matched
production exactly: all 609 functions (same fingerprints and permissions), 146 tables, 379 checks, 107 foreign keys,
245 indexes, 33 views, 172 triggers, 70 policies, the 173-row migration history and the cron job names.

| Step | Result |
|---|---|
| `precheck.sql` | all ok (P1–P3); P4–P8 show production's real numbers only on production |
| 31 migrations, in order, each in one transaction | all ok, about 2 s in total |
| `postcheck.sql` | all ok after `fp_want` was replaced with the rehearsal's list (see the note in the file) |
| Data steps, with 10 made-up students shaped like production's cases | 0140 / 0145 mark pasted links manual (D2); 0177 moves "absent" rows to the new stage with history; 0217 moves overrides; nothing reaches Elevate |
| Staging rollback files, reverse order | run clean, **but do not give production back** (below) |
| Production rollback = steps 1 + 2 + 3 below | database identical to the pre-release copy; saved answers and moved rows restored |
| Re-apply after rollback | identical to the first run |
| 0228, 0103, 0229, 0230 after the 31 (and their rollbacks) | all ok; results match staging (whitespace / comments aside) |

### Re-run after release #452 (11 Dec 2026, evening)

Release #452 put `0229_growth_season_funnel` and `0230_growth_season_funnel_modes` on production (18:48). The copy was
brought to the same state (the two files are byte-for-byte the ones in `main`) and checked against production again,
read-only: all 613 functions have the same fingerprints and permissions, every structure group matches (the schema
grant differs only in order) and the 175-row history is the same. On that copy:

| Step | Result |
|---|---|
| `precheck.sql` | all ok (P1–P3) |
| 31 migrations | all ok |
| `postcheck.sql` | all ok (164 functions match) |
| 0228, 0103 | ok |
| Season Dashboard funnel (`growth__season_funnel`, total / online / offline) | runs before the release, after it and after the rollback |
| Production rollback (steps 1 + 2 + 3; 0103 and 0228 go down first) | identical to production with 0229 / 0230: structure, 613 functions, cron, history, extensions |
| Re-apply after rollback | identical to the first run |

No Release A migration, rollback or restore file touches the Season Dashboard functions.

Production's real data was checked read-only against every new check and unique index: no duplicate interview or
counselling bookings, every stage allowed. **8 students are on status "absent" at Interview scheduled (marked 10–11
Dec)**: 0177 moves them to "PI not appeared", and their application stage changes from interview_selected to
interview_rejected (what their dashboard shows). None is an Elevate lead. Decide before release (D7).

### Changes to the plan

1. **Rollback** — the staging rollback files restore *staging's* earlier versions. Production had its own (0203, 0204,
   0212, 0215, 0218, 0227), so after them 11 functions, one index and the 0227 column would differ, and 0184's rollback
   would delete the saved "Likeliness to pay" answers. Production rollback is therefore:
   1. `prod-rollback-1-backup.sql` (keeps the Likeliness-to-pay answers),
   2. the 31 `supabase/rollback/*_down.sql` files in reverse order, then delete their names from the history,
   3. `prod-rollback-3-restore.sql` (production's own pre-release bodies, read from production on 11 Dec; re-made
      if production changes before release day — P2 would show it).
2. **Post-check list** — `fp_want` is now the rehearsal's list.
3. **The code needs two more migrations** (both rehearsed, each with its rollback): `0228_vsat_profile_v2` (setting
   stays v1) and `0103_vsat_student_comms` (the drawer's documents and messages; production's drawer already calls it
   today and it does not exist there). Apply them after the post-check, in that order. (`0229` and `0230`, the Season
   Dashboard funnel, were in this list too; they went to production with release #452 on 11 Dec.)
4. **Not in the release**: staging's `0200_vsat_grid_exam_date` (applied on staging from an unmerged branch; staging's
   code does not use it).

Not covered by the rehearsal: Supabase's role permissions (the copy ran as superuser; the same migrations ran on
staging as `postgres`), the real pg_cron / pg_net / Google calls, and real student rows beyond the read-only checks.

### Decided on 11 Dec 2026 (owner)

- **D7:** the 8 students on status "absent" at Interview scheduled move to "PI not appeared" with 0177 (no reschedule first).
- **Extra migrations:** 0228 and 0103 go in, after the post-check, in that order (0229 and 0230 are already on
  production, release #452).
- **D5 admin roles:** Subhesh Kumar (subhesh@vedam.org) gets the admin role, with the current admins. gaurav.kayat@,
  aishani.chatterjee@ (keeps the VSAT panel as interviewer) and the shared connect@ lose the admin pages.
- **Vercel Production `ADMISSIONS_*`:** may be added after the release, but then production needs a Redeploy; until then
  bookings get no Meet link or invite (the sync skips with `google_not_configured` and picks them up after).
