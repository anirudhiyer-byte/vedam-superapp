/**
 * Growth → School Connect Channel → Listing (migration 0144) · pure helpers.
 *
 * The database (growth_sc_list) returns the rows, their live attribution and the column list, and checks every value on
 * save. Unlike Vedantu, the School Connect funnel starts at Vedam One SIGN-UPS, so each row carries a 5-step funnel:
 *   Sign-ups → VSAT Leads → Applications → Payments → Enrolments
 * each with an In Window value (sign-ups whose day falls in the VSAT that holds the Live Date) and an All Time value.
 * These helpers only filter, sort, add up, format and convert:
 *   • Campaign = the VSAT whose dates hold the Live Date (worked out by the database, never typed)
 *   • Serial No is a counter (1…N) in Live Date order, not a stored value
 *   • KPI cards follow the filtered rows with the Performance rule: distinct UTM links + all-time totals once per UTM
 *   • Coupon (migration 0222): a typed Coupon Code and two worked-out counts, Applications (Coupon) and Enrollments
 *     (Coupon) = students who paid the VSAT fee with that coupon and are not already counted by UTM (as Consultants)
 *   • BDM coupon (migration 0224): a row with no typed coupon shows its BDM's codes from Exam Center → Coupons
 *     (coupon_auto, worked out by the database from the row's UTM campaign); the two counts are then the students of
 *     this row's UTM link who paid with one of those codes. The typed coupon, when there is one, wins.
 */
import { tokenizeCsv } from "@/components/admin/communication/lib/csv-identifiers";
import { CSV_MAX_ROWS, csvCell, fmtDate, splitTerms, type ConsColumn } from "./consultants";
import { perfKpis } from "./schoolconnect-perf";

export { CSV_MAX_ROWS, colKeyOf, fmtDate } from "./consultants";

export type ScColumn = ConsColumn;
export type ScRow = {
  id: string; channel: string; live_link: string | null; utm_link: string; live_date: string;
  campaign_id: string | null; campaign: string | null; notes: string | null;
  extra: Record<string, string>; created_at: string; updated_at: string; deleted_at: string | null; utm_key: string | null;
  signups: number; leads: number; applications: number; payments: number; enrollments: number;
  signups_all: number; leads_all: number; applications_all: number; payments_all: number; enrollments_all: number;
  /** 0222. Optional so the Performance helpers (which never read them) and older payloads still fit; missing = none / 0. */
  coupon_code?: string | null; apps_coupon?: number; enr_coupon?: number;
  /** 0224. The row's BDM coupon codes ("A500, A750"), only when no coupon is typed; missing = none. */
  coupon_auto?: string | null;
};
export type ScList = { rows: ScRow[]; counts: { active: number; trash: number }; columns: ScColumn[] };

/** Columns the team can type (row dialog, bulk update, CSV). Serial No, Campaign and the funnel counts are worked out. */
export const EDITABLE_STD = ["channel", "live_link", "utm_link", "live_date", "notes", "coupon_code"] as const;
export const isSystem = (c: ScColumn) => c.standard;
/** A column can be dragged unless it is worked out (Serial No, Campaign, the funnel counts) or hidden. */
export const isDraggable = (c: ScColumn) => !c.hidden && c.type !== "computed";

/** The funnel count columns, each shown with a "via UTM" note in the listing. */
export const FUNNEL_KEYS = new Set([
  "signups", "leads", "applications", "payments", "enrollments",
  "signups_all", "leads_all", "applications_all", "payments_all", "enrollments_all",
]);
/** The coupon count columns (0222), each shown with a "via coupon" note when the row has a coupon. */
export const COUPON_KEYS = new Set(["apps_coupon", "enr_coupon"]);

const num = (v: unknown) => (Number.isFinite(Number(v)) ? Number(v) : 0);

/** The coupon a row shows: the typed one, else its BDM's codes (0224); null when neither. */
export function couponOf(r: ScRow): string | null {
  const typed = r.coupon_code?.trim();
  if (typed) return r.coupon_code ?? null;
  const auto = r.coupon_auto?.trim();
  return auto ? auto : null;
}

