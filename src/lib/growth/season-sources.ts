// Growth → Season Dashboard → "Leads by campaign source".
// The numbers come from growth_season_sources (migration 0196): admin only, checked in the database, and the same
// leads as the Total Leads card, so all sources together always equal the card. This file only shapes them for the
// chart (pure functions, unit-tested in season-sources.test.ts).

export type SourceRow = { source: string | null; leads: number };
export type SourcesResult = {
  total: number;
  sources: SourceRow[]; // largest first; source null = no campaign source
  rest: { sources: number; leads: number }; // beyond the 100 rows the database sends
  from: string | null;
  to: string | null;
  locked: boolean;
  campaign: string | null;
};

export type SliceKind = "source" | "other" | "none";
export type Slice = {
  key: string;
  label: string;
  source: string | null; // the source to filter the Total Leads list by (only for kind "source")
  leads: number;
  pct: number; // share of the total, one decimal
  kind: SliceKind;
  members: number; // how many sources are inside (1 for a single source)
  color: string;
};

/** Named slices in the donut; the rest go into "Other". */
export const DONUT_TOP = 6;
export const SLICE_COLORS = ["#8A18FF", "#fb923c", "#00CFE5", "#E80074", "#34d399", "#facc15"] as const;
export const OTHER_COLOR = "#64748b";
export const NONE_COLOR = "#334155";
export const NONE_LABEL = "No source";

const KNOWN: Record<string, string> = {
  whatsapp: "WhatsApp",
  youtube: "YouTube",
  linkedin: "LinkedIn",
  "school connect": "School Connect",
  schoolconnect: "School Connect",
};

/** A readable name for a raw source ("vedam_website" → "Vedam Website"). The raw value is still shown in tooltips. */
export function sourceLabel(source: string | null): string {
  if (source === null || source.trim() === "") return NONE_LABEL;
  const s = source.trim().toLowerCase();
  if (KNOWN[s]) return KNOWN[s];
  return s
    .replace(/[_-]+/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .split(" ")
    .map((w) => (w ? w[0].toUpperCase() + w.slice(1) : w))
    .join(" ");
}

/** Share of the total with one decimal; 0 when the total is 0. */
export function pct(n: number, total: number): number {
  if (!(total > 0) || !(n > 0)) return 0;
  return Math.round((n / total) * 1000) / 10;
}

function safeRows(r: SourcesResult): SourceRow[] {
  return (r.sources ?? []).filter((s) => s && Number.isFinite(s.leads) && s.leads > 0);
}

/**
 * Slices for the donut: the `top` largest named sources, then "Other" (every other named source, plus anything
 * beyond the database's 100 rows), then "No source". The slices always add up to the total.
 */
export function buildSlices(r: SourcesResult, top = DONUT_TOP): Slice[] {
  const rows = safeRows(r);
  const named = rows.filter((s) => s.source !== null);
  const none = rows.filter((s) => s.source === null).reduce((a, s) => a + s.leads, 0);
  const total = r.total;
  const head = named.slice(0, Math.max(0, top));
  const tail = named.slice(Math.max(0, top));
  const restLeads = Math.max(0, r.rest?.leads ?? 0);
  const restSources = Math.max(0, r.rest?.sources ?? 0);
  const otherLeads = tail.reduce((a, s) => a + s.leads, 0) + restLeads;
  const otherMembers = tail.length + restSources;

  const out: Slice[] = head.map((s, i) => ({
    key: `s:${s.source}`,
    label: sourceLabel(s.source),
    source: s.source,
    leads: s.leads,
    pct: pct(s.leads, total),
    kind: "source",
    members: 1,
    color: SLICE_COLORS[i % SLICE_COLORS.length],
  }));
  if (otherLeads > 0) {
    out.push({ key: "other", label: `Other (${otherMembers})`, source: null, leads: otherLeads, pct: pct(otherLeads, total), kind: "other", members: otherMembers, color: OTHER_COLOR });
  }
  if (none > 0) {
    out.push({ key: "none", label: NONE_LABEL, source: null, leads: none, pct: pct(none, total), kind: "none", members: 1, color: NONE_COLOR });
  }
  return out;
}

/**
 * Rows for the ranked list next to the donut: every named source (largest first, coloured like its slice; sources that
 * are inside "Other" in the donut get the Other colour), then sources beyond the 100 rows as one line, then "No source".
 */
export function buildRanking(r: SourcesResult, top = DONUT_TOP): Slice[] {
  const rows = safeRows(r);
  const total = r.total;
  const named = rows.filter((s) => s.source !== null);
  const none = rows.filter((s) => s.source === null).reduce((a, s) => a + s.leads, 0);
  const out: Slice[] = named.map((s, i) => ({
    key: `s:${s.source}`,
    label: sourceLabel(s.source),
    source: s.source,
    leads: s.leads,
    pct: pct(s.leads, total),
    kind: "source",
    members: 1,
    color: i < top ? SLICE_COLORS[i % SLICE_COLORS.length] : OTHER_COLOR,
  }));
  const restLeads = Math.max(0, r.rest?.leads ?? 0);
  if (restLeads > 0) {
    const n = Math.max(0, r.rest?.sources ?? 0);
    out.push({ key: "rest", label: `${n} more source${n === 1 ? "" : "s"}`, source: null, leads: restLeads, pct: pct(restLeads, total), kind: "other", members: n, color: OTHER_COLOR });
  }
  if (none > 0) out.push({ key: "none", label: NONE_LABEL, source: null, leads: none, pct: pct(none, total), kind: "none", members: 1, color: NONE_COLOR });
  return out;
}

/** The Total Leads list filter for one source (the list's campaign_source column). */
export const SOURCE_FILTER_COL = "campaign_source";
