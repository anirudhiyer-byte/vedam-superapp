// Pure helpers for the Season Dashboard's "Online vs Offline" chart. No UI and no network, so they can be unit-tested.
// The counts come from growth_season_modes (migrations 0226, 0254): the database checks the admin and puts every student
// of the Total Leads / Paid Applications / Enrolments cards in exactly one of the nine buckets below. Nothing is stored.
// The spend row comes from growth_season_spend (0225, 0255): Online and Offline totals and the channels inside them.
// CPL / CPP per side (18 Dec 2026) = that side's spend ÷ that side's leads / paid, worked out here (no extra call).

import { costPer, fmtInr } from "./season-spend";

export type Mode = "online" | "offline";
export const STAGES = ["leads", "paid", "enrolled"] as const;
export type Stage = (typeof STAGES)[number];
export type StageCounts = Record<Stage, number>;

/** The nine buckets, in the order the database returns them and the chart lists them. */
export const MODE_BUCKETS = [
  { key: "influencer", mode: "online", label: "Influencer Marketing", hint: "Including Telegram" },
  { key: "paid_ads", mode: "online", label: "Paid Ads" },
  { key: "vedantu", mode: "online", label: "Vedantu" },
  { key: "other_products", mode: "online", label: "Other Products", hint: "Code Sprint, Bootcamp, PYQs, College Predictor" },
  { key: "organic", mode: "online", label: "Organic", hint: "Every other source and no source" },
  { key: "school_connect", mode: "offline", label: "School Connect" },
  { key: "education_fair", mode: "offline", label: "Education Fair" },
  { key: "consultant", mode: "offline", label: "Consultant" },
  { key: "other_offline", mode: "offline", label: "Other Offline", hint: "Offline brochure (vsatoffline)" },
] as const satisfies readonly { key: string; mode: Mode; label: string; hint?: string }[];
export type BucketKey = (typeof MODE_BUCKETS)[number]["key"];

export const STAGE_LABEL: Record<Stage, string> = { leads: "Total Leads", paid: "Paid Applications", enrolled: "Enrolments" };
export const MODE_LABEL: Record<Mode, string> = { online: "Online", offline: "Offline" };

export type ModeBucket = { key: BucketKey; mode: Mode; label: string; hint?: string } & StageCounts;
export type SeasonModes = {
  buckets: ModeBucket[];
  /** Online, Offline and both together, per stage. `all` equals the matching card. */
  totals: Record<Mode | "all", StageCounts>;
  /** Students counted as Offline only because of a BDM coupon or an Elevate payment (their source is not offline). */
  proof: StageCounts;
};

/** Whole numbers of 0 or more only (the database sends counts as JSON numbers). */
const count = (v: unknown): number | null => (typeof v === "number" && Number.isInteger(v) && v >= 0 ? v : null);

function stageCounts(o: unknown): StageCounts | null {
  if (!o || typeof o !== "object" || Array.isArray(o)) return null;
  const r = o as Record<string, unknown>;
  const leads = count(r.leads), paid = count(r.paid), enrolled = count(r.enrolled);
  if (leads === null || paid === null || enrolled === null) return null;
  return { leads, paid, enrolled };
}

/**
 * Reads the answer of growth_season_modes. All nine buckets must be there, each once, on the right side (online /
 * offline) and with real counts; anything else makes the whole answer unusable, so the chart says it could not be
 * loaded instead of drawing wrong bars.
 */
