// Growth → Season Dashboard → "Paid by application source" donut + list (next to the "Leads by campaign source" donut).
// Numbers come from growth_season_source_paid (migration 0199): admin only, checked in the database.
//   leads per source = the donut's numbers (same grouping as growth_season_sources, 0196)
//   paid per source  = the Paid Applications card split by the Paid list's campaign_source column, so all bars
//                      together = the Paid card, and a bar's paid = the Paid list filtered to that source.
// The bars use the donut's slices: the same top sources, keys, labels, colours and order, then "Other" and
// "No source". Each bar shows its paid count and its share of the Paid card.
// No paid ÷ leads rate per source: the donut counts a lead under lead_manager.utm_source, the Paid list under the
// application's primary_utm_source, and on production these differ for about half of the paid leads (3 Dec 2026:
// 37 of 77), so a per-source rate would mix two different sources. A note says how many differ.
// Pure functions only, unit-tested in season-paid.test.ts.

import { DONUT_TOP, NONE_COLOR, NONE_LABEL, OTHER_COLOR, SLICE_COLORS, sourceLabel } from "./season-sources";

export type PaidSourceRow = { source: string | null; leads: number; paid: number };
export type PaidResult = {
  total_leads: number;
  total_paid: number;
  sources: PaidSourceRow[]; // donut order (leads desc, name); every source with paid is included
  rest: { sources: number; leads: number }; // sources with leads but no paid beyond the first 100
  paid_outside_window: number; // paid leads who signed up before / after the leads window
  paid_source_differs: number; // paid leads whose list source is not their lead's utm_source
  from: string | null;
  to: string | null;
  locked: boolean;
  campaign: string | null;
};

export type PaidBarKind = "source" | "other" | "none";
export type PaidBar = {
  key: string; // the same key as the donut slice ("s:<source>", "other", "none") so hover can be shared
  label: string;
  source: string | null; // the Paid list filter value (only for kind "source")
  leads: number;
  paid: number;
  share: number; // this bar's part of the Paid card, in % (one decimal); 0 when nothing is paid
  kind: PaidBarKind;
  members: number;
  color: string;
  clickable: boolean;
  why: string; // why a bar cannot be clicked (tooltip), "" when it can
};

const n = (v: unknown) => (typeof v === "number" && Number.isFinite(v) && v > 0 ? v : 0);

/** paid ÷ all paid × 100 (one decimal); 0 when nothing is paid. */
export function share(paid: number, totalPaid: number): number {
  if (!(totalPaid > 0)) return 0;
  return Math.round((n(paid) / totalPaid) * 1000) / 10;
}

/** "12.5%" (same look as fmtPct in the other dashboards). */
export const fmtShare = (v: number) => `${v.toFixed(1)}%`;

/**
 * The bars, in the donut's slices: the `top` named sources that have leads (same order and colours as the donut),
 * then "Other" (every other named source, including sources that only have paid), then "No source".
 * All bars' paid always add up to total_paid.
 */
export function buildPaidBars(r: PaidResult, top = DONUT_TOP): PaidBar[] {
  const rows = (r.sources ?? []).filter((s) => s && (n(s.leads) > 0 || n(s.paid) > 0));
  const named = rows.filter((s) => s.source !== null);
  const withLeads = named.filter((s) => n(s.leads) > 0);
  const head = withLeads.slice(0, Math.max(0, top));
  const headSet = new Set(head.map((s) => s.source));
  const tail = named.filter((s) => !headSet.has(s.source));
  const none = rows.filter((s) => s.source === null);
  const paidSources = named.filter((s) => n(s.paid) > 0).map((s) => s.source as string);
  const total = n(r.total_paid);

  const out: PaidBar[] = head.map((s, i) => {
    const src = s.source as string;
    const clash = paidSources.find((o) => o !== src && o.includes(src));
    const can = n(s.paid) > 0 && !clash;
    return {
      key: `s:${src}`,
      label: sourceLabel(src),
      source: src,
      leads: n(s.leads),
      paid: n(s.paid),
      share: share(n(s.paid), total),
      kind: "source",
      members: 1,
      color: SLICE_COLORS[i % SLICE_COLORS.length],
      clickable: can,
      why: can ? "" : n(s.paid) === 0 ? "No paid applications from this source in this window."
        : `The list filter would also include "${clash}", so it is not opened from here. Use the Paid Applications card and its campaign_source filter.`,
    };
  });
  const oLeads = tail.reduce((a, s) => a + n(s.leads), 0) + n(r.rest?.leads);
  const oPaid = tail.reduce((a, s) => a + n(s.paid), 0);
  const oMembers = tail.length + n(r.rest?.sources);
  if (oLeads > 0 || oPaid > 0) {
    out.push({ key: "other", label: `Other (${oMembers})`, source: null, leads: oLeads, paid: oPaid, share: share(oPaid, total), kind: "other",
      members: oMembers, color: OTHER_COLOR, clickable: false, why: "Many small sources together; open the Paid Applications card to see them." });
  }
  const nLeads = none.reduce((a, s) => a + n(s.leads), 0);
  const nPaid = none.reduce((a, s) => a + n(s.paid), 0);
  if (nLeads > 0 || nPaid > 0) {
    out.push({ key: "none", label: NONE_LABEL, source: null, leads: nLeads, paid: nPaid, share: share(nPaid, total), kind: "none",
      members: 1, color: NONE_COLOR, clickable: false, why: "Paid applications without a campaign source; search the Paid list for them instead." });
  }
  return out;
}

export type PaidArc = { key: string; color: string; part: number; clickable: boolean };

/**
 * The paid donut's slices: one per bar that has paid, in the bars' order and colours, each with its part of all paid
 * (0..1). Bars with no paid get no slice (they stay in the list with 0). Empty when nothing is paid.
 */
export function paidArcs(bars: PaidBar[]): PaidArc[] {
  const total = bars.reduce((a, b) => a + n(b.paid), 0);
  if (total === 0) return [];
  return bars.filter((b) => n(b.paid) > 0).map((b) => ({ key: b.key, color: b.color, part: n(b.paid) / total, clickable: b.clickable }));
}

/** The bar a hover key belongs to: a donut list row of a small source ("s:x" not shown as a bar) highlights "Other". */
export function barKeyFor(hover: string | null, bars: PaidBar[]): string | null {
  if (!hover) return null;
  if (bars.some((b) => b.key === hover)) return hover;
  if (hover === "rest" || hover.startsWith("s:")) return bars.some((b) => b.key === "other") ? "other" : null;
  return null;
}

/**
 * The plain-words note under the bars when paid leads have a different source on their lead (the donut) than on
 * their application (these bars); null when none differ.
 */
export function sourceNote(r: PaidResult): string | null {
  const d = n(r.paid_source_differs);
  if (d === 0) return null;
  return `${d.toLocaleString("en-IN")} of ${n(r.total_paid).toLocaleString("en-IN")} paid have a different source on their lead (the leads donut) than on their application (this donut), so the two charts are not a conversion rate.`;
}
