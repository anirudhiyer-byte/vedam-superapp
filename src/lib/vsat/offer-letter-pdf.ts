import { readFileSync } from "node:fs";
import path from "node:path";
import PDFDocument from "pdfkit";
import { ADD_ON_INTRO, CAMPUS_LETTER, SEASON, inr, letterDate, scholarship, sem1Balance, type CampusLetter, type FeeRow, type LetterInput } from "./offer-letter";

/**
 * VSAT offer letters (Early Intake) as PDFs, drawn with pdfkit (pure JS, no browser), A4, laid out like the four
 * approved templates (16 Dec 2026):
 *   OL1 · university letter (ADYPU / Sushant University letterhead), 2 pages
 *   OL2 · Vedam letter (violet band + logo + orange→violet bar), 4 pages
 *
 * Font: the templates use Segoe UI, which may not be embedded; Selawik (Microsoft's open-source, SIL OFL,
 * Segoe UI look-alike) is used instead. Selawik has no ₹ sign and no italic: every ₹ is drawn in Nunito Sans
 * (already shipped with the letters) and the one italic line is slanted. The two named links ("UGC Refund
 * Policy", "Campus Page") are blue and underlined as in the templates. Fonts and logos live in
 * offer-letter-assets/ and are shipped with the functions that build the letters (next.config.mjs,
 * outputFileTracingIncludes). Server-only.
 */

if (typeof window !== "undefined") throw new Error("vsat/offer-letter-pdf is server-only");

const ASSETS = path.join(process.cwd(), "src/lib/vsat/offer-letter-assets");
type Assets = Record<"r" | "s" | "b" | "nr" | "nb" | "vedam" | "adypu" | "su", Buffer>;
let cache: Assets | null = null;
function assets(): Assets {
  if (!cache) {
    const f = (n: string) => readFileSync(path.join(ASSETS, n));
    cache = {
      r: f("Selawik-Regular.ttf"), s: f("Selawik-Semibold.ttf"), b: f("Selawik-Bold.ttf"),
      nr: f("NunitoSans-Regular.ttf"), nb: f("NunitoSans-Bold.ttf"),
      vedam: f("vedam-logo-white.png"), adypu: f("adypu-logo.png"), su: f("su-logo.png"),
    };
  }
  return cache;
}

const VIOLET_DARK = "#2A125C";
const INK = "#111111";
const BODY = "#555555";      // body text (template colour)
const LINK = "#1a8cd8";
const GRID = "#E3E3EA";
const SHADE = "#F3F4F9";
const BAR = "#0B0B0B";
const RULE = "#444444";

const PW = 595.28;
const X = 39.7;          // text left edge (as in the templates)
const R = 555;           // right edge
const TW = R - X;        // text width

// type sizes (pt) and line heights, measured from the templates
const BODY_PT = 9.06;    // paragraphs (Selawik is a little narrower than Segoe UI: same line breaks)
const BODY_LH = 13.5;
const LIST_PT = 8.66;    // list items
const LIST_LH = 12.6;
const TAB_PT = 9.2;      // tables
const TAB_LH = 13.75;    // line step inside a table cell (a wrapped cell: 2 lines = a 32 pt row)
const H2_PT = 14.2;      // section headings ("PAYMENT SCHEDULE")
const H3_PT = 10.1;      // sub headings ("Steps to Accept the Offer")

/** b = bold; link = clickable (blue); u = underlined (the templates underline their named links) */
type Seg = { t: string; b?: boolean; link?: string; u?: boolean };
type Doc = PDFKit.PDFDocument;

function newDoc(title: string, subject: string): Doc {
  const a = assets();
  const doc = new PDFDocument({ size: "A4", margin: 0, autoFirstPage: false, font: a.r as unknown as string,
    info: { Title: title, Author: "Vedam School of Technology", Subject: subject } });
  doc.registerFont("R", a.r);
  doc.registerFont("S", a.s);
  doc.registerFont("B", a.b);
  doc.registerFont("NR", a.nr);
  doc.registerFont("NB", a.nb);
  return doc;
}

/** Start collecting the PDF bytes; resolves once doc.end() is called. */
function collect(doc: Doc): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    doc.on("data", (ch: Buffer) => chunks.push(ch));
    doc.on("end", () => resolve(Buffer.concat(chunks)));
    doc.on("error", reject);
  });
}

/** One letter, as a PDF. */
export function buildOfferLetterPdf(input: LetterInput): Promise<Buffer> {
  return input.kind === "ol1" ? buildOl1(input) : buildOl2(input);
}

