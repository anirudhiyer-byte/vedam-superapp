/**
 * The application form (vsat-form-fill.tsx) highlights the questions the server says are missing
 * (vsat_form_save_category → MISSING_REQUIRED, `fields`) or that fail the email / phone check.
 * The applicant is then taken to the FIRST of them, in the order the form shows its questions
 * (the section's own questions, then each sub-section's), whatever order `missing` came in.
 */
/**
 * Has this applicant submitted the application form? Same rule as the dashboard's `formDone`:
 * `form_status` 'completed', or the form's own `form_data._meta.submitted` flag.
 * The launch route refuses the main VSAT (FORM_INCOMPLETE) to a student without it.
 */
export function formSubmitted(app: { form_status?: string | null; form_data?: unknown }): boolean {
  if (app.form_status === "completed") return true;
  const meta = (app.form_data as { _meta?: { submitted?: unknown } } | null | undefined)?._meta;
  return meta?.submitted === true;
}

export function firstMissingKey(orderedKeys: readonly string[], missing: readonly string[]): string | null {
  if (missing.length === 0) return null;
  const want = new Set(missing);
  return orderedKeys.find((k) => want.has(k)) ?? null;
}
