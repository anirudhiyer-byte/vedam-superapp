/**
 * VSAT Applications → "Paid, no application" (0267): students who paid the VSAT fee but never opened an application
 * (mostly Elevate / offline pushes). Data only from vsat_paid_no_app_list / vsat_paid_no_app_export; the database checks
 * role (admin / admissions), campus and every request key. These helpers only shape requests and the CSV.
 */

export type PnaCampus = "pune" | "gurugram" | "none";
export type PnaVia = "partner" | "cashfree" | "other";

export type PnaRow = {
  lead_id: string;
  name: string | null; mobile: string | null; email: string | null;
  city: string | null; state: string | null; school: string | null; bdm: string | null;
  campus: PnaCampus; source: string | null; via: PnaVia; paid_at: string | null; days: number | null;
};

export type PnaResult = {
  total: number; limit: number; offset: number; rows: PnaRow[];
  facets: { campus: Partial<Record<PnaCampus, number>>; via: Partial<Record<PnaVia, number>> };
};

export const PNA_CAMPUSES: PnaCampus[] = ["pune", "gurugram", "none"];
export const PNA_VIAS: PnaVia[] = ["partner", "cashfree", "other"];
export const PNA_CAMPUS_LABEL: Record<PnaCampus, string> = { pune: "Pune", gurugram: "Gurugram", none: "No campus" };
export const PNA_VIA_LABEL: Record<PnaVia, string> = { partner: "Elevate", cashfree: "Cashfree", other: "Other" };

/** The request for one page. A search shorter than 2 characters is left out (the database refuses it). */
export function pnaRequest(o: { search?: string; campuses?: string[]; via?: string[]; offset?: number; limit?: number }): Record<string, unknown> {
  const p: Record<string, unknown> = {};
  const s = (o.search ?? "").trim();
  if (s.length >= 2) p.search = s.slice(0, 100);
  const campuses = (o.campuses ?? []).filter((c): c is PnaCampus => (PNA_CAMPUSES as string[]).includes(c));
  if (campuses.length) p.campuses = campuses;
  const via = (o.via ?? []).filter((v): v is PnaVia => (PNA_VIAS as string[]).includes(v));
  if (via.length) p.via = via;
  if (o.limit !== undefined) p.limit = o.limit;
  const off = Math.floor(o.offset ?? 0);
  if (off > 0) p.offset = off;
  return p;
}

/** Dropdown options in a fixed order: every known value that has a count or is picked. */
export function pnaOptions<K extends string>(keys: K[], labels: Record<K, string>, counts: Partial<Record<K, number>> | undefined, picked: string[]) {
  return keys
    .filter((k) => (counts?.[k] ?? 0) > 0 || picked.includes(k))
    .map((k) => ({ value: k, label: labels[k], count: counts ? counts[k] ?? 0 : null }));
}

/** "22 Dec 2026" in IST, or "" for nothing / a bad date. */
export function pnaDate(iso: string | null): string {
  if (!iso) return "";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  return d.toLocaleDateString("en-IN", { day: "numeric", month: "short", year: "numeric", timeZone: "Asia/Kolkata" });
}

export const PNA_CSV_HEAD = ["Name", "Mobile", "Email", "City", "State", "School", "BDM", "Campus", "Source", "Paid via", "Paid on", "Days since paid"];

/** A spreadsheet cell that a program would read as a formula gets a leading ' (phone numbers like +91 98… stay as they are). */
export function csvSafe(v: string): string {
  if (/^[=@\t\r]/.test(v)) return `'${v}`;
  if (/^[+-]/.test(v) && !/^[+-][\d\s().-]*$/.test(v)) return `'${v}`;
  return v;
}

export function pnaCsv(rows: PnaRow[]): string {
  const body = rows.map((r) => [
    r.name ?? "", r.mobile ?? "", r.email ?? "", r.city ?? "", r.state ?? "", r.school ?? "", r.bdm ?? "",
    PNA_CAMPUS_LABEL[r.campus] ?? "", r.source ?? "", PNA_VIA_LABEL[r.via] ?? "", pnaDate(r.paid_at), r.days == null ? "" : String(r.days),
  ]);
  return [PNA_CSV_HEAD, ...body].map((line) => line.map((f) => `"${csvSafe(String(f)).replace(/"/g, '""')}"`).join(",")).join("\n");
}
