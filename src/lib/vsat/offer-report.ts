/**
 * VSAT → Offer Tracker, "as on date" report (0271). Everything is counted as it stood at the end of one India day:
 * OLs sent, payments received, refunds (requested / done), rejected (lapsed + cancelled) and pending, with two ARPUs —
 * ARPU (OL) over every OL sent, ARPU (Paid) over the payments received that were not refunded. Every number comes from
 * vsat_offer_report, which returns the smallest groups (VSAT × campus) with counts and fee sums; this file only rolls
 * them up and formats them, so the averages stay exact. It also holds the small checks for the Refund dialog.
 */
import { campusLabel } from "./leads-grid";

export type ReportState = "paid" | "refund_requested" | "refunded" | "pending" | "payment_started" | "lapsed" | "cancelled";

export type ReportCell = {
  exam_date_id: string | null; vsat: string | null; exam_date: string | null; campus: "pune" | "gurugram" | null;
  offers: number; paid: number; refund_requested: number; refunded: number; refund_amount: number;
  lapsed: number; cancelled: number; pending: number; payment_started: number;
  net_sum: number; net_n: number; paid_net_sum: number; paid_net_n: number;
};

export type RefundStatus = "requested" | "completed";

export type ReportStudent = {
  application_id: string; application_no: string | null; name: string | null; vsat: string | null; exam_date_id: string | null;
  campus: "pune" | "gurugram" | null; scholarship_pct: number | null; fee: number | null; net_fee: number | null;
  released_at: string | null; expires_at: string | null; last_date: string | null; paid_at: string | null; state: ReportState;
  /** today, not "as on": the seat fee is paid now (the Refund button needs this) */
  paid_now: boolean; seat_fee: number | null;
  refund_status: RefundStatus | null; refund_amount: number | null; refund_requested_at: string | null; refunded_at: string | null;
};

export type OfferReport = {
  campus: string | null; as_on: string; today: string; fees: Record<string, number>; undated: number;
  cells: ReportCell[]; list: ReportStudent[];
};

export type ReportRow = {
  key: string; label: string;
  offers: number; paid: number; refundRequested: number; refunded: number; refundAmount: number; seatsAfterRefund: number;
  lapsed: number; cancelled: number; rejected: number; pending: number; started: number;
  acceptPct: number | null; rejectPct: number | null; arpuOl: number | null; arpuPaid: number | null;
};

export const REPORT_STATE_LABEL: Record<ReportState, string> = {
  paid: "Paid", refund_requested: "Refund requested", refunded: "Refunded", pending: "Pending",
  payment_started: "Payment started", lapsed: "Lapsed", cancelled: "Cancelled",
};

/** The list is capped by the database at 1000 offers. */
export const REPORT_LIST_CAP = 1000;
/** The earliest date the report accepts (the database refuses older ones). */
export const REPORT_MIN_DATE = "2024-01-01";

const n = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : Number(v) || 0);

/** Sum a group of cells into one row. ARPU = fee sum ÷ number of offers with a fee (exact, not an average of averages). */
export function sumReport(key: string, label: string, cells: ReportCell[]): ReportRow {
  let offers = 0, paid = 0, rr = 0, rf = 0, ra = 0, lapsed = 0, cancelled = 0, pending = 0, started = 0, ns = 0, nn = 0, ps = 0, pn = 0;
  for (const c of cells) {
    offers += n(c.offers); paid += n(c.paid); rr += n(c.refund_requested); rf += n(c.refunded); ra += n(c.refund_amount);
    lapsed += n(c.lapsed); cancelled += n(c.cancelled); pending += n(c.pending); started += n(c.payment_started);
    ns += n(c.net_sum); nn += n(c.net_n); ps += n(c.paid_net_sum); pn += n(c.paid_net_n);
  }
  const rejected = lapsed + cancelled;
  return {
    key, label, offers, paid, refundRequested: rr, refunded: rf, refundAmount: ra, seatsAfterRefund: paid - rf,
    lapsed, cancelled, rejected, pending, started,
    acceptPct: offers > 0 ? (paid / offers) * 100 : null,
    rejectPct: offers > 0 ? (rejected / offers) * 100 : null,
    arpuOl: nn > 0 ? ns / nn : null,
    arpuPaid: pn > 0 ? ps / pn : null,
  };
}

