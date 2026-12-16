/**
 * VSAT offer letters (Early Intake, batch of 2027–31) · content and numbers. Pure, no I/O: the PDFs are drawn by
 * offer-letter-pdf.ts (server-only) from what this file returns.
 *
 * Every student with a released offer gets TWO letters (approved templates, 16 Dec 2026, followed word for word):
 *   OL1 · the university's provisional offer (ADYPU for Pune, Sushant University for Gurugram): tuition fee only,
 *         no scholarship, "system generated", its own T&C and refund policy, Annexure A (tuition) + B (add-on fees).
 *   OL2 · Vedam's provisional offer: scholarship, steps to pay the Seat Blocking Fee, hostel, laptop, the Early
 *         Intake refund policy, the 12 T&C, the student declaration and Annexure 1 (Seat Blocking Fee + Upskilling
 *         Fee by Vedam, Tuition Fee by the University) with the same add-on fees.
 *
 * All wording, fee rows, totals and dates are copied exactly from the four approved PDFs; every Annexure 1 row adds
 * up to its printed total. Only these change per student: name, the date (offer release, IST), campus, and the
 * scholarship:
 *   total = scholarship % × the campus course fee (₹18,85,000 Pune, ₹18,35,000 Gurugram), whole rupees;
 *   Year 1 = total ÷ 4 ("released in four equal parts at the start of each academic year").
 */

export type CampusKey = "pune" | "gurugram";
export type LetterKind = "ol1" | "ol2";

export const SEASON = {
  classOf: 2027,
  /** "BTech in … Program 2027–31" (OL1 heading), "batch of 2027–31" (OL2), "Course Fee Structure of 2027–2031" (OL2 Annexure 1) */
  shortYears: "2027–31",
  longYears: "2027–2031",
  semesterDue: ["Jul 26, 2027", "Nov 15, 2027", "Apr 15, 2028", "Nov 15, 2028", "Apr 15, 2029", "Nov 15, 2029", "Apr 15, 2030", "Nov 15, 2030"],
  /** Annexure 1 due dates, as the template writes them */
  semesterDueShort: ["26 Jul 27", "15 Nov 27", "15 Apr 28", "15 Nov 28", "15 Apr 29", "15 Nov 29", "15 Apr 30", "15 Nov 30"],
  validDays: 7,
  seatBlock: 50000,
  applyLink: "https://one.vedam.org/apply",
  /** "UGC Refund Policy" (OL1 refund policy, OL2 refund bullet 4), as linked in the templates */
  ugcRefundPolicy: "https://www.ugc.gov.in/pdfnews/1857727_Fee-Refund-Policy-2025-26.pdf",
} as const;

export type FeeRow = { label: string; amount: number; when: string };

export type CampusLetter = {
  key: CampusKey;
  /** "Ajeenkya DY Patil University, Pune" */
  university: string;
  /** short code in the file name: ADYPU / SU */
  code: "ADYPU" | "SU";
  /** logo file in offer-letter-assets/ and its drawn size (pt) */
  logo: { file: string; w: number; h: number };
  /** "University Address: …" (OL1) and "Campus Location: …" (OL2) */
  address: string;
  /** OL2 T&C 3: "The B.Tech in Computer Science [AI] degree is being offered by <x>." */
  tcUniversity: string;
  /** OL2 hostel section: the campus page that lists the hostel fee */
  campusPage: string;
  /** Tuition fee per semester (OL1 Annexure A = OL2 "Tuition Fee (University)" row), total as printed */
  collegeFees: number[];
  collegeTotal: number;
  /** OL2 Annexure 1: "Upskilling Fee (Vedam)" row */
  upskilling: number[];
  upskillingTotal: number;
  /** OL2 Annexure 1: "Total Payable Course Fee" row (Sem 1 includes the Seat Blocking Fee) */
  payable: number[];
  /** the course fee (Annexure 1 "Total Payable Course Fee" total); the scholarship % applies to this */
  courseFee: number;
  /** Add-on fees, paid to the University (OL1 Annexure B and OL2 Annexure 1 list the same rows) */
  addOn: FeeRow[];
};

/** Lead-in line above the add-on fee table (both letters, both campuses). */
export const ADD_ON_INTRO = "Add-on fees are payable directly to the University and are not part of the course fee:";

const one = "One-time";
const everySem = "Every semester";

