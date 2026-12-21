/**
 * Vedantu viewer (migration 0264) · pure helpers for the read-only Vedantu dashboard at /partner/vedantu.
 *
 * The database (growth_vd_viewer_list) decides who may look and which fields leave it: an allow-list of 16 row fields
 * and the columns the admins show, minus Notes and the added (x_) columns. These helpers only check the shape of that
 * answer and turn it into the VdRow / VdColumn types the admin Listing and Performance helpers already use, so the
 * cards and the table are worked out by the same code as the admin screens.
 *
 * Defence in depth: a field or a column the page does not know is dropped here too, so a later change on the database
 * side can never make the page show Notes, added columns or anything else by accident.
 */
import type { VdColumn, VdRow } from "./vedantu";

/** The row fields growth_vd_viewer_list returns (0264). Nothing else is read from a row. */
export const VIEWER_ROW_KEYS = [
  "id", "channel", "live_link", "utm_link", "live_date", "campaign", "expected_views", "actual_views", "video_spend", "cpa",
  "leads", "payments", "enrollments", "leads_all", "payments_all", "enrollments_all",
] as const;

/**
 * The columns the page may show: the standard Vedantu columns except Notes (0136 seed). Serial No, Campaign, the two
 * totals and the counts are worked out from the row fields above. Anything else (Notes, added x_ columns) is dropped.
 */
export const VIEWER_COLUMN_KEYS = [
  "serial_no", "channel", "live_link", "utm_link", "live_date", "campaign", "expected_views", "actual_views", "video_spend", "cpa",
  "total_cpa", "total_spend", "leads", "payments", "leads_all", "payments_all", "enrollments",
] as const;
const COLUMN_SET = new Set<string>(VIEWER_COLUMN_KEYS);
const COL_TYPES = new Set(["text", "number", "date", "url", "select", "computed"]);

export type ViewerList = { rows: VdRow[]; columns: VdColumn[] };

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === "object" && v !== null && !Array.isArray(v);
const str = (v: unknown): string | null => (typeof v === "string" ? v : null);
const num = (v: unknown): number => (typeof v === "number" && Number.isFinite(v) ? v : typeof v === "string" && v.trim() !== "" && Number.isFinite(Number(v)) ? Number(v) : 0);
const numOrNull = (v: unknown): number | null => (v === null || v === undefined || v === "" ? null : Number.isFinite(Number(v)) ? Number(v) : null);

/** One row of the answer → a VdRow with only the allowed fields filled (Notes empty, no added values, no audit fields). */
export function toVdRow(r: Record<string, unknown>): VdRow | null {
  const id = str(r.id);
  if (!id) return null;
  return {
    id,
    channel: str(r.channel) ?? "",
    live_link: str(r.live_link),
    utm_link: str(r.utm_link) ?? "",
    live_date: str(r.live_date) ?? "",
    campaign_id: null,
    campaign: str(r.campaign),
    expected_views: numOrNull(r.expected_views),
    actual_views: numOrNull(r.actual_views),
    video_spend: num(r.video_spend),
    cpa: num(r.cpa),
    notes: null,
    extra: {},
    created_at: "",
    updated_at: "",
    deleted_at: null,
    utm_key: null,
    leads: num(r.leads),
    payments: num(r.payments),
    enrollments: num(r.enrollments),
    leads_all: num(r.leads_all),
    payments_all: num(r.payments_all),
    enrollments_all: num(r.enrollments_all),
  };
}

/** One column of the answer → a VdColumn, or null when it is not one the page may show. */
export function toVdColumn(c: Record<string, unknown>): VdColumn | null {
  const key = str(c.key);
  if (!key || !COLUMN_SET.has(key)) return null;
  const type = str(c.type);
  return {
    key,
    label: str(c.label)?.trim() || key,
    type: (type && COL_TYPES.has(type) ? type : "text") as VdColumn["type"],
    required: false,
    standard: true,
    hidden: false,
  };
}

/** The whole answer → rows and columns, or null when it is not the expected shape. */
export function parseViewerList(data: unknown): ViewerList | null {
  if (!isObj(data) || !Array.isArray(data.rows) || !Array.isArray(data.columns)) return null;
  const rows: VdRow[] = [];
  for (const r of data.rows) { if (isObj(r)) { const v = toVdRow(r); if (v) rows.push(v); } }
  const columns: VdColumn[] = [];
  const seen = new Set<string>();
  for (const c of data.columns) {
    if (!isObj(c)) continue;
    const v = toVdColumn(c);
    if (v && !seen.has(v.key)) { seen.add(v.key); columns.push(v); }
  }
  return { rows, columns };
}

/** The error code of growth_vd_viewer_list → a sentence for the page. */
export function viewerError(code: string | null | undefined): string {
  switch ((code ?? "").trim()) {
    case "FORBIDDEN": return "This account does not have access to the Vedantu dashboard.";
    case "NOT_SIGNED_IN": return "Your session ended. Sign in again.";
    case "RATE_LIMITED": return "Too many refreshes in a minute. Wait a minute and try again.";
    case "NETWORK": return "Could not reach the server. Check your connection and try again.";
    default: return "Could not load the Vedantu dashboard. Please try again.";
  }
}
