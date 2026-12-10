/**
 * Growth → School Connect → BDM Coupons (migration 0223, growth_sc_bdm_coupons).
 *
 * A BDM coupon is a VSAT coupon (VSAT → Exam Center → Coupons) whose note starts with "Offline Connect - <BDM name>".
 * The database works out every number (paid students, enrolled) and returns the people behind them; this file only
 * shapes that answer for the page: totals, the list of one BDM, search, and display text. Nothing here decides who counts.
 */

export type BdmCode = {
  code: string;
  amount: number;
  discount_type: "flat" | "percent" | string;
  active: boolean | null;
  used_count: number;
  paid: number;
  enrolled: number;
};

export type BdmRow = { key: string; bdm: string; paid: number; enrolled: number; codes: BdmCode[] };

export type BdmStudent = {
  bdm_key: string;
  bdm: string;
  coupon: string;
  user_id: string | null;
  full_name: string | null;
  email: string | null;
  phone: string | null;
  paid_on: string | null;
  amount: number | null;
  application_no: string | null;
  enrollment_stage: string | null;
  enrolled: boolean;
};

export type BdmReport = { bdms: BdmRow[]; students: BdmStudent[] };

const num = (v: unknown): number => {
  const n = typeof v === "number" ? v : Number(v);
  return Number.isFinite(n) ? n : 0;
};

/** The RPC answer, with any missing or odd field made safe (an old or partial answer never breaks the page). */
export function normaliseReport(raw: unknown): BdmReport {
  const r = (raw && typeof raw === "object" ? raw : {}) as { bdms?: unknown; students?: unknown };
  const bdms = (Array.isArray(r.bdms) ? r.bdms : []).map((b): BdmRow => {
    const x = (b ?? {}) as Record<string, unknown>;
    return {
      key: String(x.key ?? ""),
      bdm: String(x.bdm ?? ""),
      paid: num(x.paid),
      enrolled: num(x.enrolled),
      codes: (Array.isArray(x.codes) ? x.codes : []).map((c): BdmCode => {
        const y = (c ?? {}) as Record<string, unknown>;
        return {
          code: String(y.code ?? ""),
          amount: num(y.amount),
          discount_type: String(y.discount_type ?? "flat"),
          active: typeof y.active === "boolean" ? y.active : null,
          used_count: num(y.used_count),
          paid: num(y.paid),
          enrolled: num(y.enrolled),
        };
      }),
    };
  });
  const str = (v: unknown) => (v === null || v === undefined || v === "" ? null : String(v));
  const students = (Array.isArray(r.students) ? r.students : []).map((s): BdmStudent => {
    const x = (s ?? {}) as Record<string, unknown>;
    return {
      bdm_key: String(x.bdm_key ?? ""),
      bdm: String(x.bdm ?? ""),
      coupon: String(x.coupon ?? ""),
      user_id: str(x.user_id),
      full_name: str(x.full_name),
      email: str(x.email),
      phone: str(x.phone),
      paid_on: str(x.paid_on),
      amount: x.amount === null || x.amount === undefined ? null : num(x.amount),
      application_no: str(x.application_no),
      enrollment_stage: str(x.enrollment_stage),
      enrolled: x.enrolled === true,
    };
  });
  return { bdms, students };
}

export type BdmTotals = { bdms: number; codes: number; paid: number; enrolled: number };

export function bdmTotals(bdms: BdmRow[]): BdmTotals {
  return bdms.reduce<BdmTotals>(
    (t, b) => ({ bdms: t.bdms + 1, codes: t.codes + b.codes.length, paid: t.paid + b.paid, enrolled: t.enrolled + b.enrolled }),
    { bdms: 0, codes: 0, paid: 0, enrolled: 0 },
  );
}

/** Paid → Enrolled as a percentage; "—" when nobody paid yet (no 0 ÷ 0). */
export const conversion = (paid: number, enrolled: number): string =>
  paid > 0 ? `${((enrolled / paid) * 100).toFixed(1)}%` : "—";

/** "₹750 off" or "10% off". */
export const codeValue = (c: Pick<BdmCode, "amount" | "discount_type">): string =>
  c.discount_type === "percent" ? `${c.amount}% off` : `₹${c.amount.toLocaleString("en-IN")} off`;

/** The students of one BDM, or of every BDM when key is null, narrowed by a search over the shown columns. */
export function studentsOf(all: BdmStudent[], key: string | null, q: string): BdmStudent[] {
  const list = key === null ? all : all.filter((s) => s.bdm_key === key);
  const needle = q.trim().toLowerCase();
  if (!needle) return list;
  return list.filter((s) =>
    [s.full_name, s.email, s.phone, s.user_id, s.coupon, s.bdm, s.application_no, s.enrollment_stage, s.paid_on]
      .some((v) => (v ?? "").toLowerCase().includes(needle)));
}

const STAGE: Record<string, string> = {
  approved: "Enrolled",
  initiated: "Started",
  not_initiated: "Not started",
  failed: "Failed",
};

/** Enrolment stage as people read it; no application yet → "No application". */
export const stageLabel = (s: Pick<BdmStudent, "enrollment_stage" | "application_no">): string =>
  s.enrollment_stage ? (STAGE[s.enrollment_stage] ?? s.enrollment_stage) : s.application_no ? "Not started" : "No application";

/** 2093-03-11 → 11 Mar 2093 (the date is already the IST day from the database; no time-zone shift here). */
export function fmtDay(d: string | null): string {
  if (!d) return "—";
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(d);
  if (!m) return d;
  const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const mi = Number(m[2]) - 1;
  return mi >= 0 && mi < 12 ? `${Number(m[3])} ${months[mi]} ${m[1]}` : d;
}