export function parseModes(raw: unknown): SeasonModes | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const o = raw as Record<string, unknown>;
  if (!Array.isArray(o.buckets) || o.buckets.length !== MODE_BUCKETS.length) return null;
  const proof = stageCounts(o.proof);
  if (!proof) return null;

  const zero = (): StageCounts => ({ leads: 0, paid: 0, enrolled: 0 });
  const totals = { online: zero(), offline: zero(), all: zero() };
  const buckets: ModeBucket[] = [];
  for (const def of MODE_BUCKETS) {
    const hits = (o.buckets as unknown[]).filter((b) => !!b && typeof b === "object" && (b as Record<string, unknown>).bucket === def.key);
    if (hits.length !== 1) return null;
    const row = hits[0] as Record<string, unknown>;
    const c = stageCounts(row);
    if (!c || row.mode !== def.mode) return null;
    buckets.push({ ...def, ...c });
    for (const s of STAGES) { totals[def.mode][s] += c[s]; totals.all[s] += c[s]; }
  }
  // the proof students are part of Offline, so there can never be more of them than Offline students
  for (const s of STAGES) if (proof[s] > totals.offline[s]) return null;
  return { buckets, totals, proof };
}

/** part ÷ whole × 100, or null (shown as "—") when the whole is 0 or a number is bad. */
export function sharePct(part: number, whole: number): number | null {
  if (count(part) === null || count(whole) === null || whole === 0 || part > whole) return null;
  return (part / whole) * 100;
}

/**
 * Widths (in %) of the Online and Offline parts of a stage's bar. They always add up to 100; a side with students
 * never gets less than `min`, so a small side stays visible. null when the stage has no students (an empty bar).
 */
export function barWidths(online: number, offline: number, min = 4): { online: number; offline: number } | null {
  if (count(online) === null || count(offline) === null) return null;
  const total = online + offline;
  if (total === 0) return null;
  if (online === 0) return { online: 0, offline: 100 };
  if (offline === 0) return { online: 100, offline: 0 };
  const on = Math.min(100 - min, Math.max(min, (online / total) * 100));
  return { online: on, offline: 100 - on };
}

/** The line under the chart about students counted by coupon / Elevate payment; null when there are none. */
export function proofNote(p: StageCounts): string | null {
  if (p.leads === 0 && p.paid === 0 && p.enrolled === 0) return null;
  const f = (n: number) => n.toLocaleString("en-IN");
  return `Offline includes ${f(p.leads)} leads, ${f(p.paid)} paid and ${f(p.enrolled)} enrolments counted by a BDM coupon or an Elevate payment (their UTM source is not an offline one).`;
}

/**
 * Widths (in %) of the two sides of a butterfly row: each side is measured against the larger side of the same row, so
 * the larger one is 100% and the rows are never compared with each other (₹ and student counts differ in scale).
 * A side above 0 never gets less than `min`, so it stays visible. null when both sides are 0 or a number is bad.
 */
export function sideWidths(online: number, offline: number, min = 2): { online: number; offline: number } | null {
  const ok = (n: number) => typeof n === "number" && Number.isFinite(n) && n >= 0;
  if (!ok(online) || !ok(offline)) return null;
  const max = Math.max(online, offline);
  if (max === 0) return null;
  const w = (n: number) => (n === 0 ? 0 : Math.max(min, (n / max) * 100));
  return { online: w(online), offline: w(offline) };
}

// ═══════════════════════════════ the Spend row (growth_season_spend, 0255) ═══════════════════════════════

export type SpendPart = { key: string; label: string; hint?: string; amount: number };
export type ModeSpend = { online: number; offline: number; parts: Record<Mode, SpendPart[]> };

/** The channels inside each side of the Spend row, in the order they are listed. `manual` = filled by hand (0255). */
export const SPEND_PARTS = [
  { key: "ads", mode: "online", label: "Paid Ads", from: "by_channel" },
  { key: "influencers", mode: "online", label: "Influencer Marketing", from: "by_channel" },
  { key: "telegram", mode: "online", label: "Telegram", hint: "Part of Influencer Marketing", from: "by_channel" },
  { key: "vedantu", mode: "online", label: "Vedantu", from: "by_channel" },
  { key: "consultants", mode: "offline", label: "Consultant", from: "by_channel" },
  { key: "school_connect", mode: "offline", label: "School Connect", hint: "Filled by hand", from: "manual" },
  { key: "education_fair", mode: "offline", label: "Education Fair", hint: "Filled by hand", from: "manual" },
] as const satisfies readonly { key: string; mode: Mode; label: string; hint?: string; from: "by_channel" | "manual" }[];