/** Base64 for an email attachment. */
export async function buildOfferLetterPdfBase64(input: LetterInput): Promise<string> {
  return (await buildOfferLetterPdf(input)).toString("base64");
}

// ── OL1 · the university's provisional offer ─────────────────────────────────────

function buildOl1(input: LetterInput): Promise<Buffer> {
  const a = assets();
  const c = CAMPUS_LETTER[input.campus];
  const name = input.name.trim() || "Student";
  const doc = newDoc(`Provisional Offer of Admission – ${name}`, `${c.university} · Provisional Offer of Admission`);
  const done = collect(doc);

  // page 1 · letter, most important T&C, refund policy
  doc.addPage({ size: "A4", margin: 0 });
  const logo = c.key === "pune" ? a.adypu : a.su;
  const lw = c.key === "pune" ? 206 : 111.6;
  const lh = c.key === "pune" ? 59.5 : 59;
  doc.image(logo, X, c.key === "pune" ? 25.5 : 27, { width: lw, height: lh });
  doc.font("B").fontSize(H2_PT).fillColor(INK).text(c.university, X + lw + 17, 46, { lineBreak: false });
  doc.moveTo(X, 90.5).lineTo(R, 90.5).lineWidth(1).strokeColor(RULE).stroke();

  let y = h1(doc, "PROVISIONAL OFFER OF ADMISSION", 108, 15);
  y = para(doc, [{ t: "Date:", b: true }, { t: ` ${letterDate(input.releasedAt)}` }], y + 6);
  y = h3(doc, `BTech in Computer Science with specialisation in AI Program ${SEASON.shortYears}`, y + 6, 11.2);
  y = para(doc, [{ t: "Dear " }, { t: name, b: true }, { t: "," }], y + 9);
  y = para(doc, [{ t: "Congratulations!", b: true }], y + 6);
  y = para(doc, [{ t: `We are pleased to offer you provisional admission to the BTech in Computer Science with specialisation in AI Program at ${c.university} for the academic years ${SEASON.longYears}. Your remarkable academic journey and accomplishments make you a great fit for this course.` }], y + 6);
  y = para(doc, [{ t: `${c.university} is a renowned institution known for its academic excellence and industry-aligned curriculum. Its well-equipped campus features modern infrastructure, advanced learning resources, and state-of-the-art facilities to enhance the student’s new-age learning experience. With hands-on learning and industry collaborations, we equip students with the skills and adaptability to thrive in the modern world.` }], y + 6);
  y = para(doc, [
    { t: "The program is set to commence in August 2027. The Tuition Fee is payable on a semester basis, as outlined in " },
    { t: "Annexure A – Tuition Fee Structure", b: true }, { t: " and " }, { t: "Annexure B – Add-on Fees", b: true }, { t: " attached with this letter." },
  ], y + 6);
  y = h3(doc, "Steps to Accept the Offer", y + 12);
  y = para(doc, [{ t: "To accept this offer, please:" }], y + 7);
  y = bullets(doc, [
    [{ t: "Submit your acceptance confirmation via reply to this email." }],
    [{ t: "Pay the Tuition Fee as per the schedule given in Annexure A." }],
    [{ t: "Submit original documents at the time of campus joining." }],
  ], y + 5, "•");
  y = para(doc, [{ t: "This offer is conditional upon the verification of all submitted documents and fulfillment of the required academic qualifications. The university reserves the right to withdraw this offer if any information is found to be incorrect or falsified." }], y + 2);
  y = italicLine(doc, "This is a System Generated Offer Letter. No Digital Signature is required.", y + 6);
  y = para(doc, [{ t: "University Address:", b: true }, { t: ` ${c.address}` }], y + 6);

  y = h2(doc, "MOST IMPORTANT TERMS & CONDITIONS", y + 14);
  y = numbered(doc, [
    { segs: [{ t: "Candidate should be eligible as per college guidelines. If the candidate is still pursuing Class 12th, provisional admission will be granted till submission of final result and documents." }] },
    { segs: [{ t: `By replying to the offer letter email with your acceptance confirmation, you acknowledge that you have read, understood, and accept all the terms and conditions governing your admission to ${c.university}.` }] },
  ], y + 9);
  y = h2(doc, "REFUND POLICY", y + 13);
  bullets(doc, [
    [{ t: "Refund of the Tuition Fee, if any, shall be governed by the " }, { t: "UGC Refund Policy", link: SEASON.ugcRefundPolicy, u: true }, { t: " (as per UGC guidelines) applicable at the time of withdrawal, or any updates made to the same afterwards." }],
    [{ t: "Refund requests must be submitted to the University from the registered email ID, along with the payment details and the reason for withdrawal." }],
    [{ t: "Refunds, if approved, will be processed within 45 days from the date of approval, to the bank account details provided by the student." }],
  ], y + 9, "•");

  // page 2 · annexures
  doc.addPage({ size: "A4", margin: 0 });
  y = h2(doc, "ANNEXURE A – TUITION FEE", 56);
  y = h3(doc, `Tuition Fee Structure (${SEASON.shortYears} Batch)`, y + 13);
  y = table(doc, [113.3, 209.6, 192.4], ["Particulars", "Tuition Fee (Tentative)", "Due Date (Tentative)"], [
    ...c.collegeFees.map((f, i) => [`Semester ${i + 1}`, inr(f), SEASON.semesterDue[i]]),
    ["Total", inr(c.collegeTotal), ""],
  ], y + 5, { boldLastRow: true });
  y = h2(doc, "ANNEXURE B – ADD-ON FEES", y + 24);
  y = h3(doc, `Add-on Fee Structure (${SEASON.shortYears} Batch)`, y + 13);
  y = addOnFees(doc, c, y + 6);
  para(doc, [{ t: "University Address:", b: true }, { t: ` ${c.address}` }], y + 13);

  doc.end();
  return done;
}

