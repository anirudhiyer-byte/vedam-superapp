// Pure helpers for Growth → School Connect → Spend (migration 0255): the School Connect / Education Fair spend that is
// filled by hand and added to Offline spend on the Season Dashboard. No UI and no network, so they can be unit-tested.
// The form checks below mirror growth_offline_spend_save; the database checks everything again and is the authority.

export const OFFLINE_CHANNELS = [
  { key: "school_connect", label: "School Connect" },
  { key: "education_fair", label: "Education Fair" },
] as const;
export type OfflineChannel = (typeof OFFLINE_CHANNELS)[number]["key"];
export const channelLabel = (k: string) => OFFLINE_CHANNELS.find((c) => c.key === k)?.label ?? k;

export const MAX_AMOUNT = 1_000_000_000; // ₹100 crore, same as the database
export const MAX_DAYS = 367; // date_to − date_from ≤ 366 in the database = at most 367 days
export const MAX_NOTE = 300;

export type SpendForm = { channel: string; range: boolean; from: string; to: string; amount: string; note: string };
export type SpendPayload = { channel: OfflineChannel; date_from: string; date_to: string; amount: number; note: string | null };
export type FieldErrors = Partial<Record<"channel" | "from" | "to" | "amount" | "note", string>>;

const ISO = /^(\d{4})-(\d{2})-(\d{2})$/;
/** A real calendar date in YYYY-MM-DD (what <input type="date"> gives), years 2000–2100 like the database. */
export function isoDay(s: string): number | null {
  const m = ISO.exec(s.trim());
  if (!m) return null;
  const [y, mo, d] = [Number(m[1]), Number(m[2]), Number(m[3])];
  if (y < 2000 || y > 2100) return null;
  const t = Date.UTC(y, mo - 1, d);
  const back = new Date(t);
  if (back.getUTCFullYear() !== y || back.getUTCMonth() !== mo - 1 || back.getUTCDate() !== d) return null;
  return t / 86_400_000; // whole days since 1970
}

/** Days in a period, both ends counted (10–12 Dec = 3). */
export const daysIn = (from: string, to: string): number | null => {
  const a = isoDay(from), b = isoDay(to);
  return a === null || b === null || b < a ? null : b - a + 1;
};

/**
 * Checks the form like the database does and builds the request. One day: To = From. Amount: ₹ in rupees, 0 or more,
 * at most 2 decimals, "1,000" and "₹1000" accepted. The note is trimmed; empty = none.
 */
export function checkSpendForm(f: SpendForm): { ok: true; payload: SpendPayload } | { ok: false; errors: FieldErrors } {
  const errors: FieldErrors = {};
  const channel = OFFLINE_CHANNELS.find((c) => c.key === f.channel)?.key;
  if (!channel) errors.channel = "Pick School Connect or Education Fair.";

  const from = f.from.trim();
  const to = f.range ? f.to.trim() : from;
  if (!from) errors.from = f.range ? "Pick the first day." : "Pick the date.";
  else if (isoDay(from) === null) errors.from = "Pick a real date.";
  if (f.range && !errors.from) {
    if (!to) errors.to = "Pick the last day.";
    else if (isoDay(to) === null) errors.to = "Pick a real date.";
    else {
      const n = daysIn(from, to);
      if (n === null) errors.to = "The last day cannot be before the first day.";
      else if (n > MAX_DAYS) errors.to = `A period can be at most ${MAX_DAYS} days.`;
    }
  }

  const raw = f.amount.replace(/[,₹\s]/g, "");
  const amount = /^\d+(\.\d{1,2})?$/.test(raw) ? Number(raw) : NaN;
  if (!f.amount.trim()) errors.amount = "Enter the amount.";
  else if (!Number.isFinite(amount)) errors.amount = "Enter an amount in ₹, like 30000 or 1250.50.";
  else if (amount > MAX_AMOUNT) errors.amount = "The amount is too large.";

  const note = f.note.trim();
  if (note.length > MAX_NOTE) errors.note = `Keep the note under ${MAX_NOTE} characters.`;

  if (Object.keys(errors).length || !channel) return { ok: false, errors };
  return { ok: true, payload: { channel, date_from: from, date_to: to, amount, note: note || null } };
}

export type SpendEntry = { id: string; channel: OfflineChannel; from: string; to: string; amount: number; note: string | null };
export type SpendList = { rows: SpendEntry[]; totals: Record<OfflineChannel | "all", number> };

const amt = (v: unknown): number | null => {
  const n = typeof v === "number" ? v : typeof v === "string" && v.trim() !== "" ? Number(v) : NaN;
  return Number.isFinite(n) && n >= 0 ? n : null;
};

/** Reads growth_offline_spend_list. A row or total that makes no sense makes the whole answer unusable (null). */
export function parseSpendList(raw: unknown): SpendList | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const o = raw as Record<string, unknown>;
  if (!Array.isArray(o.rows) || !o.totals || typeof o.totals !== "object") return null;
  const rows: SpendEntry[] = [];
  for (const r of o.rows as unknown[]) {
    if (!r || typeof r !== "object") return null;
    const x = r as Record<string, unknown>;
    const channel = OFFLINE_CHANNELS.find((c) => c.key === x.channel)?.key;
    const amount = amt(x.amount);
    if (typeof x.id !== "string" || !channel || amount === null || typeof x.date_from !== "string" || typeof x.date_to !== "string"
        || daysIn(x.date_from, x.date_to) === null || (x.note !== null && x.note !== undefined && typeof x.note !== "string")) return null;
    rows.push({ id: x.id, channel, from: x.date_from, to: x.date_to, amount, note: (x.note as string | null | undefined) ?? null });
  }
  const t = o.totals as Record<string, unknown>;
  const sc = amt(t.school_connect), ef = amt(t.education_fair), all = amt(t.all);
  if (sc === null || ef === null || all === null) return null;
  return { rows, totals: { school_connect: sc, education_fair: ef, all } };
}

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
/** "5 Dec 2026", "10 – 12 Dec 2026", "25 Dec 2026 – 3 Jan 2027" (no time zone involved: the dates are calendar days). */
export function fmtPeriod(from: string, to: string): string {
  const p = (s: string) => { const m = ISO.exec(s); return m ? { y: m[1], m: MONTHS[Number(m[2]) - 1], d: String(Number(m[3])) } : null; };
  const a = p(from), b = p(to);
  if (!a || !b) return `${from} – ${to}`;
  if (from === to) return `${a.d} ${a.m} ${a.y}`;
  if (a.y === b.y && a.m === b.m) return `${a.d} – ${b.d} ${b.m} ${b.y}`;
  if (a.y === b.y) return `${a.d} ${a.m} – ${b.d} ${b.m} ${b.y}`;
  return `${a.d} ${a.m} ${a.y} – ${b.d} ${b.m} ${b.y}`;
}
