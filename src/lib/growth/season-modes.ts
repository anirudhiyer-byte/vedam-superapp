// Pure helpers for the Season Dashboard's "Online vs Offline" chart. No UI and no network, so they can be unit-tested.
// The counts come from growth_season_modes (migration 0226): the database checks the admin and puts every student of
// the Total Leads / Paid Applications / Enrolments cards in exactly one of the eight buckets below. Nothing is stored.

export type Mode = "online" | "offline";
export const STAGES = ["leads", "paid", "enrolled"] as const;
export type Stage = (typeof STAGES)[number];
export type StageCounts = Record<Stage, number>;

/** The eight buckets, in the order the database returns them and the chart lists them. */
export const MODE_BUCKETS = [
  { key: "influencer", mode: "online", label: "Influencer Marketing" },
  { key: "paid_ads", mode: "online", label: "Paid Ads" },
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
 * Reads the answer of growth_season_modes. All eight buckets must be there, each once, on the right side (online /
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