// ── OL2 · Vedam's provisional offer ─────────────────────────────────────────────

function buildOl2(input: LetterInput): Promise<Buffer> {
  const a = assets();
  const c = CAMPUS_LETTER[input.campus];
  const name = input.name.trim() || "Student";
  const sch = scholarship(c, input.pct);
  const days = SEASON.validDays;
  const doc = newDoc(`Provisional Offer of Admission – ${name}`, "Vedam School of Technology · Provisional Offer of Admission");
  const done = collect(doc);

  // page 1 · letter + hostel
  doc.addPage({ size: "A4", margin: 0 });
  doc.rect(0, 0, PW, 90).fill(VIOLET_DARK);
  gradientBar(doc, 90, 7);
  doc.image(a.vedam, (PW - 154) / 2, 22.6, { width: 154 });
  let y = h1(doc, "PROVISIONAL OFFER OF ADMISSION", 113.5, 17);
  y = doc.font("B").fontSize(11.2).fillColor("#555555").text("Four-year UG Program in Computer Science with specialisation in AI", X, y + 2, { width: TW }).y;
  y = para(doc, [{ t: "Date :", b: true }, { t: ` ${letterDate(input.releasedAt)}` }], y + 16);
  y = para(doc, [{ t: "Dear " }, { t: name, b: true }, { t: "," }], y + 6);
  y = para(doc, [{ t: `It is with great excitement and pride that we extend our heartfelt congratulations on your acceptance into the Vedam School of Technology’s four-year undergraduate program for the batch of ${SEASON.shortYears}. After a rigorous selection process, your talent, dedication, and passion for technology have set you apart, earning you a place among the brightest minds in the field.` }], y + 6);
  y = para(doc, [{ t: `As a part of this Program, you are eligible to get a B.Tech in Computer Science with specialisation in Artificial Intelligence from ${c.university}.` }], y + 6);
  y = para(doc, [{ t: "Your admission into Vedam marks the beginning of an extraordinary journey where you will collaborate with faculty who code themselves, work on groundbreaking projects, and be surrounded by like-minded peers who share your enthusiasm for pushing the boundaries of technology." }], y + 6);
  if (sch.total > 0) {
    y = para(doc, [
      { t: "In recognition of your talent, we are pleased to announce that you are also eligible for a scholarship up to " },
      { t: `INR ${inr(sch.total)}`, b: true }, { t: " out of which " }, { t: `INR ${inr(sch.year1)}`, b: true },
      { t: " is applicable in Year 1. Students can be eligible for remaining scholarship basis year end evaluation as per criteria mentioned in T&C below." },
    ], y + 6);
  }
  y = para(doc, [{ t: "Scholarships at Vedam are performance-linked and can increase up to 50% based on a student’s annual academic performance and overall standing. Detailed scholarship continuity, retention, and enhancement criteria will be shared with all students at the beginning of the academic session." }], y + 6);
  y = para(doc, [{ t: "The detailed course fee structure, semester-wise payment schedule and add-on fees are given in " }, { t: "Annexure 1", b: true }, { t: " of this letter." }], y + 6);
  y = h3(doc, "Steps to Accept the Offer Letter and Make Payment of Seat Blocking Fee", y + 12);
  y = numbered(doc, [
    { segs: [{ t: "Log on to your student dashboard: " }, { t: SEASON.applyLink, link: SEASON.applyLink }] },
    { segs: [{ t: "You will see a button to pay the fee on the main page – ‘Pay Seat Blocking Fee’." }] },
    { segs: [{ t: "You can make the payment through UPI, Credit / Debit card or online bank transfer." }] },
    { segs: [{ t: "Send across a signed copy of this Offer Letter by replying to the Offer Letter email and sharing details of payment made." }] },
  ], y + 6);
  y = para(doc, [{ t: "Date of Joining:", b: true }, { t: " First Week of August 2027 (Tentative and subject to change). You will keep getting regular updates about the induction program and reporting date from us via email." }], y + 3);
  y = para(doc, [{ t: "Campus Location:", b: true }, { t: ` ${c.address}` }], y + 6);
  y = para(doc, [{ t: "Offer Letter and Scholarship Validity:", b: true }, { t: " This Offer Letter, along with the accompanying scholarship benefits (if any), remains valid for " }, { t: `${days} days`, b: true }, { t: " from the date the letter is received." }], y + 6);
  y = para(doc, [{ t: `We have limited intake capacity and the Offer Letters are being released in order of priority. In case you choose not to accept the offer within the stipulated period of ${days} days, we shall extend the offer to candidates in the waiting list and your Offer Letter would stand automatically cancelled.` }], y + 6);
  y = h2(doc, "HOSTEL ACCOMMODATION", y + 14);
  para(doc, [
    { t: "For detailed information regarding student accommodation, including facilities, charges, and availability, please visit the Hostel Fee section on our " },
    { t: "Campus Page", link: c.campusPage, u: true },
    { t: ` (${c.campusPage}). Accommodation is subject to availability and is allotted on a first-come, first-served basis. We recommend reviewing the available options and completing your accommodation arrangements at the earliest to secure your preferred choice.` },
  ], y + 7);

  // page 2 · note, laptop, refund policy, T&C 1–5
  doc.addPage({ size: "A4", margin: 0 });
  y = noteBox(doc, [{ t: "NOTE:", b: true }, { t: " Please refer to the Refund Policy, the Terms & Conditions and the Course Fee Structure in Annexure 1 of this letter. Students and parents are encouraged to review these terms carefully before making any decisions." }], 38);
  y = h2(doc, "LAPTOP/MACBOOK", y + 12.5);
  y = para(doc, [{ t: "A laptop is not included in the course fee. Students are required to bring their own laptop to ensure they can seamlessly follow the curriculum. The recommended technical specifications will be shared soon. Alternatively, students can purchase a MacBook through Vedam at a highly subsidised price." }], y + 7);
  y = h2(doc, "REFUND POLICY FOR EARLY INTAKE", y + 12);
  y = para(doc, [{ t: "This policy applies solely to the Seat Blocking Fee and does not cover other fees or charges unless explicitly mentioned." }], y + 7);
  y = bullets(doc, [
    [{ t: "Students must submit an official refund request via email to " }, { t: "connect@vedam.org", b: true }, { t: " from their registered email ID. The request must include payment details and the reason for the refund." }],
    [{ t: "Refunds will be credited to a designated bank account, and students must provide accurate bank details with proof. The institution is not responsible for refunds processed with incorrect details provided by the student or parent." }],
    [{ t: "Special consideration refund requests will be processed only after verification and must be submitted within the deadline. Such requests must be made within 14 days of the official Class 12th result announcement date." }],
    [{ t: "VSAT Exam Fee is non-refundable. The Upskilling Fee and Tuition Fee, if paid, are refundable as per the " }, { t: "UGC Refund Policy 2025-26", link: SEASON.ugcRefundPolicy, u: true }, { t: " or any updates made to the same afterwards. Refunds, if approved, will be processed in 45 days from the approval date." }],
  ], y + 6, "•");
  y = blackBar(doc, "1. Early Intake Refund Requests", y + 4);
  y = para(doc, [{ t: "For any student who has paid the Seat Blocking Fee:" }], y + 5);
  y = table(doc, [219.1, 296.2], ["Request Made", "Policy Guideline (% Refund of Seat Blocking Fee applicable)"], [
    ["On or before 31st March 2027", "90% Refund"],
    ["1st April 2027 - 30th April 2027", "75% Refund"],
    ["1st May 2027 to the day before Orientation", "50% Refund"],
    ["From Orientation Day 1 Onwards", "0% Refund"],
  ], y + 6);
  y = blackBar(doc, "2. Unique Consideration Refund Requests", y + 10);
  y = para(doc, [{ t: `For students pursuing class 12th in ${SEASON.classOf}, in the case where the student’s final class 12th score is below 50%.` }], y + 5);
  y = table(doc, [319.8, 195.5], ["Criteria", "Policy Guideline (% Refund of Seat Blocking Fee)"], [
    ["Requests made within 14 days of the official Class 12th result announcement date.", "90% Refund"],
  ], y + 6);
  const terms: { segs: Seg[]; sub?: string[] }[] = [
    { segs: [{ t: "Candidates should be eligible as per university guidelines. If the candidate is still pursuing class 12th, however, provisional admission will be granted till submission of final result and documents." }] },
    { segs: [{ t: "Apart from the Vedam School of Technology Scholarship Program, no other scholarship (monetary / voucher / accessories) is offered by Vedam School of Technology. In case you are offered any other kind of scholarship, it will be considered fraudulent activity." }] },
    { segs: [{ t: `Any announcement regarding the commencement of the classes, orientation, community engagement programs, etc. will be made only through our official email. The B.Tech in Computer Science [AI] degree is being offered by ${c.tcUniversity}.` }] },
    { segs: [{ t: "Vedam School of Technology is not a franchisee or an affiliated college. We work with universities to provide industry-ready education." }] },
    { segs: [{ t: "Your seat will only be booked when you pay the Seat Blocking Fee mentioned in this letter." }] },
    { segs: [{ t: "Students must compulsorily upload their documents online (as required by the college) on the Vedam School of Technology website to be eligible for registration formalities." }] },
    { segs: [{ t: "It is mandatory to make the complete Semester 1 payment of Upskilling Fee and Tuition Fee (as per Annexure 1) before the classes commence. No such student with dues pending will be allowed in the class. In case there is a delay in fee payment as per the schedule mentioned, you will be required to make late payment charges." }] },
    { segs: [{ t: "Scholarship Support, if any, shall be released in four equal parts at the start of each academic year." }] },
    { segs: [{ t: "Scholarship is renewed each academic year on the condition of:" }],
      sub: ["Students maintaining a minimum requirement of 80% attendance.", "Above 75% (or equivalent CGPA) academic scores.", "Timely clearance of all dues."] },
    { segs: [{ t: "The scholarship, if any, is independent of mess and hostel fees, and does not provide coverage for them." }] },
    { segs: [{ t: `The Offer Letter and scholarship is valid only for ${days} days from the date the letter is received. Non-acceptance within stipulated period results in automatic cancellation.` }] },
    { segs: [{ t: "In case a candidate seeks refund against his/her college admission, the refund policy mentioned in this letter shall be applicable." }] },
  ];
  // the template breaks the list after term 5
  y = h2(doc, "STANDARD TERMS & CONDITIONS", y + 18);
  numbered(doc, terms.slice(0, 5), y + 9);

  // page 3 · T&C 6–12, declaration + signature
  doc.addPage({ size: "A4", margin: 0 });
  y = numbered(doc, terms.slice(5), 40, 6);
  y = para(doc, [{ t: "Once again, congratulations on this incredible achievement! We are thrilled to welcome you into the Vedam School community and cannot wait to see the impact you will make." }], y + 3);
  y = para(doc, [{ t: "In case you have any query/issue, you can reach out to us at " }, { t: "connect@vedam.org", b: true }, { t: "." }], y + 6);
  y = h2(doc, "STUDENT DECLARATION & SIGNATURE", y + 18);
  y = para(doc, [{ t: "You can confirm your acceptance of this Offer Letter by signing below and replying to your Offer Letter mail by sending a digital image of the signed letter." }], y + 9);
  y = para(doc, [{ t: "By signing this document, you confirm that all the information provided on the Vedam portal is accurate and up to date. Any discrepancies or inaccuracies may result in the cancellation of your scholarship and automatic termination of your admission." }], y + 6);
  y += 20;
  for (const [label, line] of [["Name:", " ___________________________"], ["Date of Signature:", " __________________"], ["Signature:", " __________________________"]]) {
    y = para(doc, [{ t: label, b: true }, { t: line }], y) + 6;
  }

  // page 4 · Annexure 1
  doc.addPage({ size: "A4", margin: 0 });
  y = h2(doc, "ANNEXURE 1", 56);
  y = h3(doc, `Course Fee Structure of ${SEASON.longYears}`, y + 13);
  const dash = Array(7).fill("–");
  y = annexure1(doc, [
    ["Seat Blocking Fee (Vedam)", inr(SEASON.seatBlock), ...dash, inr(SEASON.seatBlock)],
    ["Upskilling Fee (Vedam)", ...c.upskilling.map(inr), inr(c.upskillingTotal)],
    ["Tuition Fee (University)", ...c.collegeFees.map(inr), inr(c.collegeTotal)],
    [ANNEXURE_TOTAL_ROW, ...c.payable.map(inr), inr(c.courseFee)],
    [ANNEXURE_DUE_ROW, ...SEASON.semesterDueShort, ""],
  ], y + 5);
  y = para(doc, [{ t: "1.", b: true }, { t: " The overall course fee consists of three components: the " }, { t: "Seat Blocking Fee", b: true }, { t: " and the " }, { t: "Upskilling Fee", b: true }, { t: ", charged by Vedam, and the " }, { t: "Tuition Fee", b: true }, { t: ", charged by the University. Each component is governed by its respective policies." }], y + 10.5);
  y = para(doc, [{ t: "2.", b: true }, { t: ` The Seat Blocking Fee of ₹${inr(SEASON.seatBlock)} is payable within ${days} days of receiving this Offer Letter to confirm your seat, and is adjusted against the Semester 1 fee. The balance Semester 1 fee of ₹${inr(sem1Balance(c))} is payable by the Semester 1 due date.` }], y + 6);
  y = para(doc, [{ t: "3.", b: true }, { t: " All fees shown above are before scholarship. Scholarship, if any, will be adjusted against the course fee as per the Terms & Conditions." }], y + 6);
  y = h3(doc, "Add-on Fees", y + 12);
  y = addOnFees(doc, c, y + 7);
  noteBox(doc, [{ t: "The total course fee of " }, { t: `₹${inr(c.courseFee)}`, b: true }, { t: " includes the Seat Blocking Fee, the Upskilling Fee and the Tuition Fee. It does not include the hostel and mess fee. Scholarship, if any, is applicable only on the Course Fee." }], y + 12);

  doc.end();
  return done;
}

