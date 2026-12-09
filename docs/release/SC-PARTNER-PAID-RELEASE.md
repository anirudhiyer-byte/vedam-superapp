# Release runbook — School Connect: Elevate-paid students on the Listing and Performance (0211 + Listing cards)

**Status:** READY (on `staging`: PR #386 merged, PR #389). Not on production yet.
**Owner sign-off is required before every step marked ⚠️.**
**Golden rule:** staging → test → production. Database first, code second.

## 1. What this release contains

| Part | Files |
| --- | --- |
| Database | 1 migration: `supabase/migrations/0211_growth_sc_partner_paid.sql` (rollback: `supabase/rollback/0211_growth_sc_partner_paid_down.sql`) |
| App code | `src/lib/growth/schoolconnect.ts` (Listing cards), `src/lib/growth/schoolconnect.test.ts` (new unit tests) |
| Tests | `supabase/tests/growth_sc_partner_paid.test.sql` (staging only) |
| Checks | `scripts/release/sc-partner-paid-pre.sql`, `scripts/release/sc-partner-paid-post.sql` (read only) |

Why (production, 9 Dec 2026): Elevate showed 103 paid forms and the Season Dashboard 103 School Connect paid, but the
School Connect Listing and Performance showed 91 (and the Listing cards showed one more than Performance).

- **0211** changes one function, `growth__sc_signups`: a student with an Elevate payment (`vsat_payments.provider =
  'partner'`) counts under the UTM key of their first Elevate push with a School Connect key; their sign-up day is that
  push day when their first touch is not School Connect. Everyone else is unchanged. This is the 0201 rule, now also on the
  School Connect pages. Callers (`growth__sc_attr` → Listing, `growth__scperf_people` → Performance cards and drill) are
  not changed.
- **Listing cards:** `kpis()` now uses the Performance rule (Touchpoints = distinct UTM links, all-time totals once per UTM
  key), so a UTM with a row in two VSATs is not counted twice. The two pages always show the same totals.

Done before this release (production data, 9 Dec, with the owner's OK): 3 test Elevate entries (`karan-mehta`, 1 Dec) were
removed with the existing admin **Delete lead** (audited in `vsat_admin_deletions`), and their 3 Listing rows were moved to
Trash. Elevate-paid went 106 → 103.

**Not in this release:** the migrations on `staging` only (for example 0208, 0209, 0210). This branch was cut from `main`.
0211 does not need them (0210 on staging is a different change that took the number first; 0211 does not depend on it).

## 2. What was checked before writing this (9 Dec 2026)

- Production and staging had the same `growth__sc_signups` (md5 `0ec44e7766e6678904cb4c527ad11d9f`) and grants before
  0211, and the same fingerprint of the functions 0211 must not change (`8 fns · 8cf2620a5b40`).
- The rollback file is the 0197 text verbatim; after down on staging, all five School Connect functions matched the
  pre-change snapshot (md5 + ACL). Applied text = file text (prosrc md5 `b68589989d66a56bf2cc5b3a1172bdce`).
- Staging tests: `growth_sc_partner_paid` 4 failed before 0211 (the bug), 14/14 after; `growth_schoolconnect` (0146) all
  pass; `growth_sc_source_alias` (0197) 24/24; `growth_sc_auto_rows` (0205) 27/27.
- Unit tests: `pnpm test` 113 files / 1689 tests + 17 node tests pass; typecheck only the 13 known errors; ESLint clean.
- **Production, read-only:** the new rule run as a SELECT gives paid 91 → **103** (= all Elevate-paid), sign-ups 550 → 562,
  leads 549 → 561, applications 26 → 38; **0** existing students change key or day; ~161 ms (was ~151 ms).
- Pre-check run on production (all `ok`, info: 103 Elevate-paid, 91 on the pages, 12 join). Post-check run on staging after
  0211 (all `ok`, same fingerprint).

## 3. Steps

1. [ ] **Pull request to `main`.** Fetch `main` first; if it moved, merge `origin/main` into this branch. CI (Build) must be
       green (if Build fails with `next/font … Cannot read properties of null`, re-run it: the known font-download flake).
       Do not merge yet.
2. [ ] **Pre-check on production** (read only): run `scripts/release/sc-partner-paid-pre.sql`. Every row `ok = true`.
       Any `false` → stop. Save the `fingerprint:` value (expected `8 fns · 8cf2620a5b40`).
3. [ ] ⚠️ **Apply 0211 to production.** Use the file exactly as it is in the repo, as a supervised apply with the migration
       name `0211_growth_sc_partner_paid`. Do **not** use `supabase db push`.
4. [ ] **Post-check on production** (read only): run `scripts/release/sc-partner-paid-post.sql`. Every row `ok = true`
       (expected `result: … 103 of 103`). The fingerprint equals step 2. Any `false` → roll back (section 5).
5. [ ] ⚠️ **Merge the pull request** (squash). This deploys the Listing-card change to production (Vercel).
6. [ ] **Smoke test as an admin** after the deploy is Ready:
       - Growth → School Connect Performance: Payments All Time **103**.
       - Growth → School Connect Listing: Payments card **103**; Sign-ups / Leads / Applications equal Performance All Time.
       - Growth → Season Dashboard: School Connect paid **103** (unchanged).
       - Elevate portal → Home → All time: Paid forms **103**.

## 4. Stop conditions

Stop and ask the owner when: a pre-check or post-check row is `false`; the migration gives an error; the fingerprint changed;
the Build is red after one re-run; `main` moved and the merge is not clean.

## 5. Rollback

- **Database:** run `supabase/rollback/0211_growth_sc_partner_paid_down.sql` (safe to run twice), then
  `delete from supabase_migrations.schema_migrations where name = '0211_growth_sc_partner_paid';`
  The pages show 91 paid again. Nothing else changes. Check: `growth__sc_signups` md5 = `0ec44e7766e6678904cb4c527ad11d9f`.
- **App code:** revert the squash commit on `main` (the Listing cards add rows up again).

## 6. Known side effects (accepted)

- The 12 students now also count as School Connect **sign-ups / leads / applications** on the School Connect pages (a paid
  student is part of the funnel). The Season Dashboard School Connect **leads** stay 549, because the Season Dashboard counts
  leads by lead source. Paid matches everywhere (103). Making leads match is a separate definition decision.
- Listing "Touchpoints" card = distinct UTM links (as on Performance), not the number of rows. The "N rows" header is unchanged.
- A student with two different School Connect keys (0 today) is counted under the Elevate key.
