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

## The code cut (draft, 10 Dec 2026)

Built from `main` plus staging's version of every file that differs (245 files). It passes `pnpm test` (1724 + 17) and
typecheck (the 13 known errors only) — CI's `pnpm build` runs on the release PR.

- Left as `main` has them: the release notes and scripts of earlier releases (`docs/release/*`, `scripts/release/*`, 21
  files only `main` has), `src/lib/vsat/counselling-override.ts` (production's interim override helper; Release A's drawer
  no longer uses it), and `supabase/tests/growth_consultants_listing.test.sql` (a Growth test changed on staging, not part
  of this release).
- In it besides VSAT: the 0208 security fixes (they touch the Growth, Insights, PeerPath, PYQ, apply and admin pages —
  decided D5), the Calling Data stage columns, the Wheebox name clean-up, and "links in a saved email open in a new tab".
- `vercel.json` adds the `/api/cron/vsat-interviews` job (every 10 minutes).

The cut is rebuilt on release day from the latest staging, after the last staging merges.