const ANNEXURE_TOTAL_ROW = "Total Payable Course Fee";
const ANNEXURE_DUE_ROW = "Due Date (Tentative)";

/** The add-on fee block both letters share: lead-in line + "Fee Component | Amount | Payable". Returns the y below it. */
function addOnFees(doc: Doc, c: CampusLetter, y: number): number {
  y = para(doc, [{ t: ADD_ON_INTRO }], y);
  return table(doc, c.key === "pune" ? [224.1, 114.7, 176.5] : [211.3, 120.4, 183.6], ["Fee Component", "Amount", "Payable"], addOnRows(c.addOn), y + 5);
}

const addOnRows = (rows: FeeRow[]) => rows.map((r) => [r.label, `₹${inr(r.amount)}`, r.when]);

// ── drawing helpers ─────────────────────────────────────────────────────────────

function gradientBar(doc: Doc, y: number, h: number) {
  const g = doc.linearGradient(0, 0, PW, 0);
  g.stop(0, "#F47B20").stop(0.5, "#C0507A").stop(1, "#8A2BE1");
  doc.rect(0, y, PW, h).fill(g);
}

/** Split text so every ₹ is drawn in Nunito Sans (Selawik has no ₹). */
function rupeeRuns(segs: Seg[]): (Seg & { rupee?: boolean })[] {
  const out: (Seg & { rupee?: boolean })[] = [];
  for (const s of segs) {
    const parts = s.t.split("₹");
    parts.forEach((p, i) => {
      if (i > 0) out.push({ ...s, t: "₹", rupee: true });
      if (p) out.push({ ...s, t: p });
    });
  }
  return out;
}