/** Serial No: a counter in Live Date order, oldest first (ties keep the list order). Not affected by sorts or filters. */
export function serialsOf(rows: ScRow[]): Map<string, number> {
  const order = rows.map((r, i) => ({ id: r.id, d: r.live_date ?? "", i }));
  order.sort((a, b) => (a.d === b.d ? a.i - b.i : a.d < b.d ? -1 : 1));
  return new Map(order.map((o, n) => [o.id, n + 1]));
}

/** The value of a column for a row (standard, computed or added). */
export function valueOf(r: ScRow, key: string, serial?: number): string | number | null {
  switch (key) {
    case "serial_no": return serial ?? null;
    case "campaign": return r.campaign ?? null;
    case "signups": case "leads": case "applications": case "payments": case "enrollments":
    case "signups_all": case "leads_all": case "applications_all": case "payments_all": case "enrollments_all":
      return num(r[key]);
    case "apps_coupon": case "enr_coupon": return num(r[key]);
    case "channel": case "live_link": case "utm_link": case "live_date": case "notes": case "coupon_code": return r[key] ?? null;
    default: {
      const v = r.extra?.[key];
      return v === undefined || v === "" ? null : v;
    }
  }
}

// ───────────────────────────── search / filters / sort ─────────────────────────────

export type Filters = { q: string; campaign: string; channel: string };
export const NO_FILTERS: Filters = { q: "", campaign: "", channel: "" };
export const anyFilter = (f: Filters) => !!(f.q || f.campaign || f.channel);

/** Search fields: channel, campaign, UTM, live link, coupon. Comma = any of several terms. Campaign and Channel dropdowns narrow further. */
export function filterRows(rows: ScRow[], f: Filters): ScRow[] {
  const terms = splitTerms(f.q);
  return rows.filter((r) => {
    if (f.campaign && r.campaign !== f.campaign) return false;
    if (f.channel && r.channel !== f.channel) return false;
    if (!terms.length) return true;
    const hay = [r.channel, r.campaign, r.utm_link, r.live_link, couponOf(r)].map((v) => (v == null ? "" : String(v).toLowerCase()));
    return terms.some((t) => hay.some((h) => h.includes(t)));
  });
}

/** The values in the Campaign / Channel dropdowns: those that exist in the rows, A → Z. */
export function optionsOf(rows: ScRow[], key: "campaign" | "channel"): string[] {
  const seen = new Set<string>();
  for (const r of rows) { const v = r[key]; if (typeof v === "string" && v.trim()) seen.add(v.trim()); }
  return [...seen].sort((a, b) => a.localeCompare(b));
}

export type Sort = { key: string; dir: "asc" | "desc" } | null;
/** Header click: none → ascending → descending → none. */
export function nextSort(s: Sort, key: string): Sort {
  if (!s || s.key !== key) return { key, dir: "asc" };
  return s.dir === "asc" ? { key, dir: "desc" } : null;
}
export function sortRows(rows: ScRow[], s: Sort, serials: Map<string, number>): ScRow[] {
  if (!s) return rows;
  const d = s.dir === "asc" ? 1 : -1;
  return [...rows].sort((a, b) => {
    const x = s.key === "coupon_code" ? couponOf(a) : valueOf(a, s.key, serials.get(a.id));
    const y = s.key === "coupon_code" ? couponOf(b) : valueOf(b, s.key, serials.get(b.id));
    if (x == null && y == null) return 0;
    if (x == null) return 1;
    if (y == null) return -1;
    const c = typeof x === "number" && typeof y === "number" ? x - y : String(x).localeCompare(String(y), "en-IN", { numeric: true, sensitivity: "base" });
    return c * d;
  });
}

// ───────────────────────────── KPI cards (School Connect Listing) ─────────────────────────────

export type ScKpis = { touchpoints: number; signups: number; leads: number; applications: number; payments: number; enrollments: number };
/**
 * Cards follow the Performance rule (perfKpis), so the two pages always show the same totals:
 * Touchpoints = distinct UTM links; All Time = each UTM key counted once. The auto rows (0205) give a UTM one row per
 * VSAT, and those rows carry the same all-time people, so adding them up would count those people twice.
 */
export function kpis(rows: ScRow[]): ScKpis {
  const p = perfKpis(rows);
  return {
    touchpoints: p.touchpoints, signups: p.signupsAll, leads: p.leadsAll,
    applications: p.appsAll, payments: p.payAll, enrollments: p.enrollments,
  };
}

