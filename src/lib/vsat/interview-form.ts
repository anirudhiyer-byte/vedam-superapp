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

/**
 * 0210: the student's campus is required before the interview is submitted (owner's decision, 9 Dec 2026). A student
 * with no campus (empty or "No preference") gets one more question: the interviewer asks and picks Pune or Gurugram.
 * The form saves it with vsat_set_student_campus, then submits; the database refuses the submit without a campus.
 */
export type InterviewCampus = "pune" | "gurugram";
export const CAMPUS_QUESTION_TITLE = "Which campus will the student join?";
export const CAMPUS_QUESTION_HELP = "The student hasn't picked a campus yet. Ask them during the interview. It is saved on the student's profile.";
export const CAMPUS_OPTIONS: { value: InterviewCampus; label: string }[] = [
  { value: "pune", label: "Pune (Ajeenkya DY Patil University)" },
  { value: "gurugram", label: "Gurugram (Sushant University)" },
];
export const CAMPUS_MISSING_ERROR = "Campus: pick Pune or Gurugram";

/**
 * JEE results the scholarship formula reads (0215). 0 is not a JEE result: for a student who has not taken JEE the field
 * stays empty (the database also reads a 0 as "not taken").
 */
export const JEE_RESULT_KEYS: readonly string[] = ["jee_pct", "jee_maths_pct"];
export const JEE_ZERO_ERROR = "JEE percentile: 0 is not a JEE result. Leave it empty if the student has not taken JEE.";
export function isJeeZero(key: string, n: number): boolean {
  return n === 0 && JEE_RESULT_KEYS.includes(key);
}

/** The database's rule (vsat__campus_key): the text contains "pune" or "gurugram", in any case. Anything else = no campus. */
export function interviewCampusKey(v: string | null | undefined): InterviewCampus | null {
  const s = String(v ?? "").toLowerCase();
  if (s.includes("pune")) return "pune";
  if (s.includes("gurugram")) return "gurugram";
  return null;
}
