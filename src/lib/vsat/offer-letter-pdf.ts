import { readFileSync } from "node:fs";
import path from "node:path";
import PDFDocument from "pdfkit";
import { CAMPUS_LETTER, SEASON, inr, letterDate, scholarship, type FeeRow, type LetterInput } from "./offer-letter";

/**
 * VSAT offer letters (Early Intake) as PDFs, drawn with pdfkit (pure JS, no browser), A4, laid out like the four
 * approved templates (15 Dec 2026):
 *   OL1 · university letter (ADYPU / Sushant University letterhead), 3 pages
 *   OL2 · Vedam letter (violet band + logo + orange→violet bar), 4 pages
 *
 * Font: the templates use Segoe UI, which may not be embedded; Selawik (Microsoft's open-source, SIL OFL,
 * Segoe UI look-alike) is used instead. Selawik has no ₹ sign and no italic: every ₹ is drawn in Nunito Sans
 * (already shipped with the letters) and the one italic line is slanted. Fonts and logos live in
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
const LIST_LH = 12.8;
const TAB_PT = 9.2;      // tables
const H2_PT = 14.2;      // section headings ("PAYMENT SCHEDULE")
const H3_PT = 10.1;      // sub headings ("Steps to Accept the Offer")

type Seg = { t: string; b?: boolean; link?: string };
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

  // page 1
  doc.addPage({ size: "A4", margin: 0 });
  const logo = c.key === "pune" ? a.adypu : a.su;
  const lw = c.key === "pune" ? 206 : 111.6;
  const lh = c.key === "pune" ? 59.5 : 59;
  doc.image(logo, X, c.key === "pune" ? 25.5 : 27, { width: lw, height: lh });
  doc.font("B").fontSize(H2_PT).fillColor(INK).text(c.university, X + lw + 17, 46, { lineBreak: false });
  doc.moveTo(X, 90.5).lineTo(R, 90.5).lineWidth(1).strokeColor(RULE).stroke();

  let y = h1(doc, "PROVISIONAL OFFER OF ADMISSION", 117, 15);
  y = para(doc, [{ t: "Date:", b: true }, { t: ` ${letterDate(input.releasedAt)}` }], y + 7);
  y = h3(doc, `BTech in Computer Science with specialisation in AI Program ${SEASON.shortYears}`, y + 5, 11.2);
  y = para(doc, [{ t: "Dear " }, { t: name, b: true }, { t: "," }], y + 6);
  y = para(doc, [{ t: "Congratulations!", b: true }], y + 6);
  y = para(doc, [{ t: `We are pleased to offer you provisional admission to the BTech in Computer Science with specialisation in AI Program at ${c.university} for the academic year ${SEASON.longYears}. Your remarkable academic journey and accomplishments make you a great fit for this course.` }], y + 6);
  y = para(doc, [{ t: `${c.university} is a renowned institution known for its academic excellence and industry-aligned curriculum. Its well-equipped campus features modern infrastructure, advanced learning resources, and state-of-the-art facilities to enhance the student’s new-age learning experience. With hands-on learning and industry collaborations, we equip students with the skills and adaptability to thrive in the modern world.` }], y + 6);
  y = para(doc, [{ t: "The program is set to commence in August 2027. The college course fee is payable on a semester basis, as outlined in the fee structure annexed." }], y + 6);
  y = h3(doc, "Steps to Accept the Offer", y + 12);
  y = para(doc, [{ t: "To accept this offer, please:" }], y + 7);
  y = bullets(doc, [
    [{ t: "Submit your acceptance confirmation via reply to this email." }],
    [{ t: "To make payment, log in to " }, { t: SEASON.applyLink, link: SEASON.applyLink }],
    [{ t: "Submit original documents at the time of campus joining." }],
  ], y + 6, "•");
  y = para(doc, [{ t: "This offer is conditional upon the verification of all submitted documents and fulfillment of the required academic qualifications. The university reserves the right to withdraw this offer if any information is found to be incorrect or falsified." }], y + 3);
  y = italicLine(doc, "This is a System Generated Offer Letter. No Digital Signature is required.", y + 6);
  para(doc, [{ t: "University Address:", b: true }, { t: ` ${c.address}` }], y + 6);

  // page 2 · payment schedule + most important T&C
  doc.addPage({ size: "A4", margin: 0 });
  y = h2(doc, "PAYMENT SCHEDULE", 54);
  y = table(doc, [113.3, 209.6, 192.4], ["Particulars", "College Fee (Tentative)", "Due Date (Tentative)"], [
    ...c.collegeFees.map((f, i) => [`Semester ${i + 1}`, inr(f), SEASON.semesterDue[i]]),
    ["Total", inr(c.collegeTotal), ""],
  ], y + 9, { boldLastRow: true });
  y = h2(doc, "MOST IMPORTANT TERMS & CONDITIONS", y + 15);
  y = numbered(doc, [
    { segs: [{ t: "Candidate should be eligible as per college guidelines. If the candidate is still pursuing Class 12th, provisional admission will be granted till submission of final result and documents." }] },
    { segs: [{ t: "College Fee Structure: The college fee refers to the amount payable by the student to the college and may include the following components:" }],
      sub: ["Tuition Fee", "Development Fee", "PDP (Personality Development Program) Fee", "Mediclaim Fee", "Industry Visit & Guest Lecture Fee", "Other applicable academic or administrative charges"] },
    { segs: [{ t: "For other details, please contact the Vedam admissions team at " }, { t: "connect@vedam.org", b: true }, { t: "." }] },
    { segs: [{ t: `I hereby acknowledge that I have read, understood, and accept all the terms and conditions governing my admission to ${c.university}.` }] },
  ], y + 9);

  // page 3 · annexures
  doc.addPage({ size: "A4", margin: 0 });
  y = h2(doc, "ANNEXURE A – COLLEGE FEES", 54);
  y = h3(doc, `College Fee Structure (${SEASON.shortYears} Batch)`, y + 12);
  y = table(doc, [88.9, 164.2, 111.4, 150.8], ["Particulars", "College Fee (Tentative)", "Fee Applicable", "Due Date (Tentative)"], [
    ...c.collegeFees.map((f, i) => [`Semester ${i + 1}`, inr(f), "Applicable", SEASON.semesterDue[i]]),
    ["Total", inr(c.collegeTotal), "", ""],
  ], y + 8, { boldLastRow: true });
  y = h2(doc, "ANNEXURE B – ADD-ON FEES", y + 18);
  y = h3(doc, `Add-on Fee Structure (${SEASON.shortYears} Batch)`, y + 12);
  if (c.ol1AddOn.intro) y = para(doc, [{ t: c.ol1AddOn.intro }], y + 6, { size: 8.6, color: "#555555" });
  y = table(doc, c.key === "pune" ? [227.4, 91.4, 196.5] : [211.3, 120.4, 183.6], ["Particulars", "Amount", c.ol1AddOn.whenHead],
    addOnRows(c.ol1AddOn.rows), y + 7);
  para(doc, [{ t: "University Address:", b: true }, { t: ` ${c.address}` }], y + 12);

  doc.end();
  return done;
}

// ── OL2 · Vedam's provisional offer ─────────────────────────────────────────────

function buildOl2(input: LetterInput): Promise<Buffer> {
  const a = assets();
  const c = CAMPUS_LETTER[input.campus];
  const name = input.name.trim() || "Student";
  const sch = scholarship(c, input.pct);
  const doc = newDoc(`Provisional Offer of Admission – ${name}`, "Vedam School of Technology · Provisional Offer of Admission");
  const done = collect(doc);

  // page 1 · letter
  doc.addPage({ size: "A4", margin: 0 });
  doc.rect(0, 0, PW, 90).fill(VIOLET_DARK);
  gradientBar(doc, 90, 7);
  doc.image(a.vedam, (PW - 154) / 2, 22.6, { width: 154 });
  let y = h1(doc, "PROVISIONAL OFFER OF ADMISSION", 117, 17);
  y = doc.font("B").fontSize(11.2).fillColor("#555555").text("Four-year UG Program in Computer Science with specialisation in AI", X, y + 3, { width: TW }).y;
  y = para(doc, [{ t: "Date :", b: true }, { t: ` ${letterDate(input.releasedAt)}` }], y + 16);
  y = para(doc, [{ t: "Dear " }, { t: name, b: true }, { t: "," }], y + 6);
  y = para(doc, [{ t: `It is with great excitement and pride that we extend our heartfelt congratulations on your acceptance into the Vedam School of Technology’s four-year undergraduate program for the class of ${SEASON.classOf}. After a rigorous selection process, your talent, dedication, and passion for technology have set you apart, earning you a place among the brightest minds in the field.` }], y + 6);
  y = para(doc, [{ t: `As a part of this Program, you are eligible to get a B.Tech in Computer Science with specialisation in Artificial Intelligence from ${c.university}.` }], y + 6);
  y = para(doc, [{ t: "Your admission into Vedam marks the beginning of an extraordinary journey where you will collaborate with faculty who code themselves, work on groundbreaking projects, and be surrounded by like-minded peers who share your enthusiasm for pushing the boundaries of technology." }], y + 6);
  if (sch.total > 0) {
    y = para(doc, [
      { t: "In recognition of your talent, we are pleased to announce that you are also eligible for a scholarship up to " },
      { t: `INR ${inr(sch.total)}`, b: true }, { t: " out of which " }, { t: `INR ${inr(sch.year1)}`, b: true },
      { t: " is applicable in Year 1. Students can be eligible for remaining scholarship basis year end evaluation as per criteria mentioned in T&C below." },
    ], y + 6);
  }
  y = h3(doc, "Steps to Accept the Acceptance Letter and Make Payment of Seat Blocking Fee", y + 12);
  y = numberedFlat(doc, [
    [{ t: "Log on to your student dashboard: " }, { t: SEASON.applyLink, link: SEASON.applyLink }],
    [{ t: "You will see a button to pay the fee on the main page – ‘Pay Seat Blocking Fee’." }],
    [{ t: "You can make the payment through UPI, Credit / Debit card or online bank transfer." }],
    [{ t: "Send across a signed copy of this Acceptance Letter by replying to the Acceptance Letter email and sharing details of payment made." }],
  ], y + 6);
  y = para(doc, [{ t: "Date of Joining:", b: true }, { t: " First Week of August 2027 (Tentative and subject to change). You will keep getting regular updates about the induction program and reporting date from us via email." }], y + 3);
  y = para(doc, [{ t: "Campus Location:", b: true }, { t: ` ${c.address}` }], y + 6);
  y = para(doc, [{ t: "Acceptance and Scholarship Validity:", b: true }, { t: " This Acceptance Letter, along with the accompanying scholarship benefits (if any), remains valid for " }, { t: `${SEASON.validDays} days`, b: true }, { t: " from the date the letter is received." }], y + 6);
  para(doc, [{ t: `We have limited intake capacity and the Acceptance Letters are being released in order of priority. In case you choose not to accept the offer within the stipulated period of ${SEASON.validDays} days, we shall extend the offer to candidates in the waiting list and your Acceptance Letter would stand automatically cancelled.` }], y + 6);

  // page 2 · hostel, laptop, refund policy
  doc.addPage({ size: "A4", margin: 0 });
  y = h2(doc, "HOSTEL ACCOMMODATION", 57);
  y = para(doc, [{ t: "Vedam School of Technology recommends students to stay in the University provided accommodation." }], y + 7);
  y = para(doc, [{ t: "You can find details about hostel fees on the campus page of our website. Our website lists the accommodation charges only. Mess charges are additional. Estimated cost is INR 5,500/Month." }], y + 6);
  y = para(doc, [{ t: "University accommodation has limited bed capacity and is allocated on a first come first basis. Hence we recommend booking the same in advance." }], y + 6);
  y = para(doc, [{ t: "Should you wish to stay outside of the university premises, the Vedam team shall help you out with alternative accommodation options as well. We shall share details about the same in the near future." }], y + 6);
  y = noteBox(doc, [{ t: "NOTE:", b: true }, { t: " Please refer to Refund Policy on Page 2 and Terms & Conditions on Page 3. Students and parents are encouraged to review these terms carefully before making any decisions." }], y + 12);
  y = h2(doc, "LAPTOP/MACBOOK", y + 14);
  y = para(doc, [{ t: "A laptop is not included in the course fee. Students are required to bring their own laptop to ensure they can seamlessly follow the curriculum. The recommended technical specifications will be shared soon. Alternatively, students can purchase a MacBook through Vedam at a highly subsidised price." }], y + 7);
  y = h2(doc, "REFUND POLICY FOR EARLY INTAKE", y + 12);
  y = para(doc, [{ t: "This policy applies solely to seat blocking fees and does not cover other fees or charges unless explicitly mentioned." }], y + 7);
  y = bullets(doc, [
    [{ t: "Students must submit an official refund request via email to " }, { t: "connect@vedam.org", b: true }, { t: " from their registered email ID. The request must include payment details and the reason for the refund." }],
    [{ t: "Refunds will be credited to a designated bank account, and students must provide accurate bank details with proof. The institution is not responsible for refunds processed with incorrect details provided by the student or parent." }],
    [{ t: "Special consideration refund requests will be processed only after verification and must be submitted within the deadline. Such requests must be made within 14 days of the official Class 12th result announcement date." }],
    [{ t: "VSAT Exam Fee is non-refundable. Semester fees, if paid, are refundable as per the UGC Refund Policy 2025-26 or any updates made to the same afterwards. Refunds, if approved, will be processed in 45 days from the approval date." }],
  ], y + 6, "•");
  y = blackBar(doc, "1. Early Intake Refund Requests", y + 4);
  y = para(doc, [{ t: "For any student who has made seat blocking fee payment:" }], y + 5);
  y = table(doc, [193.2, 322.1], ["Request Made", "Policy Guideline (% Refund of Seat Block Fee applicable)"], [
    ["On or before 31st March 2027", "90% Refund"],
    ["1st April - 30th April", "75% Refund"],
    ["1st May to Orientation Start Day", "50% Refund"],
    ["From Orientation Day 1 Onwards", "0% Refund"],
  ], y + 6);
  y = blackBar(doc, "2. Unique Consideration Refund Requests", y + 10);
  y = para(doc, [{ t: `For students pursuing class 12th in ${SEASON.classOf}, in the case where the student’s final class 12th score is below 50%.` }], y + 5);
  table(doc, [327.1, 188.2], ["Criteria", "Policy Guideline (% Refund of Seat Block Fee)"], [
    ["Requests made within 14 days of the official Class 12th result announcement date.", "90% Refund"],
  ], y + 6);

  // page 3 · terms & conditions + signature
  doc.addPage({ size: "A4", margin: 0 });
  y = h2(doc, "STANDARD TERMS & CONDITIONS", 54);
  y = numbered(doc, [
    { segs: [{ t: "Candidates should be eligible as per university guidelines. If the candidate is still pursuing class 12th, however, provisional admission will be granted till submission of final result and documents." }] },
    { segs: [{ t: "Apart from the Vedam School of Technology Scholarship Program, no other scholarship (monetary / voucher / accessories) is offered by Vedam School of Technology. In case you are offered any other kind of scholarship, it will be considered fraudulent activity." }] },
    { segs: [{ t: `Any announcement regarding the commencement of the classes, orientation, community engagement programs, etc. will be made only through our official email. The B.Tech in Computer Science [AI] degree is being offered by ${c.tcUniversity}.` }] },
    { segs: [{ t: "Vedam School of Technology is not a franchisee or an affiliated college. We work with universities to provide industry-ready education." }] },
    { segs: [{ t: "Your seat will only be booked when you pay the Seat Blocking Fee mentioned in this letter." }] },
    { segs: [{ t: "Students must compulsorily upload their documents online (as required by the college) on the Vedam School of Technology website to be eligible for registration formalities." }] },
    { segs: [{ t: "It is mandatory to make the complete first sem fee payment before the classes commence. No such student with dues pending will be allowed in the class. In case there is a delay in fee payment as per the schedule mentioned, you will be required to make late payment charges." }] },
    { segs: [{ t: "Scholarship Support, if any, shall be released in four equal parts at the start of each academic year." }] },
    { segs: [{ t: "Scholarship is renewed each academic year on the condition of:" }],
      sub: ["Students maintaining a minimum requirement of 80% attendance.", "Above 75% (or equivalent CGPA) academic scores.", "Timely clearance of all dues."] },
    { segs: [{ t: "The scholarship, if any, is independent of mess and hostel fees, and does not provide coverage for them." }] },
    { segs: [{ t: `The Acceptance Letter and scholarship is valid only for ${SEASON.validDays} days from the date the letter is received. Non-acceptance within stipulated period results in automatic cancellation.` }] },
    { segs: [{ t: "In case a candidate seeks refund against his/her college admission, the refund policy as mentioned on Page 2 shall be applicable." }] },
  ], y + 9);
  y = para(doc, [{ t: "Once again, congratulations on this incredible achievement! We are thrilled to welcome you into the Vedam School community and cannot wait to see the impact you will make." }], y + 3);
  y = para(doc, [{ t: "In case you have any query/issue, you can reach out to us at " }, { t: "connect@vedam.org", b: true }, { t: "." }], y + 6);
  y = para(doc, [{ t: "You can confirm your acceptance of this Acceptance Letter by signing below and replying to your Acceptance Letter mail by sending a digital image of the signed letter." }], y + 6);
  y = para(doc, [{ t: "By signing this document, you confirm that all the information provided on the Vedam portal is accurate and up to date. Any discrepancies or inaccuracies may result in the cancellation of your scholarship and automatic termination of your admission." }], y + 6);
  y += 20;
  for (const [label, line] of [["Name:", " ___________________________"], ["Date of Signature:", " __________________"], ["Signature:", " __________________________"]]) {
    y = para(doc, [{ t: label, b: true }, { t: line }], y) + 6;
  }

  // page 4 · Annexure 1
  doc.addPage({ size: "A4", margin: 0 });
  y = h2(doc, "ANNEXURE 1", 54);
  y = h3(doc, `Course Fee Structure of ${SEASON.longYears}`, y + 12);
  const dash = Array(7).fill("–");
  y = annexure1(doc, [
    ["Seat Block Fee", inr(SEASON.seatBlock), ...dash, inr(SEASON.seatBlock)],
    ["Refundable Security Deposit", inr(SEASON.deposit), ...dash, inr(SEASON.deposit)],
    ["Upskilling Fee", ...c.upskilling.map(inr), inr(c.upskillingTotal)],
    ["Sub Total", ...c.subTotals.map(inr), inr(c.subTotal)],
    ["Tuition Fee", ...c.collegeFees.map(inr), inr(c.collegeTotal)],
    ["Payable Course Fee", ...c.payable.map(inr), inr(c.courseFee)],
    ["Due Date (Tentative)", ...SEASON.semesterDueShort, ""],
  ], y + 8);
  y = para(doc, [{ t: "1.", b: true }, { t: " The total program fee consists of two independent components: " }, { t: "College Fee", b: true }, { t: " payable to the college and " }, { t: "Vedam Program Fee", b: true }, { t: " payable to Vedam. Each component is governed by its respective policies." }], y + 9);
  y = para(doc, [{ t: "2.", b: true }, { t: ` Seat Blocking Amount is adjusted against the first-semester fee. The Refundable Security Deposit of ₹${inr(SEASON.deposit)} is payable with Semester 1 and is refundable. Total Vedam fees (Seat Block + Security Deposit + Upskilling) = ₹${inr(c.subTotal)}.` }], y + 6);
  y = h3(doc, "Additional Fee Components", y + 12);
  if (c.ol2AddOn.intro) y = para(doc, [{ t: c.ol2AddOn.intro }], y + 6, { size: 8.6, color: "#555555" });
  y = table(doc, [224.1, 114.7, 176.5], ["Fee Component", "Amount", "Payable"], addOnRows(c.ol2AddOn.rows), y + 7);
  noteBox(doc, [{ t: "The total course fee of " }, { t: `₹${inr(c.courseFee)}`, b: true }, { t: " includes both the tuition fee and the upskilling fee. It does not include the hostel and mess fee. Scholarship, if any, is applicable only on the Course Fee." }], y + 16);

  doc.end();
  return done;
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
    const opts: PDFKit.Mixins.TextOptions = { width: w, lineGap: gap, continued: !last, link: s.link ?? null, underline: false };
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
    y = para(doc, segs, y, { x: X + indent, size: LIST_PT, lh: LIST_LH }) + 3.7;
  }
  return y;
}

function marker(doc: Doc, mark: "•" | "◦", x: number, y: number) {
  const cy = y + LIST_PT * 0.62;
  if (mark === "•") doc.circle(x, cy, 1.8).fill(BODY);
  else doc.circle(x, cy, 2).lineWidth(0.7).strokeColor(BODY).stroke();
}

/** "1. text" list, as the templates draw ordered lists. Returns the y below it. */
function numberedFlat(doc: Doc, items: Seg[][], y: number): number {
  return numbered(doc, items.map((segs) => ({ segs })), y);
}