// ───────────────────────────── formatting ─────────────────────────────

export const fmtInt = (v: number | null | undefined) => (v == null || !Number.isFinite(Number(v)) ? "—" : Math.round(Number(v)).toLocaleString("en-IN"));

/** Text in a cell (links and the via-UTM counts are drawn by the page). */
export function cellText(c: ScColumn, v: string | number | null): string {
  if (v === null || v === "") return "—";
  if (c.key === "serial_no") return String(v);
  if (c.type === "number" || c.type === "computed") return Number.isFinite(Number(v)) ? Number(v).toLocaleString("en-IN") : String(v);
  if (c.type === "date") return fmtDate(String(v));
  return String(v);
}

// ───────────────────────────── CSV export ─────────────────────────────

export function toCsv(rows: ScRow[], columns: ScColumn[], serials: Map<string, number>): string {
  const known = new Set(columns.map((c) => c.key));
  const extraKeys = [...new Set(rows.flatMap((r) => Object.keys(r.extra ?? {})))].filter((k) => !known.has(k)).sort();
  const head = [...columns.map((c) => c.label), ...extraKeys];
  const lines = [head.map(csvCell).join(",")];
  for (const r of rows) lines.push([...columns.map((c) => valueOf(r, c.key, serials.get(r.id))), ...extraKeys.map((k) => r.extra?.[k] ?? null)].map(csvCell).join(","));
  return lines.join("\r\n");
}

// ───────────────────────────── CSV upload ─────────────────────────────

