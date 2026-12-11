// Pure helpers for the Season Dashboard's VSAT funnel. No UI and no network, so they can be unit-tested.
// The counts come from growth_season_funnel (migration 0229): the database checks the admin. Leads and Paid are the
// two cards; every later step follows the same paid students (each counted once). Nothing is stored.

/** The ten steps, in the order the database returns them and the chart draws them. */
export const FUNNEL_STEPS = [
  { key: "leads", label: "Leads", hint: "Registered in this window (the Total Leads card)." },
  { key: "paid", label: "Paid Applications for VSAT", hint: "Paid the VSAT fee in this window (the Paid Applications card). Every step below follows these students." },
  { key: "slot", label: "VSAT Slot selected", hint: "Picked a VSAT exam date." },
  { key: "attempted", label: "VSAT - Attempted by students", hint: "Took the VSAT exam." },
  { key: "pi_selected", label: "Selected for PI", hint: "Cleared the VSAT and moved on to the personal interview (or further)." },
  { key: "pi_appeared", label: "Appeared for PI", hint: "Joined the personal interview (or got further). Absent and not appeared are not counted." },
  { key: "couns_selected", label: "Selected for Counselling", hint: "Cleared the personal interview (or got further)." },
  { key: "couns_appeared", label: "Appeared for Counselling", hint: "Joined the counselling session (or got further)." },
  { key: "seat_blocked", label: "Total Seat Blocked", hint: "Enrollment approved (enrolled)." },
  { key: "seat_blocked_after_refund", label: "Total Seat Blocked after Refund", hint: "Refund data is not recorded in the system yet." },
] as const satisfies readonly { key: string; label: string; hint: string }[];
export type StepKey = (typeof FUNNEL_STEPS)[number]["key"];

/** A step with its count; null = not available (only the refund step today). */
export type FunnelStep = { key: StepKey; label: string; hint: string; n: number | null };

const count = (v: unknown): number | null => (typeof v === "number" && Number.isInteger(v) && v >= 0 ? v : null);

/**
 * Reads the answer of growth_season_funnel. All ten steps must be there, each once, with a whole count of 0 or more
 * (the refund step may be null). From Paid down, a step can never be larger than the step above it, because it is the
 * same students; an answer that breaks this is refused, so the chart says it could not be loaded instead of drawing it.
 */
export function parseFunnel(raw: unknown): FunnelStep[] | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const list = (raw as Record<string, unknown>).steps;
  if (!Array.isArray(list) || list.length !== FUNNEL_STEPS.length) return null;
  const out: FunnelStep[] = [];
  for (const def of FUNNEL_STEPS) {
    const hits = list.filter((s) => !!s && typeof s === "object" && (s as Record<string, unknown>).step === def.key);
    if (hits.length !== 1) return null;
    const v = (hits[0] as Record<string, unknown>).n;
    const n = v === null && def.key === "seat_blocked_after_refund" ? null : count(v);
    if (n === null && def.key !== "seat_blocked_after_refund") return null;
    out.push({ ...def, n });
  }
  for (let i = 2; i < out.length; i++) {
    const prev = out[i - 1].n, cur = out[i].n;
    if (prev !== null && cur !== null && cur > prev) return null;
  }
  return out;
}

/** part ÷ whole × 100, or null (shown as "—") when either is missing or the whole is 0. May be above 100 (Leads → Paid). */
export function stepPct(part: number | null, whole: number | null): number | null {
  if (part === null || whole === null || count(part) === null || count(whole) === null || whole === 0) return null;
  return (part / whole) * 100;
}

/**
 * Bar widths in % of the widest bar. A square-root scale, so a step with a few students next to a step with
 * hundreds stays visible; the exact numbers are always printed beside the bar. A step with students never gets less
 * than `min`; a step with 0 gets 0; a step that is not available gets null. All null when every step is 0 or missing.
 */
export function funnelWidths(values: (number | null)[], min = 6): (number | null)[] {
  const max = Math.max(0, ...values.map((v) => (v !== null && count(v) !== null ? v : 0)));
  return values.map((v) => {
    if (v === null || count(v) === null) return null;
    if (max === 0 || v === 0) return 0;
    return Math.max(min, Math.sqrt(v / max) * 100);
  });
}