const money = (v: unknown): number | null => {
  const n = typeof v === "number" ? v : typeof v === "string" && v.trim() !== "" ? Number(v) : NaN;
  return Number.isFinite(n) && n >= 0 ? n : null;
};
const obj = (v: unknown): Record<string, unknown> | null => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null);
/** Same amount to the paisa (the database rounds each channel to 2 decimals, so their sums can differ by a float hair). */
const samePaisa = (a: number, b: number) => Math.abs(a - b) < 0.005;

/**
 * Reads the Online / Offline part of growth_season_spend's answer. Every channel must be a real amount of 0 or more, and
 * the database's by_mode totals must equal their channels added up (and spend = online + offline); otherwise null, and
 * the Spend row says it could not be loaded instead of showing a wrong ₹. An answer from before 0255 (no manual /
 * by_mode) is also null.
 */
export function parseModeSpend(raw: unknown): ModeSpend | null {
  const o = obj(raw);
  if (!o) return null;
  const src = { by_channel: obj(o.by_channel), manual: obj(o.manual) };
  const byMode = obj(o.by_mode);
  const spend = money(o.spend);
  if (!src.by_channel || !src.manual || !byMode || spend === null) return null;
  const online = money(byMode.online), offline = money(byMode.offline);
  if (online === null || offline === null) return null;

  const parts: Record<Mode, SpendPart[]> = { online: [], offline: [] };
  const sum: Record<Mode, number> = { online: 0, offline: 0 };
  for (const d of SPEND_PARTS) {
    const amount = money(src[d.from]![d.key]);
    if (amount === null) return null;
    parts[d.mode].push({ key: d.key, label: d.label, ...("hint" in d ? { hint: d.hint } : {}), amount });
    sum[d.mode] += amount;
  }
  if (!samePaisa(sum.online, online) || !samePaisa(sum.offline, offline) || !samePaisa(online + offline, spend)) return null;
  return { online, offline, parts };
}

// ═══════════════════════ CPL / CPP per side (Ranita Ma'am, 18 Dec 2026; no CPE on purpose) ═══════════════════════

/** The cost line under the Leads and Paid rows: that side's spend ÷ that side's count. Enrolled gets none (owner). */
export const MODE_COST = {
  leads: { tag: "CPL", full: "Cost per lead" },
  paid: { tag: "CPP", full: "Cost per paid application" },
} as const satisfies Partial<Record<Stage, { tag: string; full: string }>>;
export type CostStage = keyof typeof MODE_COST;

/**
 * Online CPL = Online spend ÷ Online leads, Offline CPP = Offline spend ÷ Offline paid, and so on: each side only with
 * itself, the same spend the Spend row shows and the same students the Leads / Paid rows count. A side is null (shown
 * as "—") when its count is 0 or a number is bad (costPer's rule, same as the CPL / CPP under the cards).
 */
export function modeCost(spend: Pick<ModeSpend, "online" | "offline">, counts: Record<Mode, StageCounts>, stage: CostStage): Record<Mode, number | null> {
  return { online: costPer(spend.online, counts.online[stage]), offline: costPer(spend.offline, counts.offline[stage]) };
}

/**
 * The text of the cost line per side. "…" while EITHER the spend or the counts are still loading: on a campaign or date
 * change the old counts stay on screen (dimmed) until the new ones arrive, and the new spend may arrive first, so
 * dividing then would flash a wrong number (new spend ÷ old counts; staging check 18 Dec 2026). "—" when there is no
 * cost (the spend failed, or the side has 0 students).
 */
export function costText(cost: Record<Mode, number | null> | null, waiting: boolean): Record<Mode, string> {
  const t = (m: Mode) => (waiting ? "…" : cost ? fmtInr(cost[m]) : "—");
  return { online: t("online"), offline: t("offline") };
}
