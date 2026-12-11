/**
 * The counsellor's saved answers, shown in the student drawer once the counselling is saved (owner, 11 Dec 2026).
 * Production before Release A had no place for them; Release A's drawer shows the same two lines.
 * The values come from vsat_student (counselling_assignments row), which the drawer already receives.
 */
import { FEEDBACK_LABEL, FEEDBACK_TITLE, type CounsellorFeedback } from "./counselling-form";

export const REMARKS_TITLE = "Counsellor remarks";

const text = (v: unknown): string => (typeof v === "string" && v.trim() ? v.trim() : "—");

/** [label, value] rows for "Likeliness to pay" and "Counsellor remarks"; "—" when not given. */
export function savedCounsellingAnswers(c: Record<string, unknown>): [string, string][] {
  const fb = typeof c.counsellor_feedback === "string" && c.counsellor_feedback in FEEDBACK_LABEL
    ? FEEDBACK_LABEL[c.counsellor_feedback as CounsellorFeedback] : text(c.counsellor_feedback);
  return [[FEEDBACK_TITLE, fb], [REMARKS_TITLE, text(c.counsellor_remarks)]];
}
