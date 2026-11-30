/**
 * The applicant's own application_manager row, minus what a student must never receive.
 *
 * Raw VSAT / exam marks are admin-only: the student only ever sees a VPS score (+ the Cleared /
 * Not-Cleared verdict) and their mock result (migration 0040). Interview panel scores and staff
 * remarks are admin-only as well (the student sees only Selected / Not selected). Every place that sends the row to the
 * browser — the /api/vsat/me response AND the dashboard page's server-rendered props — must pass it
 * through here, or the marks are readable in the page source / network response.
 */
export const SCORE_PRIVATE = [
  "exam_overall", "exam_sections", "exam_obtained_marks", "exam_max_marks", "exam_percentile",
  "vsat_score_lr_1", "vsat_score_maths_1", "vsat_score_cs_1", "vsat_total_1", "vsat_percentile_1",
  "vsat_score_lr_2", "vsat_score_maths_2", "vsat_score_cs_2", "vsat_total_2", "vsat_percentile_2",
  // interview panel scores and staff notes — admin-only too; the student sees only Selected / Not selected
  "interview_weighted_avg_1", "interview_weighted_avg_2", "remarks", "engagement_remark",
] as const;

export function studentSafeApp<T extends Record<string, unknown>>(app: T | null | undefined): T | null {
  if (!app) return null;
  const out: Record<string, unknown> = { ...app };
  for (const k of SCORE_PRIVATE) delete out[k];
  return out as T;
}
