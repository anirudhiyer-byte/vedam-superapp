/**
 * Counsellor form: "Likeliness to pay" (owner, 11 Dec 2026; migration 0227), production before Release A.
 *
 *   Likeliness to pay   High / Medium / Low, required. Stored as likely / may_or_may_not / unlikely in
 *                       counselling_assignments.counsellor_feedback (the same values Release A's 0184 uses).
 *
 * Release A brings staging's full version of this file (the whole Phase 4 counsellor form); these exports are the same there.
 * The database checks the answer again (vsat_submit_counselling, 0227); this only shapes the form and its message.
 */

export const COUNSELLOR_FEEDBACK = ["likely", "may_or_may_not", "unlikely"] as const;
export type CounsellorFeedback = (typeof COUNSELLOR_FEEDBACK)[number];
/** Dec 2026: the question is "Likeliness to pay" with High / Medium / Low; the stored values stay as they were. */
export const FEEDBACK_TITLE = "Likeliness to pay";
export const FEEDBACK_LABEL: Record<CounsellorFeedback, string> = {
  likely: "High", may_or_may_not: "Medium", unlikely: "Low",
};

/** "Likeliness to pay" is required on the counsellor's form (Dec 2026). Null when answered. */
export function feedbackMissing(feedback: string): string | null {
  return feedback.trim() ? null : "Pick the likeliness to pay (High, Medium or Low).";
}
