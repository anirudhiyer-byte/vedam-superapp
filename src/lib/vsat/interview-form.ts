// Interview form helpers shared by the admin drawer.
// Production hotfix: only the read-only answers list. Release A brings the full staging version of this file,
// which contains the same INTERVIEW_ANSWER_FIELDS / interviewAnswerItems.

/**
 * The other answers of a submitted interview, in the form's order, for the student drawer.
 * Short labels (the form's own titles are full questions). Each value comes straight from the
 * saved interview row: a yes / no shows as Yes / No, an empty or N/A answer as "—", a number as saved.
 */
export const INTERVIEW_ANSWER_FIELDS = [
  ["coding_talent", "Possible coding talent"],
  ["cert_asked", "National-level certificate asked for"],
  ["drop_year", "Drop year"],
  ["previous_jee", "Previous JEE (if drop year)"],
  ["jee_pct", "JEE percentile"],
  ["jee_maths_pct", "JEE Maths percentile"],
  ["expected_jee_pct", "Expected JEE percentile"],
  ["other_exams", "Other exams"],
  ["class12_pct", "Class 12 %"],
  ["class11_pct", "Class 11 %"],
  ["class10_pct", "Class 10 %"],
  ["financial_reason", "Why (financial capability)"],
] as const;

function answerText(v: unknown): string {
  if (v === true) return "Yes";
  if (v === false) return "No";
  if (typeof v === "number") return Number.isFinite(v) ? String(v) : "—";
  if (typeof v === "string") return v.trim() || "—";
  return "—";
}

/** [label, value] pairs for every answer in INTERVIEW_ANSWER_FIELDS (always all of them, in order). */
export function interviewAnswerItems(iv: Record<string, unknown>): [string, string][] {
  return INTERVIEW_ANSWER_FIELDS.map(([key, label]) => [label, answerText(iv[key])]);
}
