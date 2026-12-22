/**
 * Season Dashboard → Paid Applications card → "Slot selected" (0273). The database (growth_season_slot_apps) counts the
 * card's paid students who reached the funnel's "VSAT Slot selected" step and returns their VSAT Applications ids;
 * this file only checks that answer, decides whether the link can open, and words the banner VSAT Applications shows.
 */
import { fmtDayMonYear } from "./spend-rule";

/** vsat__grid accepts at most this many application_ids. */
export const SLOT_IDS_MAX = 5000;

export type SlotApps = {
  from: string; to: string; campaign: string | null; locked: boolean;
  students: number; applications: number; application_ids: string[] | null; too_many: boolean;
};

/** What VSAT Applications needs to open on exactly these students. ids is never empty. */
export type AppsPreset = { ids: string[]; label: string; students: number };

const isNum = (v: unknown): v is number => typeof v === "number" && Number.isFinite(v) && v >= 0;

/** The RPC answer, checked; null when it is not the expected shape (the link then stays hidden). */
export function parseSlotApps(raw: unknown): SlotApps | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const r = raw as Record<string, unknown>;
  if (typeof r.from !== "string" || typeof r.to !== "string" || !isNum(r.students) || !isNum(r.applications)) return null;
  let ids: string[] | null = null;
  if (Array.isArray(r.application_ids)) {
    if (!r.application_ids.every((x) => typeof x === "string" && x.length > 0 && x.length <= 64)) return null;
    ids = r.application_ids as string[];
  } else if (r.application_ids !== null && r.application_ids !== undefined) return null;
  return {
    from: r.from, to: r.to, campaign: typeof r.campaign === "string" && r.campaign ? r.campaign : null, locked: r.locked === true,
    students: r.students, applications: r.applications, application_ids: ids, too_many: r.too_many === true,
  };
}

/** "Paid 3 Dec 2026 – 22 Dec 2026 (VSAT 2) · slot selected" */
export function slotLabel(s: Pick<SlotApps, "from" | "to" | "campaign">): string {
  return `Paid ${fmtDayMonYear(s.from)} – ${fmtDayMonYear(s.to)}${s.campaign ? ` (${s.campaign})` : ""} · slot selected`;
}

/**
 * Whether "Slot selected" can open VSAT Applications, and the preset it opens with. Closed when nobody picked a slot,
 * when there are more ids than the grid takes, or when the list is empty: an empty application_ids list means
 * "no filter" to vsat__grid, so it must never be sent.
 */
export function slotLink(s: SlotApps | null): { open: true; preset: AppsPreset } | { open: false; why: string } {
  if (!s) return { open: false, why: "Not loaded yet." };
  if (s.too_many || (s.application_ids !== null && s.application_ids.length > SLOT_IDS_MAX))
    return { open: false, why: `More than ${SLOT_IDS_MAX.toLocaleString("en-IN")} students: pick a shorter window.` };
  if (s.students === 0 || !s.application_ids || s.application_ids.length === 0) return { open: false, why: "No paid student in this window has picked a slot yet." };
  return { open: true, preset: { ids: s.application_ids, label: slotLabel(s), students: s.students } };
}

/** Add the preset to a vsat_grid_list / export request. A selection inside the list still wins (it is a subset). */
export function withPreset(p: Record<string, unknown>, preset: AppsPreset | null | undefined): Record<string, unknown> {
  if (!preset || preset.ids.length === 0) return p;
  if (Array.isArray(p.application_ids) && p.application_ids.length > 0) return p;
  return { ...p, application_ids: preset.ids };
}
