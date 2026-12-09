# Release runbook — Season Dashboard: new "Offline" category, education-fair payment is Offline (0213)

**Status:** READY (on `staging`: PR #393 merged). Not on production yet.
**Owner sign-off is required before every step marked ⚠️.**
**Golden rule:** staging → test → production. Database only: there is no app code in this release.

## 1. What this release contains

| Part | Files |
| --- | --- |
| Database | 1 migration: `supabase/migrations/0213_growth_season_offline.sql` (rollback: `supabase/rollback/0213_growth_season_offline_down.sql`) |
| Tests | `supabase/tests/growth_season_offline.test.sql` (new, staging only); `supabase/tests/growth_season_partner_paid.test.sql` (one expected md5 updated, owner approved) |
| Checks | `scripts/release/season-offline-pre.sql`, `scripts/release/season-offline-post.sql` (read only) |

Why (production, 9 Dec 2026): Elevate shows School Connect paid **103** and keeps the education-fair paid form in its own
section (1, Prayagraj fair). The Season Dashboard showed School Connect paid **104**, because 0201 reads every Elevate
payment as School Connect. Decision (Ranita Ma'am, 9 Dec): education fair is not School Connect; it goes into a new, larger
category **"Offline"**. Scope: Season Dashboard only, education fair only.

- **0213** adds one private helper, `growth__season_src` (immutable, no browser role can call it): `schoolconnect` →
  `school connect` (0207, unchanged), `education_fair` → `offline` (exact match after lower-case and trim).
- It is used in the same three places as 0207: `growth_season_sources` (Leads donut), `growth__season_rows`
  (`campaign_source` of the lists; the donut's click filter uses it) and `growth_season_source_paid` (Paid donut).
- An Elevate payment stays School Connect (0201) unless that student's Elevate push (the prepaid push first, then the
  latest) came from an education fair: then it is Offline.
- The screen label comes from the existing `sourceLabel()`: `offline` → "Offline". No app code change.
- **Not changed:** who is counted (`growth__season_ids`), the three cards, `growth_season_counts` / `growth_season_drill`,
  the School Connect module (0211), Insights, the Elevate intake, any table or data. Signatures and grants are the same.

**Not in this release:** anything else on `staging` only. This branch was cut from `main` at `a3f1340` (after #392, which
released 0212 — a different change, `vsat_student_exam_detail`). 0213 needs none of the staging-only work.

## 2. What was checked before writing this (9 Dec 2026)

- Before 0213, staging and production had the same three functions (md5 `28d8aa28…`, `666c46fc…`, `a6697e67…`, the 0207
  versions). The rollback file is those bodies verbatim plus `drop function growth__season_src`.
- **Rollback proof on staging:** down → the three functions matched the 0207 md5s, ACLs equal, helper gone → up → md5s and
  ACLs equal the snapshot. Applied text = file text (prosrc md5 `2c230aa6…` sources, `f45d9e2d…` rows, `420126f1…` paid,
  `ab22a1d3…` helper).
- **Staging tests after 0213:** `growth_season_offline` 18/18; `growth_season_partner_paid` (0201) 22/22;
  `growth_season_sc_spelling` (0207) 29/29; 0199 31/31; 0196 24/24; `growth_season` 69/69.
- **Staging screen (Preview of `staging` after #393):** Season Dashboard loads; donut slice and its list match (School
  Connect 1 = 1 row, Paid YouTube 5 = 5 rows). Staging has no education-fair data, so "Offline" itself could not be seen
  there; it will be checked in the smoke test (step 5).
- **Checks on staging:** post-check all `ok`; pre-check `ok` except the rows that need 0213 to be absent (expected, 0213 is
  on staging). Fingerprint on staging `9 fns · 823b3b3076ae` in both.
- Production, from the 9 Dec read-only checks: Season Dashboard School Connect paid 104, Elevate School Connect paid 103
  plus 1 education-fair paid form. The pre-check below was **not** run on production yet (step 2 does that).

## 3. Steps

1. [ ] **Pull request to `main`.** Fetch `main` first; if it moved, merge `origin/main` into this branch. CI (Build) must be
       green (if Build fails with `next/font … Cannot read properties of null`, re-run it: the known font-download flake).
       Do not merge yet.
2. [ ] **Pre-check on production** (read only): run `scripts/release/season-offline-pre.sql`. Every row `ok = true`.
       Any `false` → stop. Save the `fingerprint:` value. Expected info: "pushed from an education fair" **1** (Elevate-paid
       about 104 = 103 School Connect + 1 fair, as Elevate shows them).
3. [ ] ⚠️ **Apply 0213 to production.** Use the file exactly as it is in the repo, as a supervised apply with the migration
       name `0213_growth_season_offline`. Do **not** use `supabase db push`.
4. [ ] **Post-check on production** (read only): run `scripts/release/season-offline-post.sql`. Every row `ok = true`.
       The fingerprint equals step 2. Expected info: Paid list School Connect **103**, Offline **1**. Any `false` → roll
       back (section 5).
5. [ ] **Smoke test as an admin** (no deploy is needed; the change is live once step 3 is done):
       - Growth → Season Dashboard → All time: Paid chart shows **School Connect 103** and **Offline 1**.
       - Click **Offline** on the Paid chart: the list shows 1 row. Click **School Connect**: 103 rows.
       - Leads donut: an **Offline** slice for education-fair leads; clicking it opens the same number of rows.
       - Growth → School Connect Performance / Listing: Payments **103** (unchanged).
       - Elevate portal → Home → All time: School Connect paid forms **103** (unchanged).
6. [ ] ⚠️ **Merge the pull request** (squash), so `main` has the migration file. This deploys nothing that changes the app.

## 4. Stop conditions

Stop and ask the owner when: a pre-check or post-check row is `false`; the migration gives an error; the fingerprint changed;
the numbers in step 4 or 5 are not 103 / 1; the Build is red after one re-run; `main` moved and the merge is not clean.

## 5. Rollback

- **Database:** run `supabase/rollback/0213_growth_season_offline_down.sql` (safe to run twice), then
  `delete from supabase_migrations.schema_migrations where name = '0213_growth_season_offline';`
  The Season Dashboard shows School Connect paid 104 again and no Offline. Nothing else changes. Check:
  `growth_season_sources` md5 = `28d8aa28724162acffbe0bde247b3ee7`, and `growth__season_src` does not exist.
- **App code:** none.

## 6. Known side effects (accepted)

- Any lead whose own `utm_source` is `education_fair` now shows as **Offline** in the Leads donut and lists (not only the
  paid student). This includes one test-like lead from the `karan-mehta` entries; cleaning it is a separate decision.
- A student who paid themselves but whose application source is `education_fair` is Offline on the Paid chart (same rule).
- More offline sources (for example other fairs) need one line each in `growth__season_src`, in a new migration.
