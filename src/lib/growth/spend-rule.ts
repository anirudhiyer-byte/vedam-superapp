/**
 * The one spend rule for the Growth screens (docs/metrics/spend-rules.md, rules S2 and S3). Pure, no network.
 *
 * A row's cost counts as spend only when:
 *   • it has a Live Date, and that date is today (IST) or earlier, and
 *   • for an influencer post, its live_status is exactly "Live" (a Planned post never counts, on any screen).
 * Ads and Vedantu rows keep their own status logic: their status does not change whether they count.
 *
 * The database follows the same rule for the Season Dashboard: growth__season_spend (0257: influencers only when
 * live_status = 'Live') called by growth_season_spend (0256: the window stops at today in Asia/Kolkata).
 * Views, leads, payments and enrolments are never gated by this rule.
 */

export type SpendKind = "ads" | "influencers" | "vedantu";
export type SpendRow = { live_date: string | null; status?: string; kind: SpendKind };

const YMD = /^\d{4}-\d{2}-\d{2}$/;

/** Today's date in India (Asia/Kolkata) as YYYY-MM-DD, the same day the database uses for "today". */
export function todayIst(now: Date = new Date()): string {
  return now.toLocaleDateString("en-CA", { timeZone: "Asia/Kolkata" });
}

/** true when this row's cost is money already spent (see the rule above). */
export function countsAsSpend(row: SpendRow, today: string): boolean {
  const d = typeof row.live_date === "string" ? row.live_date.slice(0, 10) : "";
  if (!YMD.test(d) || !YMD.test(today)) return false; // no Live Date (or a bad one) → not spent yet
  if (d > today) return false;                         // dated after today → not spent yet
  if (row.kind === "influencers") return row.status === "Live";
  return true;
}

/** "17 Dec 2026" for a YYYY-MM-DD date (the "Spend counted till …" note). Anything else is returned as it came. */
export function fmtDayMonYear(ymd: string): string {
  if (!YMD.test(ymd)) return ymd;
  const [y, m, d] = ymd.split("-").map(Number);
  const mon = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][m - 1];
  return mon ? `${d} ${mon} ${y}` : ymd;
}

export type SpendNotes = { tillToday: string | null; consultants: string | null };

/**
 * The extra lines under the Season Dashboard's Total Spend card.
 *   • "Spend counted till <D Mon YYYY>" when the window's To is after today (date mode or campaign mode);
 *   • "Includes ₹<X> consultant spend with no date (counts in every period)" when consultants > 0.
 * `to` is the window's To from the growth_season_spend answer; `fmtInr` formats the rupee amount.
 */
export function seasonSpendNotes(a: { to: string | null | undefined; today: string; consultants: number | null | undefined },
  fmtInr: (v: number) => string): SpendNotes {
  const to = typeof a.to === "string" ? a.to.slice(0, 10) : "";
  const tillToday = YMD.test(to) && YMD.test(a.today) && to > a.today ? `Spend counted till ${fmtDayMonYear(a.today)}` : null;
  const c = Number(a.consultants);
  const consultants = Number.isFinite(c) && c > 0 ? `Includes ${fmtInr(c)} consultant spend with no date (counts in every period)` : null;
  return { tillToday, consultants };
}

/** The (i) note next to the Spend KPI on Ads / Influencer Performance and Vedantu Performance. */
export const PERF_SPEND_INFO = "Cost of the rows in this list (influencer posts only when Live), counted till today.";

/** The (i) note for each screen's spend figure, so each page says only what applies to it (docs/metrics/spend-rules.md). */
export const SPEND_INFO = {
  ads: "Cost of the ads in this list, counted till today.",
  influencers: PERF_SPEND_INFO,
  vedantu: "Spend of the videos in this list (Video Spend + CPA × Payments), counted till today.",
  influencerListing: "Total of the Live posts in this list dated today or earlier. Planned posts are not counted.",
} as const;
