/**
 * Talk to your Counsellor (0258) · pure helpers shared by the page, the API route and the admin list.
 * Unit-tested in request.test.ts. The database (ctc_* functions) checks everything again.
 */

/** Same limits as the counsellor_requests.question check in migration 0258. */
export const QUESTION_MIN = 10;
export const QUESTION_MAX = 500;

/** Where the student came from: Vedam One itself, or the button on vedam.org (`?from=vedam_org`). */
export type CtcSource = "vedam_one" | "vedam_org";
export const sourceFromParam = (from: string | null | undefined): CtcSource =>
  from === "vedam_org" ? "vedam_org" : "vedam_one";

/** The only fields a browser may send to /api/counsellor/request. */
export const REQUEST_FIELDS = ["question", "source"] as const;

/** Copy only the allowed fields (own properties only). */
export function pickRequestFields(o: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const k of REQUEST_FIELDS) if (Object.prototype.hasOwnProperty.call(o, k)) out[k] = o[k];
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
  | "QUESTION_LENGTH" | "BAD_REQUEST" | "FORBIDDEN" | "SERVER";

const KNOWN: ReadonlySet<string> = new Set<CtcCode>([
  "OK", "ALREADY_WAITING", "NOT_A_LEAD", "NOT_LOGGED_IN", "RATE_LIMITED", "QUESTION_LENGTH", "BAD_REQUEST", "FORBIDDEN", "SERVER",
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
    default: return "Something went wrong. Please try again.";
  }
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
};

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

export const CSV_HEAD = ["Asked (IST)", "Name", "Phone", "Email", "Question", "From", "Lead stage", "Status", "Calling", "Note", "Closed (IST)", "Closed by"];

export function toCsv(rows: CtcRow[]): string {
  const lines = [CSV_HEAD.map(csvCell).join(",")];
  for (const r of rows) {
    lines.push([
      fmtIst(r.created_at), r.name, r.phone, r.email, r.question, SOURCE_LABEL[r.source] ?? r.source,
      r.lead_stage, STATUS_LABEL[r.status] ?? r.status, callingLabel(r.calling), r.note, r.closed_at ? fmtIst(r.closed_at) : "", r.closed_by,
    ].map(csvCell).join(","));
  }
  return lines.join("\r\n");
}

export const csvFileName = (d = new Date()) =>
  `callback-requests-${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}.csv`;
