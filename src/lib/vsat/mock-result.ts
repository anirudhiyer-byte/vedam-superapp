/**
 * What a student sees in the "Mock test" result card (VSAT dashboard).
 *
 * Wheebox sends a PERCENTAGE of marks (11 / 200 → 5.5), but the stored mock_result names it
 * "Percentile" (studentMockResult, lib/wheebox/exam.ts) — it is not a percentile against other
 * students. Results are stored with that key, so the label is fixed here, at display time: every
 * stored result, old or new, shows the right label without touching the database.
 */

/** The label students see for that value. Set to null to hide it from students. */
export const MOCK_PERCENT_LABEL: string | null = "Percentage";

const PERCENT_KEYS = new Set(["Percentile", "Percentage"]);

/** "5.5" / 5.5 → "5.5%"; anything else unchanged. */
function asPercent(v: unknown): unknown {
  const n = typeof v === "number" ? v : typeof v === "string" && v.trim() !== "" ? Number(v) : NaN;
  return Number.isFinite(n) ? `${n}%` : v;
}

/** The [label, value] rows to show for a stored mock_result, in stored order. */
export function mockResultForStudent(result: Record<string, unknown> | null | undefined, label: string | null = MOCK_PERCENT_LABEL): [string, unknown][] {
  if (!result) return [];
  const rows: [string, unknown][] = [];
  let percentShown = false;
  for (const [k, v] of Object.entries(result)) {
    if (PERCENT_KEYS.has(k)) {
      if (label && !percentShown) { rows.push([label, asPercent(v)]); percentShown = true; }
      continue;
    }
    rows.push([k, v]);
  }
  return rows;
}
