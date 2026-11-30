/**
 * What a student sees in the "Mock test" result card (VSAT dashboard).
 *
 * Wheebox sends a PERCENTAGE of marks (11 / 200 → 5.5), but the stored mock_result names it
 * "Percentile" (studentMockResult, lib/wheebox/exam.ts) — it is not a percentile against other
 * students. Results are stored with that key, so the label is fixed here, at display time: every
 * stored result, old or new, shows the right label without touching the database.
 *
 * Keys starting with "_" (e.g. "_attempts", questions attempted per section) are internal: they
 * feed mockSummary() and are never listed as rows.
 */

/** The label students see for that value. Set to null to hide it from students. */
export const MOCK_PERCENT_LABEL: string | null = "Percentage";

const PERCENT_KEYS = new Set(["Percentile", "Percentage"]);

const toNum = (v: unknown): number | null => {
  const n = typeof v === "number" ? v : typeof v === "string" && v.trim() !== "" ? Number(v) : NaN;
  return Number.isFinite(n) ? n : null;
};

/** "5.5" / 5.5 → "5.5%"; anything else unchanged. */
function asPercent(v: unknown): unknown {
  const n = toNum(v);
  return n !== null ? `${n}%` : v;
}

/** The [label, value] rows to show for a stored mock_result, in stored order. */
export function mockResultForStudent(result: Record<string, unknown> | null | undefined, label: string | null = MOCK_PERCENT_LABEL): [string, unknown][] {
  if (!result) return [];
  const rows: [string, unknown][] = [];
  let percentShown = false;
  for (const [k, v] of Object.entries(result)) {
    if (k.startsWith("_")) continue;
    if (PERCENT_KEYS.has(k)) {
      if (label && !percentShown) { rows.push([label, asPercent(v)]); percentShown = true; }
      continue;
    }
    rows.push([k, v]);
  }
  return rows;
}

/** "11 / 200" → {got: 11, of: 200}; 11 → {got: 11, of: null}; anything else → null. */
function fraction(v: unknown): { got: number; of: number | null } | null {
  if (typeof v === "string" && v.includes("/")) {
    const [a, b] = v.split("/");
    const got = toNum(a.trim()), of = toNum(b.trim());
    return got !== null ? { got, of } : null;
  }
  const got = toNum(v);
  return got !== null ? { got, of: null } : null;
}

export type MockSection = { name: string; mark: number | null; raw: unknown; attempted: boolean | null };
export type MockSummary = {
  score: { got: number; of: number | null } | null;
  /** Wheebox's percentage; null when absent or when MOCK_PERCENT_LABEL hides it. */
  percent: number | null;
  questions: { got: number; of: number } | null;
  sections: MockSection[];
  /** Sections the student attempted, counted only when Wheebox sent per-section counts (newer results). */
  sectionsAttempted: number | null;
  strongest: { name: string; mark: number } | null;
  focus: { name: string; mark: number } | null;
};

/** Structured view of a stored mock_result for the dashboard's mock card. */
export function mockSummary(result: Record<string, unknown> | null | undefined, label: string | null = MOCK_PERCENT_LABEL): MockSummary {
  const r = result ?? {};
  const score = fraction(r["Score"]);
  const pctRaw = r["Percentile"] ?? r["Percentage"];
  const percent = label ? toNum(typeof pctRaw === "string" ? pctRaw.replace("%", "") : pctRaw) : null;
  const q = fraction(r["Questions attempted"]);
  const questions = q && q.of !== null ? { got: q.got, of: q.of } : null;

  const secObj = r["Sections"] && typeof r["Sections"] === "object" && !Array.isArray(r["Sections"]) ? (r["Sections"] as Record<string, unknown>) : {};
  const att = r["_attempts"] && typeof r["_attempts"] === "object" && !Array.isArray(r["_attempts"]) ? (r["_attempts"] as Record<string, unknown>) : null;
  const sections: MockSection[] = Object.entries(secObj).map(([name, raw]) => {
    const a = att ? toNum(att[name]) : null;
    return { name, mark: toNum(raw), raw, attempted: att ? (a !== null ? a > 0 : null) : null };
  });
  const attemptData = !!att && sections.some((s) => s.attempted !== null);
  const sectionsAttempted = attemptData ? sections.filter((s) => s.attempted === true).length : null;

  // Strongest / focus come from attempted sections; without per-section counts, a non-zero mark is
  // the only sure sign of an attempt (negative marking makes any answered section non-zero or ±).
  const cands = sections
    .filter((s) => s.mark !== null && (attemptData ? s.attempted === true : s.mark !== 0))
    .map((s) => ({ name: s.name, mark: s.mark as number }))
    .sort((x, y) => y.mark - x.mark);
  const strongest = cands.length && cands[0].mark > 0 ? cands[0] : null;
  const last = cands.length ? cands[cands.length - 1] : null;
  const focus = last && last !== strongest && (strongest === null || last.mark < strongest.mark) ? last : null;

  return { score, percent, questions, sections, sectionsAttempted, strongest, focus };
}

/** "6.0" → "6", "-2.0" → "−2" (true minus), "4.5" → "4.5"; anything non-numeric unchanged. */
export function formatMark(v: unknown): string {
  const n = toNum(v);
  if (n === null) return String(v ?? "—");
  const t = Number.isInteger(n) ? String(Math.abs(n)) : String(Math.abs(Math.round(n * 100) / 100));
  return n < 0 ? `−${t}` : t;
}
