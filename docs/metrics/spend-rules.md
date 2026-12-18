# Spend rules (Growth)

The single reference for how every Growth screen counts **spend**. Approved by Ma'am, 17 Dec 2026. Any new screen that
shows spend must follow these rules and reuse the code listed here; do not write a new rule in a component.

"Today" is always the date in India (`Asia/Kolkata`): `(now() at time zone 'Asia/Kolkata')::date` in SQL,
`todayIst()` in `src/lib/growth/spend-rule.ts` in the app.

## S1 · Season Dashboard spend

Spend = money spent between From and To, counted only up to today (IST). A campaign only sets the dates (its
`campaign_start` / `campaign_end`); rows are not picked by their campaign tag.

| Part | Where |
|---|---|
| Window from the request (dates or a campaign) | `growth__season_window(p)` (0120) |
| Stop at today; a window that starts after today gives 0 with the same keys | `growth_season_spend(p)` (0256) |
| Ads, Influencers (S2), Vedantu, Telegram, Consultants for the window | `growth__season_spend(from, to)` (0225, influencers changed by 0257) |
| School Connect / Education Fair entries, split by day | `growth__offline_spend(from, to)` (0255) |
| Card notes ("Live posts only", "Spend counted till …", consultant spend with no date) | `seasonSpendNotes()` in `src/lib/growth/spend-rule.ts`, shown by `season-panel.tsx` |

Channel by channel (0225 + 0256 + 0257):

| Channel | Counts when | Amount |
|---|---|---|
| Ads | not in the Trash, `live_date` in the window (any status: Enabled or Paused) | `spend` |
| Influencers | not in the Trash, `live_date` in the window **and `live_status = 'Live'`** (S2) | `cost` |
| Vedantu | not in the Trash, `live_date` in the window | `video_spend + cpa × payments (all time)` |
| Telegram | not in the Trash; leads / payments whose own date is in the window | `cpl × leads + cpa × payments` |
| Consultants | not in the Trash; **no date**, so the full amount counts in every period (the card says so) | `enrollment_spend + slab_spend` |
| School Connect / Education Fair | live entries, by the days they share with the window | `amount × days inside ÷ days of the entry` |

## S2 · Influencer posts

An influencer post counts as spend **only when `live_status = 'Live'`** and its `live_date` is on or before today.
Planned posts never count, on any screen. Ads, Vedantu, Telegram and Consultants keep their own status logic.

| Screen | Where |
|---|---|
| Season Dashboard | `growth__season_spend` (0257) |
| Ads / Influencer Performance, compare charts, "Budget used" | `totals()` in `src/lib/growth/marketing.ts` → `countsAsSpend()` |
| Influencer Listing, "Total spend" card | `inflCards()` in `src/lib/growth/marketing.ts` → `countsAsSpend()` |

## S3 · Performance spend

Performance spend = the cost of the rows shown, where a row's cost counts only if S2 allows it and its `live_date` is
set and on or before today (IST). Every row still shows; views, leads, payments and enrolments are not changed.

| Screen | Where |
|---|---|
| Ads / Influencer Performance (headline, By campaign / By platform, compare sides, "Budget used") | `totals()` → `countsAsSpend()` |
| `compare-charts.tsx` (Efficiency compare) | the `Metrics` from `totals()` |
| Vedantu Performance, "Total spend" card (and CPL / CPP built on it) | `perfKpis()` in `src/lib/growth/vedantu-perf.ts` → `countsAsSpend()` |

The rule itself, in one place: `countsAsSpend(row, todayIst)` in `src/lib/growth/spend-rule.ts`:

1. no Live Date (or not `YYYY-MM-DD`) → not spend;
2. Live Date after today → not spend;
3. influencer post → spend only when its status is exactly `Live`;
4. ads, vedantu → spend.

The SQL side (`growth__season_spend` + `growth_season_spend`) applies the same three checks; the tests
`supabase/tests/growth_season_spend_live_posts_only.test.sql` and `src/lib/growth/spend-rule.test.ts` use the same
day / status cases so the two stay in step.

## What each screen says next to its spend figure

A small (i) (`SpendInfo` in `src/components/admin/marketing/shared.tsx`: hover shows it, a click / tap / Enter opens it,
so it also works on phones). The texts live in `SPEND_INFO` in `src/lib/growth/spend-rule.ts`:

| Screen | Text |
|---|---|
| Ad Performance, Total spend | Cost of the ads in this list, counted till today. |
| Influencer Performance, Total cost | Cost of the rows in this list (influencer posts only when Live), counted till today. |
| Vedantu Performance, Total spend | Spend of the videos in this list (Video Spend + CPA × Payments), counted till today. |
| Influencer Listing, Total spend | Total of the Live posts in this list dated today or earlier. Planned posts are not counted. |

The Season Dashboard card says it in lines under the amount instead (`seasonSpendNotes()`, S1).

## Not covered by these rules (left as they are, on purpose)

- A single row's own cost shown in a table, and per-row numbers built from it (each row's CPL / CPP / L2P, "Lowest CPP",
  "Highest L2P", "Best view → lead", the post scatter): a row always shows its own cost.
- Ads Listing "Total spend" (`adCards()`), Vedantu Listing cards (`kpis()` in `vedantu.ts`), Telegram and Consultant
  listings: their own channel rules, not changed by S2 / S3.
- Ad / Influencer Performance pick rows by `growth_perf` (0113): in a date range, a row that went live before From still
  shows if it had a lead, payment or enrolment in the range. Its cost then counts in that screen's total (S3 counts the
  rows shown) but not in the Season Dashboard (S1 counts by Live Date in the window). This difference is known.