/** Compare two optional strings; a missing value always sorts last. */
const last = (a: string | null, b: string | null) => (a === b ? 0 : a === null ? 1 : b === null ? -1 : a < b ? -1 : a > b ? 1 : 0);

function groupBy(cells: ReportCell[], keyOf: (c: ReportCell) => string, labelOf: (c: ReportCell) => string,
                 order: (a: ReportCell, b: ReportCell) => number): { rows: ReportRow[]; total: ReportRow } {
  const m = new Map<string, ReportCell[]>();
  for (const c of [...cells].sort(order)) { const k = keyOf(c); const g = m.get(k); if (g) g.push(c); else m.set(k, [c]); }
  return { rows: [...m.entries()].map(([k, g]) => sumReport(k, labelOf(g[0]), g)), total: sumReport("total", "Total", cells) };
}

const campusName = (c: ReportCell["campus"]) => (campusLabel(c) === "—" ? "No campus" : campusLabel(c));

export const reportByVsat = (cells: ReportCell[]) =>
  groupBy(cells, (c) => String(c.exam_date_id), (c) => c.vsat ?? "No VSAT", (a, b) => last(a.exam_date, b.exam_date) || last(a.vsat, b.vsat));
export const reportByCampus = (cells: ReportCell[]) =>
  groupBy(cells, (c) => String(c.campus), (c) => campusName(c.campus), (a, b) => last(a.campus, b.campus));

/** "Today" as an India date, YYYY-MM-DD (the date picker's default and its upper limit). */
export function todayIndia(now: Date = new Date()): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata", year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}

/** A real calendar date, YYYY-MM-DD, between REPORT_MIN_DATE and today (the same rule as the database). */
export function validAsOn(s: string, today: string): boolean {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
  if (!m) return false;
  const d = new Date(Date.UTC(+m[1], +m[2] - 1, +m[3]));
  if (d.getUTCFullYear() !== +m[1] || d.getUTCMonth() !== +m[2] - 1 || d.getUTCDate() !== +m[3]) return false;
  return s >= REPORT_MIN_DATE && s <= today;
}

/** What the Refund dialog may do for this student right now (the database checks the same rules again). */
export type RefundAction = "request" | "complete" | "withdraw";
export function refundActions(s: Pick<ReportStudent, "paid_now" | "refund_status">): RefundAction[] {
  if (s.refund_status === "completed") return [];
  if (s.refund_status === "requested") return ["complete", "withdraw"];
  return s.paid_now ? ["request", "complete"] : [];
}

/**
 * The refund amount typed in the dialog. Empty → null (the database then uses the seat fee paid).
 * Accepts "50000", "50,000", "49999.50"; refuses anything else, zero, and more than the seat fee paid.
 */
export function parseRefundAmount(text: string, max: number | null): { ok: true; value: number | null } | { ok: false; error: string } {
  const t = text.replace(/[,\s₹]/g, "");
  if (t === "") return { ok: true, value: null };
  if (!/^\d{1,8}(\.\d{1,2})?$/.test(t)) return { ok: false, error: "Enter the amount in rupees, like 50000." };
  const v = Number(t);
  if (!(v > 0)) return { ok: false, error: "The amount must be more than 0." };
  if (max !== null && Number.isFinite(max) && v > max) return { ok: false, error: `The refund can't be more than the seat fee paid (₹${Math.round(max).toLocaleString("en-IN")}).` };
  return { ok: true, value: v };
}

/** The request for vsat_offer_refund: only the keys the database accepts; amount only when completing. */
export function refundRequest(applicationId: string, action: RefundAction, amount: number | null, note: string): Record<string, unknown> {
  const p: Record<string, unknown> = { application_id: applicationId, action };
  if (action === "complete" && amount !== null) p.amount = amount;
  const nt = note.trim();
  if (nt) p.note = nt.slice(0, 500);
  return p;
}
