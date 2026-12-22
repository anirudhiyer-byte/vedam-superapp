/**
 * VSAT → Offer Tracker (0270): offers rolled out, paid (accepted), rejected (lapsed + cancelled) and pending, per
 * "last date to accept", per VSAT and per campus, with the ARPU (campus programme fee − scholarship, averaged). Every
 * number comes from vsat_offer_tracker, which returns the smallest groups (VSAT × campus × last date) with counts and
 * fee sums; this file only rolls those groups up and formats them, so the averages stay exact.
 */
import { campusLabel } from "./leads-grid";

export type OfferState = "paid" | "pending" | "payment_started" | "lapsed" | "cancelled";

export type OfferCell = {
  exam_date_id: string | null; vsat: string | null; exam_date: string | null; campus: "pune" | "gurugram" | null; last_date: string | null;
  offers: number; paid: number; lapsed: number; cancelled: number; pending: number; payment_started: number;
  net_sum: number; net_n: number; paid_net_sum: number; paid_net_n: number;
};

export type OfferStudent = {
  application_id: string; application_no: string | null; name: string | null; vsat: string | null; exam_date_id: string | null;
  campus: "pune" | "gurugram" | null; scholarship_pct: number | null; fee: number | null; net_fee: number | null;
  released_at: string | null; expires_at: string | null; last_date: string | null; state: OfferState;
};

export type OfferTracker = { campus: string | null; fees: Record<string, number>; cells: OfferCell[]; list: OfferStudent[] };

export type OfferRow = {
  key: string; label: string; sub?: string;
  offers: number; paid: number; rejected: number; lapsed: number; cancelled: number; pending: number; started: number;
  acceptPct: number | null; rejectPct: number | null; arpuOffers: number | null; arpuPaid: number | null;
};

export const STATE_LABEL: Record<OfferState, string> = {
  paid: "Paid", pending: "Pending", payment_started: "Payment started", lapsed: "Lapsed", cancelled: "Cancelled",
};

/** The list is capped by the database at 1000 offers. */
export const LIST_CAP = 1000;

const n = (v: unknown) => (typeof v === "number" && Number.isFinite(v) ? v : Number(v) || 0);

/** Sum a group of cells into one row. ARPU = fee sum ÷ number of offers with a fee (exact, not an average of averages). */
export function sumCells(key: string, label: string, cells: OfferCell[], sub?: string): OfferRow {
  let offers = 0, paid = 0, lapsed = 0, cancelled = 0, pending = 0, started = 0, ns = 0, nn = 0, ps = 0, pn = 0;
  for (const c of cells) {
    offers += n(c.offers); paid += n(c.paid); lapsed += n(c.lapsed); cancelled += n(c.cancelled);
    pending += n(c.pending); started += n(c.payment_started);
    ns += n(c.net_sum); nn += n(c.net_n); ps += n(c.paid_net_sum); pn += n(c.paid_net_n);
  }
  const rejected = lapsed + cancelled;
  return {
    key, label, sub, offers, paid, rejected, lapsed, cancelled, pending, started,
    acceptPct: offers > 0 ? (paid / offers) * 100 : null,
    rejectPct: offers > 0 ? (rejected / offers) * 100 : null,
    arpuOffers: nn > 0 ? ns / nn : null,
    arpuPaid: pn > 0 ? ps / pn : null,
  };
}

/** "2026-12-24" → "24-12-2026" (the team's sheet format); "—" when there is no date. */
export function ddmmyyyy(d: string | null | undefined): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(d ?? "");
  return m ? `${m[3]}-${m[2]}-${m[1]}` : "—";
}

/** Group cells by a key, in a fixed order, into rows; plus the total row. */
function groupBy(cells: OfferCell[], keyOf: (c: OfferCell) => string, labelOf: (c: OfferCell) => { label: string; sub?: string },
                 order: (a: OfferCell, b: OfferCell) => number): { rows: OfferRow[]; total: OfferRow } {
  const m = new Map<string, OfferCell[]>();
  for (const c of [...cells].sort(order)) { const k = keyOf(c); const g = m.get(k); if (g) g.push(c); else m.set(k, [c]); }
  const rows = [...m.entries()].map(([k, g]) => { const l = labelOf(g[0]); return sumCells(k, l.label, g, l.sub); });
  return { rows, total: sumCells("total", "Total", cells) };
}

/** Compare two optional strings; a missing value always sorts last. */
const last = (a: string | null, b: string | null) => (a === b ? 0 : a === null ? 1 : b === null ? -1 : a < b ? -1 : a > b ? 1 : 0);
const byDate = (a: OfferCell, b: OfferCell) => last(a.last_date, b.last_date) || last(a.exam_date, b.exam_date) || last(a.campus, b.campus);
const byVsat = (a: OfferCell, b: OfferCell) => last(a.exam_date, b.exam_date) || last(a.vsat, b.vsat);
const byCampus = (a: OfferCell, b: OfferCell) => last(a.campus, b.campus);

/** The tracker's first table: one row per last date × VSAT × campus (the smallest group), like the team's sheet. */
export const byLastDate = (cells: OfferCell[]) =>
  groupBy(cells, (c) => `${c.last_date}|${c.exam_date_id}|${c.campus}`,
          (c) => ({ label: ddmmyyyy(c.last_date), sub: `${c.vsat ?? "No VSAT"} · ${campusLabel(c.campus) === "—" ? "No campus" : campusLabel(c.campus)}` }), byDate);
export const byVsatRows = (cells: OfferCell[]) => groupBy(cells, (c) => String(c.exam_date_id), (c) => ({ label: c.vsat ?? "No VSAT" }), byVsat);
export const byCampusRows = (cells: OfferCell[]) =>
  groupBy(cells, (c) => String(c.campus), (c) => ({ label: campusLabel(c.campus) === "—" ? "No campus" : campusLabel(c.campus) }), byCampus);

/** 6.7% — one decimal, "—" when there are no offers. */
export function pct1(v: number | null): string {
  return v === null ? "—" : `${Number(v.toFixed(1))}%`;
}