function numbered(doc: Doc, items: { segs: Seg[]; sub?: string[] }[], y: number): number {
  items.forEach((it, i) => {
    const n = `${i + 1}.`;
    doc.font("R").fontSize(LIST_PT).fillColor(BODY);
    doc.text(n, X + 17 - doc.widthOfString(n) - 3, y, { lineBreak: false });
    y = para(doc, it.segs, y, { x: X + 17, size: LIST_PT, lh: LIST_LH }) + 3.7;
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
  const th = doc.heightOfString(text, { width: w - 12, align: "center" });
  doc.text(text, x + 6, y + (h - th) / 2, { width: w - 12, align: "center" });
}

/**
 * Template table: grey bold header row and first column, white cells, light grid. Rows grow for wrapped text.
 * Returns the y below it.
 */
function table(doc: Doc, cols: number[], head: string[], rows: string[][], y: number, o: { boldLastRow?: boolean } = {}): number {
  const xs = cols.map((_, i) => X + cols.slice(0, i).reduce((a, b) => a + b, 0));
  const rowH = (cells: string[], bold: boolean) => Math.max(18.75, ...cells.map((t, i) =>
    doc.font(bold ? "S" : "R").fontSize(TAB_PT).heightOfString(t, { width: cols[i] - 12 }) + 7));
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
  const cols = [130.6, ...Array(8).fill(42.9), 41.5];
  const xs = cols.map((_, i) => X + cols.slice(0, i).reduce((a, b) => a + b, 0));
  const size = 7.2;
  const h = 17.6;
  const box = (x: number, w: number, bg: string) => {
    doc.rect(x, y, w, h).fill(bg);
    doc.rect(x, y, w, h).lineWidth(0.75).strokeColor(GRID).stroke();
  };
  const put = (t: string, x: number, w: number, font: string, color: string, align: "center" | "left") => {
    doc.font(font).fontSize(size).fillColor(color);
    const tw = doc.widthOfString(t);
    const tx = align === "center" ? x + (w - tw) / 2 : x + 4.5;
    doc.text(t, tx, y + (h - doc.currentLineHeight()) / 2, { lineBreak: false });
  };
  const head = ["Fees Component", ...Array.from({ length: 8 }, (_, i) => `Sem ${i + 1}`), "Total"];
  head.forEach((t, i) => { box(xs[i], cols[i], SHADE); put(t, xs[i], cols[i], "S", BODY, "center"); });
  y += h;
  for (const r of rows) {
    const strong = r[0] === "Sub Total" || r[0] === "Payable Course Fee";
    r.forEach((t, i) => {
      box(xs[i], cols[i], i === 0 ? SHADE : "#FFFFFF");
      if (!t) return;
      if (i === 0) put(t, xs[0], cols[0], "S", BODY, "left");
      else put(t, xs[i], cols[i], strong || (i === cols.length - 1 && r[0] !== "Due Date (Tentative)") ? "B" : "R", INK, "center");
    });
    y += h;
  }
  return y;
}