function fontFor(s: Seg & { rupee?: boolean }): string {
  return s.rupee ? (s.b ? "NB" : "NR") : s.b ? "B" : "R";
}

/** Rich paragraph (bold / link runs) with the template's line height. Returns the y below it. */
function para(doc: Doc, segs: Seg[], y: number, o: { x?: number; w?: number; size?: number; lh?: number; color?: string } = {}): number {
  const x = o.x ?? X;
  const size = o.size ?? BODY_PT;
  // list text: browsers let a line run to the edge, pdfkit wraps a hair earlier
  const w = (o.w ?? R - x) + (size < BODY_PT ? 3 : 0);
  const lh = o.lh ?? (size === BODY_PT ? BODY_LH : size * 1.48);
  const runs = rupeeRuns(segs);
  doc.font("R").fontSize(size);
  const gap = lh - doc.currentLineHeight(true);
  runs.forEach((s, i) => {
    const last = i === runs.length - 1;
    doc.font(fontFor(s)).fontSize(size).fillColor(s.link ? LINK : s.b ? INK : o.color ?? BODY);
    const opts: PDFKit.Mixins.TextOptions = { width: w, lineGap: gap, continued: !last, link: s.link ?? null, underline: !!s.u };
    if (i === 0) doc.text(s.t, x, y, opts);
    else doc.text(s.t, opts);
  });
  doc.fillColor(INK);
  return doc.y;
}

