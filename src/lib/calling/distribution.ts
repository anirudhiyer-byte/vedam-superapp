/**
 * Smart Queue part 3 (migration 0245): shifts, caller settings, admin reassign, CSV report.
 * Display helpers only — every rule is enforced by the database functions.
 */
import { formatIst } from "./next-lead";

export const CAPACITY_MIN = 1;
export const CAPACITY_MAX = 2000;

/** Capacity box: blank = the default (null); otherwise a whole number 1..2000. */
export function parseCapacity(v: string): { ok: true; value: number | null } | { ok: false } {
  const s = v.trim();
  if (s === "") return { ok: true, value: null };
  if (!/^[0-9]{1,4}$/.test(s)) return { ok: false };
  const n = Number(s);
  return n >= CAPACITY_MIN && n <= CAPACITY_MAX ? { ok: true, value: n } : { ok: false };
}

const SHIFT_ERRORS: Record<string, string> = {
  off: "Shifts are switched off.",
  inactive: "Your admin has paused you. Ask them to turn you back on.",
  outside_hours: "Outside calling hours.",
};

export function shiftError(code: string | null | undefined, opensAt?: string | null): string {
  if (code === "outside_hours" && opensAt) return `Outside calling hours. Opens ${formatIst(opensAt)}.`;
  return (code && SHIFT_ERRORS[code]) || "Something went wrong. Try again.";
}

const ADMIN_ERRORS: Record<string, string> = {
  not_a_caller: "That person is not a caller.",
  same_caller: "Pick two different callers.",
  ids_or_from: "Bad request.",
  too_many: "Too many leads in one go (max 5000).",
  nothing_to_do: "Nothing to change.",
  unknown_key: "Bad request.",
  bad_request: "Bad request.",
  invalid_value: "Some value is not valid.",
};

export function adminError(code: string | null | undefined): string {
  return (code && ADMIN_ERRORS[code]) || "Something went wrong. Try again.";
}

/** The confirm text when moving leads that have a promised callback. */
export function callbackWarning(leads: number, callbacks: number): string {
  const l = `${leads} lead${leads === 1 ? "" : "s"}`;
  const c = `${callbacks} ${callbacks === 1 ? "has a callback" : "have callbacks"}`;
  return `${l} will move; ${c} promised to the student. The callback goes to the new caller at the same time. Move anyway?`;
}

export type ImportResult = { inserted?: number; linked?: number; skipped?: number; assigned?: number };

/** "Imported 12 · linked to Vedam One 3 · skipped 2 · assigned 12". */
export function importSummary(d: ImportResult): string {
  const parts = [`Imported ${d.inserted ?? 0}`, `linked to Vedam One ${d.linked ?? 0}`, `skipped ${d.skipped ?? 0}`];
  if ((d.assigned ?? 0) > 0) parts.push(`assigned ${d.assigned}`);
  return parts.join(" · ");
}

/** Why an alert was raised (calling_lead_events.after.why). */
export const ALERT_WHY: Record<string, string> = {
  grace: "Callback missed",
  owner_inactive: "Caller removed",
  no_owner: "No caller",
  sla: "Not called in time · moved",
  sla_no_target: "Not called in time · no free caller",
};

export function alertWhy(why: string | null | undefined): string {
  return (why && ALERT_WHY[why]) || "Alert";
}

/** Connect rate for the live board: "62.5%" or "—". */
export function rateLabel(v: number | string | null | undefined): string {
  if (v == null || v === "") return "—";
  const n = Number(v);
  return Number.isFinite(n) ? `${n}%` : "—";
}
