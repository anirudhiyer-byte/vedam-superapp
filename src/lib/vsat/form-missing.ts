/**
 * The application form (vsat-form-fill.tsx) highlights the questions the server says are missing
 * (vsat_form_save_category → MISSING_REQUIRED, `fields`) or that fail the email / phone check.
 * The applicant is then taken to the FIRST of them, in the order the form shows its questions
 * (the section's own questions, then each sub-section's), whatever order `missing` came in.
 */
/**
 * Has this applicant submitted the application form? Same rule as the dashboard's `formDone`:
 * `form_status` 'completed', or the form's own `_meta.submitted` flag (`form_submitted` = form_data->_meta->>submitted).
 * The launch route refuses the main VSAT (FORM_INCOMPLETE) to a student without it.
 */
export function formSubmitted(app: { form_status?: string | null; form_submitted?: string | boolean | null }): boolean {
  return app.form_status === "completed" || app.form_submitted === true || app.form_submitted === "true";
}

export function firstMissingKey(orderedKeys: readonly string[], missing: readonly string[]): string | null {
  if (missing.length === 0) return null;
  const want = new Set(missing);
  return orderedKeys.find((k) => want.has(k)) ?? null;
}