export const CAMPUS_LETTER: Record<CampusKey, CampusLetter> = {
  pune: {
    key: "pune",
    university: "Ajeenkya DY Patil University, Pune",
    code: "ADYPU",
    logo: { file: "adypu-logo.png", w: 186, h: 53.75 },
    address: "Ajeenkya DY Patil University, DY Patil Knowledge City Road Via Lohgaon, Airport Rd, Charholi Budruk, Pune, Maharashtra - 412105.",
    tcUniversity: "ADYPU, Pune",
    campusPage: "https://www.vedam.org/program/vst-adypu-pune",
    collegeFees: [150000, 150000, 150000, 150000, 150000, 150000, 150000, 150000],
    collegeTotal: 1200000,
    upskilling: [106250, 75536, 75536, 75536, 75536, 75536, 75535, 75535],
    upskillingTotal: 635000,
    payable: [306250, 225536, 225536, 225536, 225536, 225536, 225535, 225535],
    courseFee: 1885000,
    addOn: [
      { label: "Application Fee", amount: 1500, when: one },
      { label: "Registration Fee", amount: 5000, when: one },
      { label: "Sports Activity Fee", amount: 5000, when: one },
      { label: "Examination Fee", amount: 3000, when: everySem },
    ],
  },
  gurugram: {
    key: "gurugram",
    university: "Sushant University, Gurgaon",
    code: "SU",
    logo: { file: "su-logo.png", w: 112, h: 59.25 },
    address: "Sushant University, Golf Course Rd, Huda, Sushant Lok 2, Sector 55, Gurugram, Haryana - 122011.",
    tcUniversity: "Sushant University, Gurgaon",
    campusPage: "https://www.vedam.org/program/vst-gurugram",
    collegeFees: [100000, 134500, 134500, 134500, 134500, 134500, 134500, 134500],
    collegeTotal: 1041500,
    upskilling: [119813, 89099, 89098, 89098, 89098, 89098, 89098, 89098],
    upskillingTotal: 743500,
    payable: [269813, 223599, 223598, 223598, 223598, 223598, 223598, 223598],
    courseFee: 1835000,
    addOn: [
      { label: "Application Fee", amount: 1500, when: one },
      { label: "Admission Fee", amount: 45000, when: one },
      { label: "Examination Fee", amount: 4000, when: everySem },
    ],
  },
};

/** OL2 Annexure 1, note 2: what is left of the Semester 1 fee after the Seat Blocking Fee. */
export function sem1Balance(c: CampusLetter): number {
  return c.payable[0] - SEASON.seatBlock;
}

export function campusKey(v: unknown): CampusKey | null {
  const s = String(v ?? "").toLowerCase();
  if (s.includes("pune")) return "pune";
  if (s.includes("gurugram") || s.includes("gurgaon")) return "gurugram";
  return null;
}

export function letterKind(v: unknown): LetterKind | null {
  return v === "ol1" || v === "ol2" ? v : null;
}

const toNum = (v: unknown): number | null => {
  const n = typeof v === "number" ? v : typeof v === "string" && v.trim() !== "" ? Number(v) : NaN;
  return Number.isFinite(n) ? n : null;
};

/** 1850000 → "18,50,000" (Indian grouping, whole rupees). */
export function inr(n: number): string {
  return Math.round(n).toLocaleString("en-IN");
}

/** The OL2 scholarship: total (% of the course fee, whole rupees) and the Year 1 part (a quarter). */
export function scholarship(c: CampusLetter, pctIn: unknown): { pct: number; total: number; year1: number } {
  const pct = Math.min(100, Math.max(0, toNum(pctIn) ?? 0));
  const total = Math.round((pct * c.courseFee) / 100);
  return { pct, total, year1: Math.round(total / 4) };
}

/** "15 December 2026": the offer's release day in IST (today when there is none). */
export function letterDate(releasedAt: string | null | undefined, now: Date = new Date()): string {
  const d = releasedAt ? new Date(releasedAt) : now;
  const ok = Number.isFinite(d.getTime()) ? d : now;
  return new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "long", year: "numeric", timeZone: "Asia/Kolkata" }).format(ok);
}

/** Whole IST days between release and the deadline (the offer is valid until 11:59 pm IST of the last day). */
export function offerDays(releasedAt: string | null | undefined, expiresAt: string | null | undefined, fallback: number): number {
  if (!releasedAt || !expiresAt) return fallback;
  const d = (iso: string) => new Date(new Date(iso).toLocaleString("en-US", { timeZone: "Asia/Kolkata" })).setHours(0, 0, 0, 0);
  const a = d(releasedAt), b = d(expiresAt);
  if (!Number.isFinite(a) || !Number.isFinite(b) || b < a) return fallback;
  return Math.round((b - a) / 86_400_000);
}

/** File names as in the approved samples: EarlyIntake_OL1_ADYPU_Provisional_Offer_Chiranth_Gowda.pdf (letters, digits and _ only). */
export function letterFileName(kind: LetterKind, campus: CampusKey, name: string | null | undefined): string {
  const slug = String(name ?? "").trim().replace(/[^A-Za-z0-9]+/g, "_").replace(/^_+|_+$/g, "").slice(0, 60);
  const who = kind === "ol1" ? CAMPUS_LETTER[campus].code : "Vedam";
  return `EarlyIntake_${kind.toUpperCase()}_${who}_Provisional_Offer${slug ? "_" + slug : ""}.pdf`;
}

export type LetterInput = {
  kind: LetterKind;
  name: string;
  campus: CampusKey;
  /** scholarship % (OL2 only) */
  pct: unknown;
  /** offer release time (the letter date) */
  releasedAt: string | null | undefined;
};
