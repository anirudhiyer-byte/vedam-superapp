// Pure helpers for the Season Dashboard's Total Spend card, CPL / CPP / CPE and the two conversion percentages.
// No UI and no network, so they can be unit-tested. The spend comes from growth_season_spend (migration 0225): the
// database checks the admin and adds up the five marketing channels for the dashboard's window. The three counts come
// from growth_season_counts (0108). Everything here is worked out on screen from those two answers; nothing is stored.

/** The five channels the database adds up, in the order the card lists them. */
export const SPEND_CHANNELS = ["ads", "influencers", "telegram", "vedantu", "consultants"] as const;
export type SpendChannel = (typeof SPEND_CHANNELS)[number];

export type SeasonSpend = { spend: number; byChannel: Record<SpendChannel, number> };

const amount = (v: unknown): number | null => {
  const n = typeof v === "number" ? v : typeof v === "string" && v.trim() !== "" ? Number(v) : NaN;
  return Number.isFinite(n) && n >= 0 ? n : null;
};

/**
 * Reads the answer of growth_season_spend. Anything that is not a real amount of 0 or more (missing, text, negative,
 * NaN) makes the whole answer unusable: the card then says the spend could not be loaded instead of showing a wrong ₹.
 */
export function parseSpend(raw: unknown): SeasonSpend | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const o = raw as Record<string, unknown>;
  const spend = amount(o.spend);
  if (spend === null) return null;
  const by = o.by_channel && typeof o.by_channel === "object" && !Array.isArray(o.by_channel) ? (o.by_channel as Record<string, unknown>) : {};
  const byChannel = {} as Record<SpendChannel, number>;
  for (const c of SPEND_CHANNELS) {
    const n = amount(by[c]);
    if (n === null) return null;
    byChannel[c] = n;
  }
  return { spend, byChannel };
}

/** Whole numbers of 0 or more only (a count of leads / paid / enrolments). */
const count = (v: unknown): number | null => (typeof v === "number" && Number.isInteger(v) && v >= 0 ? v : null);

/**
 * Cost per one: spend ÷ count. CPL = spend ÷ leads, CPP = spend ÷ paid, CPE = spend ÷ enrolments.
 * null (shown as "—") when it cannot be worked out: no spend answer, a bad number, or a count of 0.
 */
export function costPer(spend: number | null | undefined, n: number | null | undefined): number | null {
  const s = amount(spend);
  const c = count(n);
  if (s === null || c === null || c === 0) return null;
  return s / c;
}

/**
 * part ÷ whole × 100: Leads → Paid = paid ÷ leads, Paid → Enrolments = enrolments ÷ paid.
 * null (shown as "—") when the whole is 0 or a number is bad. It can be above 100 for a date range: Paid is counted
 * by its payment day and Leads by their registration day, so a range can hold more payments than new leads.
 */
export function conversionPct(part: number | null | undefined, whole: number | null | undefined): number | null {
  const p = count(part);
  const w = count(whole);
  if (p === null || w === null || w === 0) return null;
  return (p / w) * 100;
}

/** ₹ in the Indian format. Under ₹100 it keeps the paise (₹33.40); from ₹100 it rounds to the rupee (₹30,692). */
export function fmtInr(n: number | null | undefined): string {
  if (n === null || n === undefined || !Number.isFinite(n) || n < 0) return "—";
  const small = n > 0 && Math.round(n * 100) / 100 < 100;
  const d = small ? 2 : 0;
  return `₹${n.toLocaleString("en-IN", { minimumFractionDigits: d, maximumFractionDigits: d })}`;
}

/** One decimal, no trailing ".0": 16.4%, 0%, 100%. */
export function fmtPct(n: number | null | undefined): string {
  if (n === null || n === undefined || !Number.isFinite(n) || n < 0) return "—";
  const r = Math.round(n * 10) / 10;
  return `${Number.isInteger(r) ? r.toLocaleString("en-IN") : r.toLocaleString("en-IN", { minimumFractionDigits: 1, maximumFractionDigits: 1 })}%`;
}
