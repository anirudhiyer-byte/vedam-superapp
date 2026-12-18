/**
 * Talk to your Counsellor (0258) · pure helpers shared by the page, the API route and the admin list.
 * Unit-tested in request.test.ts. The database (ctc_* functions) checks everything again.
 */
import { TOPIC_LABEL, type CtcTopic } from "./faqs";

/** Same limits as the counsellor_requests.question check in migration 0258. */
export const QUESTION_MIN = 10;
export const QUESTION_MAX = 500;

/** Where the student came from: Vedam One itself, or the button on vedam.org (`?from=vedam_org`). */
export type CtcSource = "vedam_one" | "vedam_org";
export const sourceFromParam = (from: string | null | undefined): CtcSource =>
  from === "vedam_org" ? "vedam_org" : "vedam_one";

/** The only fields a browser may send to /api/counsellor/request. */
export const REQUEST_FIELDS = ["question", "source", "topic"] as const;

/** The only field a browser may send to /api/counsellor/reminder. */
export const REMINDER_FIELDS = ["message"] as const;

/** Copy only the allowed fields (own properties only). */
export function pickRequestFields(o: Record<string, unknown>, fields: readonly string[] = REQUEST_FIELDS): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const k of fields) if (Object.prototype.hasOwnProperty.call(o, k)) out[k] = o[k];
  return out;
}

/** The question as the database will store it: control characters out, 3+ blank lines squeezed, trimmed. */
export function cleanQuestion(raw: string): string {
  return raw.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "").replace(/\n{3,}/g, "\n\n").trim();
}

/** Browser-side check before sending (the database repeats it). */
export function checkQuestion(raw: unknown): { ok: true; value: string } | { ok: false; code: "QUESTION_LENGTH" | "BAD_REQUEST" } {
  if (typeof raw !== "string") return { ok: false, code: "BAD_REQUEST" };
  const v = cleanQuestion(raw);
  if (v.length < QUESTION_MIN || v.length > QUESTION_MAX) return { ok: false, code: "QUESTION_LENGTH" };
  return { ok: true, value: v };
}

export type CtcCode =
  | "OK" | "ALREADY_WAITING" | "NOT_A_LEAD" | "NOT_LOGGED_IN" | "RATE_LIMITED"
  | "QUESTION_LENGTH" | "BAD_REQUEST" | "FORBIDDEN" | "SERVER" | "TOO_SOON" | "NOT_WAITING";

const KNOWN: ReadonlySet<string> = new Set<CtcCode>([
  "OK", "ALREADY_WAITING", "NOT_A_LEAD", "NOT_LOGGED_IN", "RATE_LIMITED", "QUESTION_LENGTH", "BAD_REQUEST", "FORBIDDEN", "SERVER",
  "TOO_SOON", "NOT_WAITING",
]);

/** Any answer from ctc_request_callback / the API route → one known code (unknown shapes → SERVER). */
export function parseCode(data: unknown): CtcCode {
  const c = data && typeof data === "object" ? (data as Record<string, unknown>).code : undefined;
  return typeof c === "string" && KNOWN.has(c) ? (c as CtcCode) : "SERVER";
}

/** What the student reads for each code. "A counsellor will give you a call back" is the manager's wording. */
export function codeMessage(code: CtcCode): string {
  switch (code) {
    case "OK": return "Thank you! A counsellor will give you a call back.";
    case "ALREADY_WAITING": return "Your question is with us. A counsellor will give you a call back.";
    case "RATE_LIMITED": return "Too many tries. Please wait a while and try again.";
    case "QUESTION_LENGTH": return `Please write your question in ${QUESTION_MIN} to ${QUESTION_MAX} characters.`;
    case "NOT_LOGGED_IN":
    case "NOT_A_LEAD": return "Please verify your phone number first.";
    case "TOO_SOON": return "You can send a reminder once 24 hours have passed.";
    case "NOT_WAITING": return "Your request is already closed. You can ask a new question.";
    default: return "Something went wrong. Please try again.";
  }
}

// ───────────────────────── calling hours (decision 6) ─────────────────────────

