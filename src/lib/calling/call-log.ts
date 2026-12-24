/**
 * Calling · admin Call Log (migration 0277) — pure helpers, unit-tested in call-log.test.ts.
 * The database function calling_call_log does every check again; these only keep the page honest.
 */
import { NOT_INTERESTED_REASONS, OUTCOMES } from "@/lib/calling/next-lead";

export type CallLogRow = {
  id: string;
  at: string;
  lead_id: string | null;
  student: string | null;
  phone: string | null;
  caller_id: string | null;
  caller: string | null;
  direction: string | null;
  status: string | null;
  talk_sec: number | null;
  recording_url: string | null;
  result: string | null;
  reason: string | null;
  note: string | null;
  result_at: string | null;
};
export type CallLogTotals = { calls: number; answered: number; not_answered: number; no_report: number; talk_sec: number };
export type CallLogCursor = { at: string; id: string };
export type CallLogFilters = { from: string; to: string; caller: string; answered: "" | "yes" | "no"; search: string };
export type CallLogResponse = {
  ok?: boolean; error?: string; key?: string;
  rows?: CallLogRow[]; next?: CallLogCursor | null; totals?: CallLogTotals | null; limit?: number;
};

export const CALL_LOG_PAGE = 50;
export const CALL_LOG_SEARCH_MAX = 100;
export const EMPTY_FILTERS: CallLogFilters = { from: "", to: "", caller: "", answered: "", search: "" };

const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const RECORDING_RE = /^\/api\/calling\/recording\/[A-Za-z0-9._-]{1,128}$/;

/** A real calendar day written as YYYY-MM-DD. */
export function isDay(v: string): boolean {
  if (!DAY_RE.test(v)) return false;
  const d = new Date(`${v}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === v;
}

/** The IST calendar day, `daysAgo` days before `now`, as YYYY-MM-DD. */
export function istDay(daysAgo = 0, now: Date = new Date()): string {
  const ist = new Date(now.getTime() + 330 * 60_000 - daysAgo * 86_400_000);
  return ist.toISOString().slice(0, 10);
}

/** When the call was made, in IST, with the year: "22 Dec 2026, 2:28 pm". */
export function callTime(iso: string | null | undefined): string {
  if (!iso) return "—";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "—";
  return d.toLocaleString("en-IN", {
    timeZone: "Asia/Kolkata", day: "numeric", month: "short", year: "numeric", hour: "numeric", minute: "2-digit", hour12: true,
  });
}

/** What the admin sees for a call's status. */
export function callStatusLabel(status: string | null | undefined): string {
  switch (status) {
    case "completed":
    case "answered": return "Answered";
    case "missed": return "Not answered";
    case "initiated": return "No report yet";
    default: return status ? status.charAt(0).toUpperCase() + status.slice(1) : "—";
  }
}

export type StatusTone = "ok" | "no" | "wait";
export function callStatusTone(status: string | null | undefined): StatusTone {
  if (status === "completed" || status === "answered") return "ok";
  if (status === "missed") return "no";
  return "wait";
}

/** Talk time of one call: "—" for none, "45 s", "2 min 05 s", "1 h 03 min". */
export function talkTime(sec: number | null | undefined): string {
  const n = typeof sec === "number" && Number.isFinite(sec) ? Math.floor(sec) : 0;
  if (n <= 0) return "—";
  if (n < 60) return `${n} s`;
  if (n < 3600) return `${Math.floor(n / 60)} min ${String(n % 60).padStart(2, "0")} s`;
  return `${Math.floor(n / 3600)} h ${String(Math.floor((n % 3600) / 60)).padStart(2, "0")} min`;
}

/** Total talk time for the card: always a value ("0 min", "38 min", "12 h 05 min"). */
export function talkTotal(sec: number | null | undefined): string {
  const n = typeof sec === "number" && Number.isFinite(sec) && sec > 0 ? Math.floor(sec) : 0;
  if (n < 3600) return `${Math.floor(n / 60)} min`;
  return `${Math.floor(n / 3600)} h ${String(Math.floor((n % 3600) / 60)).padStart(2, "0")} min`;
}

const OUTCOME_LABEL = new Map<string, string>(OUTCOMES.map((o) => [o.value, o.label]));
const REASON_LABEL = new Map<string, string>(NOT_INTERESTED_REASONS.map((r) => [r.value, r.label]));

/** The result the caller saved after the call; "Not saved" when there is none. */
export function resultLabel(result: string | null | undefined, reason?: string | null): string {
  if (!result) return "Not saved";
  const base = OUTCOME_LABEL.get(result) ?? result;
  const why = reason ? REASON_LABEL.get(reason) ?? reason : "";
  return why ? `${base} · ${why}` : base;
}

/** Only our own recording route is ever played; anything else is treated as "no recording". */
export function safeRecordingUrl(url: string | null | undefined): string | null {
  return typeof url === "string" && RECORDING_RE.test(url) ? url : null;
}

/** A message for the filter bar, or null when the filters can be sent. */
export function checkCallLogFilters(f: CallLogFilters): string | null {
  if (f.from && !isDay(f.from)) return "Enter a valid start date.";
  if (f.to && !isDay(f.to)) return "Enter a valid end date.";
  if (f.from && f.to && f.from > f.to) return "The start date is after the end date.";
  if (f.caller && !UUID_RE.test(f.caller)) return "Pick a caller from the list.";
  if (f.search.trim().length > CALL_LOG_SEARCH_MAX) return `Search can be at most ${CALL_LOG_SEARCH_MAX} characters.`;
  return null;
}

/** The request for calling_call_log: empty filters are left out, unknown keys never sent. */
export function callLogParams(f: CallLogFilters, cursor?: CallLogCursor | null, limit: number = CALL_LOG_PAGE): Record<string, unknown> {
  const p: Record<string, unknown> = { limit };
  if (f.from) p.from = f.from;
  if (f.to) p.to = f.to;
  if (f.caller) p.caller = f.caller;
  if (f.answered === "yes" || f.answered === "no") p.answered = f.answered;
  const s = f.search.trim();
  if (s) p.search = s;
  if (cursor) p.cursor = { at: cursor.at, id: cursor.id };
  return p;
}

const KEY_LABEL: Record<string, string> = {
  from: "start date", to: "end date", caller: "caller", answered: "answered filter", search: "search", limit: "page size", cursor: "page",
};

/** A plain message for an error code from calling_call_log (or a refused request). */
export function callLogError(code: string | null | undefined, key?: string | null): string {
  if (code === "forbidden") return "Only admins can see the call log.";
  if (code === "invalid_value") return `The ${KEY_LABEL[key ?? ""] ?? "filter"} is not valid. Change it and try again.`;
  if (code === "unknown_key" || code === "bad_request") return "That request was not accepted. Refresh the page and try again.";
  return "Couldn't load the call log. Try again.";
}

/** Rows from the next page added to the list, never the same call twice. */
export function mergeRows(have: CallLogRow[], more: CallLogRow[]): CallLogRow[] {
  const seen = new Set(have.map((r) => r.id));
  return [...have, ...more.filter((r) => !seen.has(r.id))];
}
