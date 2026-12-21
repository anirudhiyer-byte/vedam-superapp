import { fmtIN } from "./vcamp";

/**
 * Growth → Overview → VSAT Online Acq Report → "Source-wise performance (online)": the pure parts (shape check, labels,
 * ratios, texts). The counts, the spend and the window come from public.growth_vcamp_sources (migration 0265), which
 * splits the ONLINE students this page already counts into one source row each (per stage) and adds the spend the app
 * already stores. Nothing here counts students; it only divides and formats.
 *
 *   L2P% = Paid ÷ Leads on NPF · CPL = Spend ÷ Leads on NPF · CPP = Spend ÷ Paid · CAC = Spend ÷ Enrolled
 *   No spend stored for a source → "—" for Spend, CPL, CPP and CAC. Divide by 0 → "—".
 *   Total row: counts and spend are sums; its CPL / CPP / CAC divide the spend by the students of the rows that HAVE a
 *   spend (spend_leads / spend_paid / spend_enrolled), so the organic rows do not make the cost look smaller.
 */

export const DASH = "—";

/** Row key from the database → the name on screen. An unknown key is shown as it is (never dropped: sums must hold). */
export const SOURCE_LABELS: Record<string, string> = {
  instagram: "Instagram Influencers",
  youtube: "YouTube Influencers",
  infl_other: "Influencers – other platform",
  telegram: "Telegram",
  infl_unmatched: "Influencers – link not matched",
  google: "Google Ads",
  meta: "Meta Ads",
  ads_other: "Ads – other platform",
  ads_unmatched: "Ads – link not matched",
  vedantu: "Vedantu",
  college_predictor: "College Predictor",
  codesprint: "Codesprint",
  bootcamp: "Bootcamp",
  pyq: "PYQs",
  referral: "Referral",
  organic: "Organic / Other online",
};
export const sourceLabel = (key: string): string => SOURCE_LABELS[key] ?? key;

export type SourceRow = {
  key: string;
  /** product sign-ups and MQL of the window: product rows only, null elsewhere */
  totalLeads: number | null; mql: number | null;
  leads: number; paid: number; enrolled: number;
  /** null = the app stores no spend for this source */
  spend: number | null;
};
export type SourceTotal = {
  totalLeads: number; mql: number; leads: number; paid: number; enrolled: number; spend: number;
  spendLeads: number; spendPaid: number; spendEnrolled: number;
};
export type SourceWindow = { from: string; to: string; open: boolean };
export type Sources = {
  campaign: { id: string; name: string } | null;
  today: string;
  window: SourceWindow | null;
  rows: SourceRow[];
  total: SourceTotal | null;
};

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const str = (v: unknown): string => (typeof v === "string" ? v : "");
/** A count or an amount: a finite number ≥ 0 (numeric columns can arrive as text); anything else is 0. */
const num = (v: unknown): number => {
  const n = typeof v === "number" ? v : typeof v === "string" && v.trim() !== "" ? Number(v) : NaN;
  return Number.isFinite(n) && n > 0 ? n : 0;
};
const count = (v: unknown): number => Math.floor(num(v));
const orNull = <T,>(v: unknown, f: (x: unknown) => T): T | null => (v === null || v === undefined ? null : f(v));

/** The RPC answer → a checked object; null when it is not the expected shape (the screen then shows an error). */
export function parseSources(data: unknown): Sources | null {
  if (!isObj(data)) return null;
  const c = data.campaign;
  const campaign = isObj(c) && str(c.id) ? { id: str(c.id), name: str(c.name) } : null;
  const w = data.window;
  const window = isObj(w) && str(w.from) && str(w.to) ? { from: str(w.from), to: str(w.to), open: w.open === true } : null;
  const rows: SourceRow[] = [];
  if (Array.isArray(data.rows)) {
    for (const r of data.rows) {
      if (!isObj(r) || !str(r.key)) continue;
      rows.push({
        key: str(r.key), totalLeads: orNull(r.total_leads, count), mql: orNull(r.mql, count),
        leads: count(r.leads), paid: count(r.paid), enrolled: count(r.enrolled), spend: orNull(r.spend, num),
      });
    }
  }
  const t = data.total;
  const total = isObj(t)
    ? {
      totalLeads: count(t.total_leads), mql: count(t.mql), leads: count(t.leads), paid: count(t.paid), enrolled: count(t.enrolled),
      spend: num(t.spend), spendLeads: count(t.spend_leads), spendPaid: count(t.spend_paid), spendEnrolled: count(t.spend_enrolled),
    }
    : null;
  return { campaign, today: str(data.today), window, rows, total };
}

/** a ÷ b, or null when there is nothing to divide (no amount, or a zero / bad divisor). */
export function ratio(a: number | null, b: number): number | null {
  if (a === null || !Number.isFinite(a) || !Number.isFinite(b) || b <= 0) return null;
  return a / b;
}

export const fmtCount = (v: number | null): string => (v === null ? DASH : fmtIN(v));
/** ₹ with Indian grouping, whole rupees. */
export const fmtMoney = (v: number | null): string => (v === null || !Number.isFinite(v) ? DASH : `₹${Math.round(v).toLocaleString("en-IN")}`);
/** One decimal, as the team's sheet (0.6%, 42.9%). */
export const fmtPct = (v: number | null): string => (v === null || !Number.isFinite(v) ? DASH : `${v.toFixed(1)}%`);

export type SourceCells = {
  key: string; source: string; totalLeads: string; mql: string; leads: string; paid: string; l2p: string; enrolled: string;
  spend: string; cpl: string; cpp: string; cac: string;
};

const l2p = (paid: number, leads: number) => { const r = ratio(paid, leads); return r === null ? null : r * 100; };

/** One source row → the 11 cells. */
export function rowCells(r: SourceRow): SourceCells {
  return {
    key: r.key, source: sourceLabel(r.key),
    totalLeads: fmtCount(r.totalLeads), mql: fmtCount(r.mql),
    leads: fmtIN(r.leads), paid: fmtIN(r.paid), l2p: fmtPct(l2p(r.paid, r.leads)), enrolled: fmtIN(r.enrolled),
    spend: fmtMoney(r.spend),
    cpl: fmtMoney(ratio(r.spend, r.leads)), cpp: fmtMoney(ratio(r.spend, r.paid)), cac: fmtMoney(ratio(r.spend, r.enrolled)),
  };
}

/** The Total row. CPL / CPP / CAC use only the students of the rows that have a spend. */
export function totalCells(t: SourceTotal): SourceCells {
  return {
    key: "total", source: "Total",
    totalLeads: fmtIN(t.totalLeads), mql: fmtIN(t.mql),
    leads: fmtIN(t.leads), paid: fmtIN(t.paid), l2p: fmtPct(l2p(t.paid, t.leads)), enrolled: fmtIN(t.enrolled),
    spend: fmtMoney(t.spend),
    cpl: fmtMoney(ratio(t.spend, t.spendLeads)), cpp: fmtMoney(ratio(t.spend, t.spendPaid)), cac: fmtMoney(ratio(t.spend, t.spendEnrolled)),
  };
}

/** The line under the heading: the window and the day the spend is counted till (the window's last day). */
export const windowLine = (w: SourceWindow): string => `${w.from} → ${w.to} · Spend counted till ${w.to}`;

export const SOURCE_COLUMNS = [
  "Source", "Total Leads", "MQL Leads", "Leads on NPF", "Paid Apps", "L2P%", "Enrolled", "Spend", "CPL", "CPP", "CAC",
] as const;