function h1(doc: Doc, t: string, y: number, size: number): number {
  doc.font("B").fontSize(size).fillColor(INK).text(t, X, y, { width: TW, lineBreak: false });
  return y + size * 1.33;
}
function h2(doc: Doc, t: string, y: number): number {
  doc.font("B").fontSize(H2_PT).fillColor(INK).text(t, X, y, { width: TW, lineBreak: false });
  return y + H2_PT * 1.33;
}
function h3(doc: Doc, t: string, y: number, size = H3_PT): number {
  doc.font("B").fontSize(size).fillColor(INK).text(t, X, y, { width: TW });
  return doc.y;
}

/** The template's one italic line: Selawik has no italic, so the regular face is slanted. */
function italicLine(doc: Doc, t: string, y: number): number {
  doc.font("R").fontSize(BODY_PT).fillColor(BODY);
  const k = 0.2;
  const base = y + BODY_PT * 0.8;
  doc.save();
  doc.transform(1, 0, -k, 1, k * base, 0);
  doc.text(t, X, y, { width: TW, lineBreak: false });
  doc.restore();
  doc.fillColor(INK);
  return y + BODY_LH;
}

/** Bulleted list (• or ◦). Returns the y below it. */
function bullets(doc: Doc, items: Seg[][], y: number, mark: "•" | "◦", indent = 17): number {
  for (const segs of items) {
    marker(doc, mark, X + indent - 9.5, y);
    y = para(doc, segs, y, { x: X + indent, size: LIST_PT, lh: LIST_LH }) + 3.6;
  }
  return y;
}

