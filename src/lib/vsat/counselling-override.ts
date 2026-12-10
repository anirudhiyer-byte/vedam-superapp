/**
 * Counsellor's final scholarship % (0215; production's Counselling panel until Release A brings sir's ±5 rule).
 * The counsellor may give another whole-number % from 0 to 100. A reason (3–500 characters) is required when it differs
 * from the system's %. Left empty, the system's % is saved, as before. The database checks the same again
 * (vsat_submit_counselling); this file only builds the request fields and the messages.
 */

export const OVERRIDE_LABEL = "Scholarship to give (%)";
export const OVERRIDE_REASON_LABEL = "Why is it different from the system's %? (required)";
export const OVERRIDE_REASON_MIN = 3;
export const OVERRIDE_REASON_MAX = 500;
export const OVERRIDE_NUMBER_ERROR = `${OVERRIDE_LABEL}: a whole number from 0 to 100.`;
export const OVERRIDE_REASON_ERROR = `Write why the scholarship differs from the system's % (at least ${OVERRIDE_REASON_MIN} characters).`;
export const OVERRIDE_REASON_LONG_ERROR = `The reason is too long (${OVERRIDE_REASON_MAX} characters max).`;

/** The typed % as a number, or null when empty or not a whole number from 0 to 100. */
export function parseGivenPct(given: string): number | null {
  const g = given.trim();
  if (!/^\d{1,3}$/.test(g)) return null;
  const n = Number(g);
  return n <= 100 ? n : null;
}

/** Show the reason box: a valid % that differs from the system's. */
export function overrideDiffers(systemPct: number | null, given: string): boolean {
  const n = parseGivenPct(given);
  return n !== null && n !== systemPct;
}

export type OverrideFields = { actual_pct?: number; actual_reason?: string };

/** The extra request fields for vsat_submit_counselling, or the message to show. */
export function overrideFields(systemPct: number | null, given: string, reason: string):
  { ok: true; fields: OverrideFields } | { ok: false; error: string } {
  if (!given.trim()) return { ok: true, fields: {} };
  const n = parseGivenPct(given);
  if (n === null) return { ok: false, error: OVERRIDE_NUMBER_ERROR };
  if (n === systemPct) return { ok: true, fields: { actual_pct: n } };
  const r = reason.trim();
  if (r.length < OVERRIDE_REASON_MIN) return { ok: false, error: OVERRIDE_REASON_ERROR };
  if (r.length > OVERRIDE_REASON_MAX) return { ok: false, error: OVERRIDE_REASON_LONG_ERROR };
  return { ok: true, fields: { actual_pct: n, actual_reason: r } };
}

/** The message after saving. */
export function savedText(d: { actual_pct: number; calculated_pct: number | null; overridden?: boolean }): string {
  const sys = d.overridden && d.calculated_pct !== null ? ` (system ${d.calculated_pct}%)` : "";
  return `Saved ✓ Scholarship ${d.actual_pct}%${sys} → Counselled ✓`;
}