const norm = (h: string) => h.trim().toLowerCase().replace(/[_\-.()*#:]+/g, " ").replace(/\s+/g, " ").trim();
const ALIASES: Record<string, string> = {
  "channel": "channel", "channel name": "channel", "school": "channel", "drive": "channel", "name": "channel",
  "live link": "live_link", "live url": "live_link", "page link": "live_link", "page url": "live_link",
  "utm": "utm_link", "utm link": "utm_link", "utm url": "utm_link", "link": "utm_link", "url": "utm_link",
  "live date": "live_date", "date": "live_date", "event date": "live_date",
  "notes": "notes", "note": "notes", "remarks": "notes",
  "coupon": "coupon_code", "coupon code": "coupon_code", "discount coupon": "coupon_code",
};
export type CsvParsed = { headers: string[]; records: string[][]; guess: string[] };
export const importTargets = (columns: ScColumn[]) => columns.filter((c) => c.type !== "computed");

export function parseCsv(text: string, columns: ScColumn[]): { ok: true; data: CsvParsed } | { ok: false; error: string } {
  const tok = tokenizeCsv(text);
  if (!Array.isArray(tok)) return { ok: false, error: tok.error };
  const recs = tok.filter((r) => r.some((c) => c.trim() !== ""));
  if (!recs.length || recs[0].every((h) => !h.trim())) return { ok: false, error: "No headers detected. First row must contain column names." };
  if (recs.length < 2) return { ok: false, error: "No data rows found." };
  if (recs.length - 1 > CSV_MAX_ROWS) return { ok: false, error: `The file has ${recs.length - 1} rows. Upload at most ${CSV_MAX_ROWS} at a time.` };
  const target = importTargets(columns);
  const byLabel = new Map(target.map((c) => [norm(c.label), c.key]));
  const used = new Set<string>();
  const guess = recs[0].map((h) => {
    const n = norm(h);
    const k = byLabel.get(n) ?? ALIASES[n] ?? (target.some((c) => c.key === n.replace(/ /g, "_")) ? n.replace(/ /g, "_") : "");
    if (!k || used.has(k)) return "";
    used.add(k);
    return k;
  });
  return { ok: true, data: { headers: recs[0].map((h) => h.trim()), records: recs.slice(1), guess } };
}

export function mapRecords(p: CsvParsed, mapping: string[], columns: ScColumn[]): Record<string, unknown>[] {
  const custom = new Set(columns.filter((c) => !c.standard).map((c) => c.key));
  return p.records.map((rec) => {
    const out: Record<string, unknown> = {};
    const extra: Record<string, string> = {};
    mapping.forEach((k, i) => {
      if (!k) return;
      const v = (rec[i] ?? "").trim();
      if (!v) return;
      if (custom.has(k)) extra[k] = v; else out[k] = v;
    });
    if (Object.keys(extra).length) out.extra = extra;
    return out;
  });
}

/**
 * Mapping problems to fix before uploading. Matching needs UTM Link (and uses Live Date's VSAT when the file has it).
 * Update mode can be a file with only UTM Link + the columns to change; Add mode needs every required column.
 */
export function mappingErrors(mapping: string[], columns: ScColumn[], mode: "add" | "upsert"): string[] {
  const errs: string[] = [];
  const seen = new Map<string, number>();
  mapping.forEach((k) => { if (k) seen.set(k, (seen.get(k) ?? 0) + 1); });
  const label = (k: string) => columns.find((c) => c.key === k)?.label ?? k;
  for (const [k, n] of seen) if (n > 1) errs.push(`${label(k)} is chosen for ${n} headers.`);
  if (!seen.has("utm_link")) errs.push(`Map a header to ${label("utm_link")} (it is needed for every row).`);
  if (mode === "add") {
    for (const c of columns) if (c.required && c.type !== "computed" && !seen.has(c.key) && c.key !== "utm_link") errs.push(`Map a header to ${c.label} (required).`);
  }
  return errs;
}

// ───────────────────────────── errors ─────────────────────────────

const FIELD: Record<string, string> = {
  channel: "Channel", live_link: "Live Link", utm_link: "UTM Link", live_date: "Live Date", notes: "Notes", coupon_code: "Coupon Code", label: "Column name",
};

export function scError(raw: string | null | undefined, detail?: string | null, labelOf: (k: string) => string | undefined = () => undefined): string {
  const m = (raw ?? "").trim();
  const name = (k: string) => labelOf(k) ?? FIELD[k] ?? k.replace(/^x_/, "").replace(/_/g, " ");
  let x = /^REQUIRED: ([a-z0-9_]+)$/.exec(m);
  if (x) return `${name(x[1])} is required.`;
  x = /^BAD_VALUE: ([a-z0-9_]+)$/.exec(m);
  if (x) {
    const k = x[1];
    if (k === "utm_link" || k === "live_link") return `${name(k)} must be a full link starting with http:// or https://.`;
    if (k === "live_date") return `${name(k)} must be a real date (YYYY-MM-DD or DD-MM-YYYY).`;
    if (k === "type") return "Pick Text, Number, Date or URL.";
    if (k === "keys") return "The column order changed in the meantime. Reload the page and try again.";
    if (k === "key") return "That column cannot be changed this way.";
    return `${name(k)} has a value that is not allowed.`;
  }
  x = /^UNKNOWN_KEY: ([a-z0-9_]+)$/.exec(m);
  if (x) return x[1].startsWith("x_") ? "One of the columns was removed. Reload the page and try again." : "This request has a field the database does not accept.";
  switch (m) {
    case "DUPLICATE_UTM":
      return `This UTM is already listed in the same VSAT${detail ? ` (${detail})` : ""}. A UTM can be listed once per VSAT — a second row would double-count.`;
    case "FORBIDDEN": return "Only admins can use the School Connect screens.";
    case "NOT_SIGNED_IN": return "Your session ended. Sign in again.";
    case "NOT_FOUND": return "It no longer exists (or is in the Trash). Reload the page.";
    case "DUPLICATE": return "A column with that name already exists.";
    case "SYSTEM_COLUMN": return "System column — it can only be renamed or hidden.";
    case "TOO_MANY_ROWS": return `Upload at most ${CSV_MAX_ROWS} rows at a time.`;
    case "TOO_MANY_COLUMNS": return "The table can have at most 30 added columns.";
    case "IMPORT_FAILED": return "Nothing was uploaded because some rows have errors.";
    case "BAD_REQUEST": return "The request was not valid.";
    default: return "Something went wrong. Please try again.";
  }
}

export function importErrorLines(detail: string | null | undefined, labelOf: (k: string) => string | undefined): string[] {
  try {
    const list = JSON.parse(detail ?? "") as { row: number; error: string }[];
    if (!Array.isArray(list)) return [];
    return list.map((e) => `Line ${e.row + 1}: ${scError(e.error, null, labelOf)}`);
  } catch {
    return [];
  }
}