function marker(doc: Doc, mark: "•" | "◦", x: number, y: number) {
  const cy = y + LIST_PT * 0.62;
  if (mark === "•") doc.circle(x, cy, 1.8).fill(BODY);
  else doc.circle(x, cy, 2).lineWidth(0.7).strokeColor(BODY).stroke();
}

/** "1. text" list, as the templates draw ordered lists (`start` continues a list on the next page). Returns the y below it. */
function numbered(doc: Doc, items: { segs: Seg[]; sub?: string[] }[], y: number, start = 1): number {
  items.forEach((it, i) => {
    const n = `${start + i}.`;
    doc.font("R").fontSize(LIST_PT).fillColor(BODY);
    doc.text(n, X + 17 - doc.widthOfString(n) - 3, y, { lineBreak: false });
    y = para(doc, it.segs, y, { x: X + 17, size: LIST_PT, lh: LIST_LH }) + 3.6;
    if (it.sub) y = bullets(doc, it.sub.map((t) => [{ t }]), y, "◦", 34);
  });
  return y;
}

/** Light grey rounded note box. Returns the y below it. */
function noteBox(doc: Doc, segs: Seg[], y: number): number {
  doc.font("R").fontSize(BODY_PT);
  const pad = 14;
  const h = textHeight(doc, segs, TW - 2 * pad) + 2 * 11;
  doc.roundedRect(X, y, TW, h, 6).fill(SHADE);
  para(doc, segs, y + 11, { x: X + pad, w: TW - 2 * pad, color: INK });
  return y + h;
}

function textHeight(doc: Doc, segs: Seg[], w: number): number {
  doc.font("R").fontSize(BODY_PT);
  const gap = BODY_LH - doc.currentLineHeight(true);
  return doc.heightOfString(segs.map((s) => s.t).join(""), { width: w, lineGap: gap }) - gap;
}

/** Black section bar with rounded top corners (the refund tables). */
function blackBar(doc: Doc, t: string, y: number): number {
  const h = 23;
  doc.save();
  doc.roundedRect(X, y, TW, h, 6).fill(BAR);
  doc.rect(X, y + h - 6, TW, 6).fill(BAR);
  doc.restore();
  doc.font("R").fontSize(BODY_PT).fillColor("#FFFFFF").text(t, X + 14, y + (h - doc.currentLineHeight()) / 2 + 0.5, { lineBreak: false });
  doc.fillColor(INK);
  return y + h;
}