/** Calling hours as the database gives them (calling_settings, "HH:MM", IST). Default = staging/production 9 am – 9 pm. */
export type CallHours = { start: string; end: string };
export const DEFAULT_HOURS: CallHours = { start: "09:00", end: "21:00" };

const toMin = (hm: string) => {
  const m = /^(\d{1,2}):(\d{2})$/.exec(hm);
  return m ? Number(m[1]) * 60 + Number(m[2]) : NaN;
};

/** "09:00" → "9 am", "21:00" → "9 pm", "13:30" → "1:30 pm". */
export function fmtHour(hm: string): string {
  const t = toMin(hm);
  if (Number.isNaN(t)) return hm;
  const h = Math.floor(t / 60) % 24, mm = t % 60, h12 = h % 12 === 0 ? 12 : h % 12;
  return `${h12}${mm ? `:${String(mm).padStart(2, "0")}` : ""} ${h < 12 ? "am" : "pm"}`;
}

/** Minutes since midnight in IST for a moment. */
export function istMinutes(at: Date): number {
  const p = new Intl.DateTimeFormat("en-GB", { timeZone: "Asia/Kolkata", hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).formatToParts(at);
  const h = Number(p.find((x) => x.type === "hour")?.value ?? 0), m = Number(p.find((x) => x.type === "minute")?.value ?? 0);
  return h * 60 + m;
}

/**
 * The "when will they call" line (owner's 9 am – 9 pm formula, from the calling hours):
 *   inside the hours  → "We call between 9 am and 9 pm. Expect a call within 24 hours."
 *   before they open  → "We call between 9 am and 9 pm, so expect a call after 9 am today."
 *   after they close  → "We call between 9 am and 9 pm, so expect a call after 9 am tomorrow."
 */
export function callTimingLine(now: Date, hours: CallHours | null | undefined = DEFAULT_HOURS): string {
  const h = hours && !Number.isNaN(toMin(hours.start)) && !Number.isNaN(toMin(hours.end)) ? hours : DEFAULT_HOURS;
  const s = toMin(h.start), e = toMin(h.end), m = istMinutes(now);
  const window = `We call between ${fmtHour(h.start)} and ${fmtHour(h.end)}`;
  if (m >= s && m < e) return `${window}. Expect a call within 24 hours.`;
  return `${window}, so expect a call after ${fmtHour(h.start)} ${m < s ? "today" : "tomorrow"}.`;
}

// ───────────────────────── 24-hour reminder (student) ─────────────────────────

/** Can the student send a reminder now? (the database decides again: 24 h after asking or after the last reminder) */
export function reminderOpen(reminderAt: string | null | undefined, now: Date = new Date()): boolean {
  if (!reminderAt) return false;
  const t = new Date(reminderAt).getTime();
  return !Number.isNaN(t) && now.getTime() >= t;
}

// ───────────────────────────── admin list ─────────────────────────────

export type CtcStatus = "open" | "no_answer" | "called" | "closed";
export type CtcFilter = "waiting" | CtcStatus | "all";
export const STATUS_LABEL: Record<CtcStatus, string> = {
  open: "Open", no_answer: "No answer", called: "Called", closed: "Closed",
};
export const SOURCE_LABEL: Record<CtcSource, string> = { vedam_one: "Vedam One", vedam_org: "vedam.org" };

/** Where the request stands in the Calling CRM (0260). Missing on rows from before 0260. */
export type CtcCalling = {
  linked: boolean; skip: "no_phone" | "stage_closed" | "error" | null;
  level?: number | null; hold?: string | null; callback_at?: string | null; closed_reason?: string | null;
  caller?: string | null; last_outcome?: string | null; last_called_at?: string | null;
};

export type CtcRow = {
  id: string; created_at: string; status: CtcStatus; source: CtcSource; question: string;
  note: string | null; closed_at: string | null; closed_by: string | null;
  name: string | null; phone: string | null; email: string | null; lead_stage: string | null;
  calling?: CtcCalling | null;
  topic?: CtcTopic | null; reminders?: number; last_reminder_at?: string | null; overdue?: boolean;
};

/** ctc_admin_stats (0261): the review doc's four numbers. */
export type CtcStats = {
  days: number; requests: number; students: number; per_day: { day: string; n: number }[];
  called_24h: number; called_24h_base: number; new_leads: number; to_application: number;
};

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
/** "2026-12-18" (an IST day from the database) → "18 Dec"; anything else is shown as it came. */
export function dayLabel(day: string): string {
  const m = /^\d{4}-(\d{2})-(\d{2})$/.exec(day);
  const mi = m ? Number(m[1]) - 1 : -1;
  return m && mi >= 0 && mi < 12 ? `${Number(m[2])} ${MONTHS[mi]}` : day;
}

/** "3 of 4 (75%)", or "—" when nothing is old enough to count yet. */
export function pctLine(hit: number, base: number): string {
  if (!base) return "—";
  return `${hit} of ${base} (${Math.round((hit / base) * 100)}%)`;
}

const OUTCOME_LABEL: Record<string, string> = {
  connected: "connected", not_connected: "not connected", wrong_number: "wrong number", interested: "interested",
  not_interested: "not interested", callback: "callback set", dnd: "do not disturb",
};

/** One short line for the admin list / CSV: where this request is in Calling. */
export function callingLabel(c: CtcCalling | null | undefined): string {
  if (!c) return "—";
  if (c.skip === "no_phone") return "Not in Calling: no phone";
  if (c.skip === "error") return "Not in Calling: error";
  if (c.skip === "stage_closed") return "Not queued: closed by VSAT stage";
  if (!c.linked) return "—";
  let where: string;
  if (c.closed_reason) where = `Closed (${c.closed_reason.replace(/[_:]/g, " ").trim()})`;
  else if (c.callback_at) where = `Callback ${fmtIst(c.callback_at)}`;
  else if (c.hold === "priority" && c.level === 1) where = "Top of queue";
  else if (c.hold === "retry") where = "Retry";
  else if (typeof c.level === "number") where = `Queue level ${c.level}`;
  else where = "In Calling";
  const parts = [where];
  if (c.caller) parts.push(c.caller);
  if (c.last_outcome) {
    const o = c.last_outcome.split(":")[0];
    parts.push(`last: ${OUTCOME_LABEL[o] ?? o}`);
  }
  return parts.join(" · ");
}

/** "18 Dec 2026, 2:05 pm" in IST, or "—". */
export function fmtIst(iso: string | null | undefined): string {
  if (!iso) return "—";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "—";
  return d.toLocaleString("en-IN", {
    timeZone: "Asia/Kolkata", day: "numeric", month: "short", year: "numeric", hour: "numeric", minute: "2-digit", hour12: true,
  });
}

/** One CSV cell; text a spreadsheet would run as a formula gets a leading apostrophe. */
export function csvCell(v: string | number | null | undefined): string {
  if (v === null || v === undefined) return "";
  let s = String(v);
  if (typeof v === "string" && /^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  return /[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

export const CSV_HEAD = ["Asked (IST)", "Name", "Phone", "Email", "Topic", "Question", "From", "Lead stage", "Status", "Calling", "Reminders", "Over 24 h", "Note", "Closed (IST)", "Closed by"];

export function toCsv(rows: CtcRow[]): string {
  const lines = [CSV_HEAD.map(csvCell).join(",")];
  for (const r of rows) {
    lines.push([
      fmtIst(r.created_at), r.name, r.phone, r.email, r.topic ? TOPIC_LABEL[r.topic] ?? r.topic : "", r.question,
      SOURCE_LABEL[r.source] ?? r.source, r.lead_stage, STATUS_LABEL[r.status] ?? r.status, callingLabel(r.calling),
      r.reminders ?? 0, r.overdue ? "Yes" : "", r.note, r.closed_at ? fmtIst(r.closed_at) : "", r.closed_by,
    ].map(csvCell).join(","));
  }
  return lines.join("\r\n");
}

export const csvFileName = (d = new Date()) =>
  `callback-requests-${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}.csv`;