/** One table cell: border, background, centred text (₹ in Nunito). */
function cell(doc: Doc, text: string, x: number, y: number, w: number, h: number, o: { bold?: boolean; bg?: string; size?: number; color?: string } = {}) {
  doc.rect(x, y, w, h).fill(o.bg ?? "#FFFFFF");
  doc.rect(x, y, w, h).lineWidth(0.75).strokeColor(GRID).stroke();
  if (!text) return;
  const size = o.size ?? TAB_PT;
  const color = o.color ?? (o.bold ? BODY : INK);
  if (text.includes("₹")) {
    const runs = rupeeRuns([{ t: text, b: o.bold }]);
    const width = runs.reduce((a, r) => a + doc.font(fontFor(r)).fontSize(size).widthOfString(r.t), 0);
    let cx = x + (w - width) / 2;
    const ty = y + (h - doc.font("R").fontSize(size).currentLineHeight()) / 2;
    for (const r of runs) {
      doc.font(fontFor(r)).fontSize(size).fillColor(color).text(r.t, cx, ty, { lineBreak: false });
      cx += doc.widthOfString(r.t);
    }
    return;
  }
  doc.font(o.bold ? "S" : "R").fontSize(size).fillColor(color);
  const gap = TAB_LH - doc.currentLineHeight(true);
  const th = doc.heightOfString(text, { width: w - 12, align: "center", lineGap: gap }) - gap;
  doc.text(text, x + 6, y + (h - th) / 2, { width: w - 12, align: "center", lineGap: gap });
}

/**
 * Template table: grey bold header row and first column, white cells, light grid. Rows grow for wrapped text.
 * Returns the y below it.
 */
function table(doc: Doc, cols: number[], head: string[], rows: string[][], y: number, o: { boldLastRow?: boolean } = {}): number {
  const xs = cols.map((_, i) => X + cols.slice(0, i).reduce((a, b) => a + b, 0));
  const rowH = (cells: string[], bold: boolean) => Math.max(18.75, ...cells.map((t, i) => {
    doc.font(bold ? "S" : "R").fontSize(TAB_PT);
    const gap = TAB_LH - doc.currentLineHeight(true);
    return doc.heightOfString(t, { width: cols[i] - 12, lineGap: gap }) - gap + 6.5;
  }));
  let h = rowH(head, true);
  head.forEach((t, i) => cell(doc, t, xs[i], y, cols[i], h, { bold: true, bg: SHADE }));
  y += h;
  rows.forEach((r, ri) => {
    const lastBold = !!o.boldLastRow && ri === rows.length - 1;
    h = rowH(r, true);
    r.forEach((t, i) => cell(doc, t, xs[i], y, cols[i], h, { bold: i === 0 || lastBold, bg: i === 0 ? SHADE : "#FFFFFF", color: i === 0 ? BODY : INK }));
    y += h;
  });
  return y;
}

/** OL2 Annexure 1: small 10-column fee table (component | Sem 1–8 | Total), one line per cell. Returns the y below it. */
function annexure1(doc: Doc, rows: string[][], y: number): number {
  const cols = [122.3, ...Array(8).fill(43.3), 46.6];
  const xs = cols.map((_, i) => X + cols.slice(0, i).reduce((a, b) => a + b, 0));
  const size = 7.2;
  const h = 17.6;
  const box = (x: number, w: number, bg: string) => {
    doc.rect(x, y, w, h).fill(bg);
    doc.rect(x, y, w, h).lineWidth(0.75).strokeColor(GRID).stroke();
  };
  const put = (t: string, x: number, w: number, font: string, color: string, align: "center" | "left", pt = size) => {
    doc.font(font).fontSize(pt).fillColor(color);
    const tw = doc.widthOfString(t);
    const tx = align === "center" ? x + (w - tw) / 2 : x + 4.5;
    doc.text(t, tx, y + (h - doc.currentLineHeight()) / 2, { lineBreak: false });
  };
  const head = ["Fees Component", ...Array.from({ length: 8 }, (_, i) => `Sem ${i + 1}`), "Total"];
  head.forEach((t, i) => { box(xs[i], cols[i], SHADE); put(t, xs[i], cols[i], "S", BODY, "center"); });
  y += h;
  for (const r of rows) {
    const strong = r[0] === ANNEXURE_TOTAL_ROW;
    r.forEach((t, i) => {
      box(xs[i], cols[i], i === 0 ? SHADE : "#FFFFFF");
      if (!t) return;
      if (i === 0) put(t, xs[0], cols[0], "S", BODY, "left", 7.5);
      else put(t, xs[i], cols[i], strong || (i === cols.length - 1 && r[0] !== ANNEXURE_DUE_ROW) ? "B" : "R", INK, "center");
    });
    y += h;
  }
  return y;
}
