import { describe, expect, it } from "vitest";
import { ADD_ON_INTRO, CAMPUS_LETTER, SEASON, campusKey, inr, letterDate, letterFileName, letterKind, offerDays, scholarship, sem1Balance } from "./offer-letter";
import { buildOfferLetterPdf } from "./offer-letter-pdf";

const PUNE = CAMPUS_LETTER.pune;
const GGN = CAMPUS_LETTER.gurugram;
const sum = (a: number[]) => a.reduce((x, y) => x + y, 0);

describe("offer letters · scholarship (OL2)", () => {
  it("Pune 40% (approved sample, Chiranth Gowda): up to INR 7,54,000, INR 1,88,500 in Year 1", () => {
    expect(scholarship(PUNE, 40)).toEqual({ pct: 40, total: 754000, year1: 188500 });
  });
  it("Gurugram 40% (approved sample, Joyjeet Banerjee): up to INR 7,34,000, INR 1,83,500 in Year 1", () => {
    expect(scholarship(GGN, 40)).toEqual({ pct: 40, total: 734000, year1: 183500 });
  });
  it("on the course fee (₹18,85,000 / ₹18,35,000), whole rupees, Year 1 = a quarter", () => {
    expect(scholarship(PUNE, 37.5)).toEqual({ pct: 37.5, total: 706875, year1: 176719 });
    expect(scholarship(GGN, "20")).toEqual({ pct: 20, total: 367000, year1: 91750 });
  });
  it("no scholarship, too much and bad input never give odd numbers", () => {
    expect(scholarship(PUNE, 0)).toEqual({ pct: 0, total: 0, year1: 0 });
    expect(scholarship(PUNE, null).total).toBe(0);
    expect(scholarship(PUNE, "abc").total).toBe(0);
    expect(scholarship(PUNE, -5).total).toBe(0);
    expect(scholarship(GGN, 150)).toEqual({ pct: 100, total: 1835000, year1: 458750 });
  });
});

describe("offer letters · fee tables copied from the approved templates (16 Dec 2026)", () => {
  it("tuition fee (OL1 Annexure A = OL2 Tuition Fee row): Pune ₹1,50,000 × 8 = ₹12,00,000; Gurugram ₹1,00,000 + ₹1,34,500 × 7 = ₹10,41,500", () => {
    expect(PUNE.collegeFees).toEqual(Array(8).fill(150000));
    expect(sum(PUNE.collegeFees)).toBe(PUNE.collegeTotal);
    expect(PUNE.collegeTotal).toBe(1200000);
    expect(GGN.collegeFees).toEqual([100000, ...Array(7).fill(134500)]);
    expect(sum(GGN.collegeFees)).toBe(GGN.collegeTotal);
    expect(GGN.collegeTotal).toBe(1041500);
  });

  it("OL2 Annexure 1, Pune: every row and total as printed, and they add up", () => {
    expect(PUNE.upskilling).toEqual([106250, 75536, 75536, 75536, 75536, 75536, 75535, 75535]);
    expect(sum(PUNE.upskilling)).toBe(PUNE.upskillingTotal);
    expect(PUNE.upskillingTotal).toBe(635000);
    expect(PUNE.payable).toEqual([306250, 225536, 225536, 225536, 225536, 225536, 225535, 225535]);
    expect(sum(PUNE.payable)).toBe(PUNE.courseFee);
    expect(PUNE.courseFee).toBe(1885000);
  });

  it("OL2 Annexure 1, Gurugram: every row and total as printed, and they add up", () => {
    expect(GGN.upskilling).toEqual([119813, 89099, 89098, 89098, 89098, 89098, 89098, 89098]);
    expect(sum(GGN.upskilling)).toBe(GGN.upskillingTotal);
    expect(GGN.upskillingTotal).toBe(743500);
    expect(GGN.payable).toEqual([269813, 223599, 223598, 223598, 223598, 223598, 223598, 223598]);
    expect(sum(GGN.payable)).toBe(GGN.courseFee);
    expect(GGN.courseFee).toBe(1835000);
  });

  it("each semester: Total Payable = (Seat Blocking Fee in Sem 1) + Upskilling Fee + Tuition Fee; three parts make the course fee", () => {
    for (const c of [PUNE, GGN]) {
      c.payable.forEach((v, i) => expect(v).toBe((i === 0 ? SEASON.seatBlock : 0) + c.upskilling[i] + c.collegeFees[i]));
      expect(c.courseFee).toBe(SEASON.seatBlock + c.upskillingTotal + c.collegeTotal);
    }
  });

  it("Annexure 1 note 2: the balance Semester 1 fee after the Seat Blocking Fee (₹2,56,250 Pune, ₹2,19,813 Gurugram)", () => {
    expect(sem1Balance(PUNE)).toBe(256250);
    expect(sem1Balance(GGN)).toBe(219813);
  });

  it("add-on fees: one list per campus, the same in both letters", () => {
    expect(PUNE.addOn.map((r) => [r.label, r.amount, r.when])).toEqual([
      ["Application Fee", 1500, "One-time"], ["Registration Fee", 5000, "One-time"], ["Sports Activity Fee", 5000, "One-time"], ["Examination Fee", 3000, "Every semester"],
    ]);
    expect(GGN.addOn.map((r) => [r.label, r.amount, r.when])).toEqual([["Application Fee", 1500, "One-time"], ["Admission Fee", 45000, "One-time"], ["Examination Fee", 4000, "Every semester"]]);
    expect(ADD_ON_INTRO).toBe("Add-on fees are payable directly to the University and are not part of the course fee:");
  });

  it("season: batch of 2027–31, 8 due dates, 7 days, ₹50,000 Seat Blocking Fee, the links the letters carry", () => {
    expect(SEASON.classOf).toBe(2027);
    expect([SEASON.shortYears, SEASON.longYears]).toEqual(["2027–31", "2027–2031"]);
    expect(SEASON.semesterDue).toEqual(["Jul 26, 2027", "Nov 15, 2027", "Apr 15, 2028", "Nov 15, 2028", "Apr 15, 2029", "Nov 15, 2029", "Apr 15, 2030", "Nov 15, 2030"]);
    expect(SEASON.semesterDueShort).toEqual(["26 Jul 27", "15 Nov 27", "15 Apr 28", "15 Nov 28", "15 Apr 29", "15 Nov 29", "15 Apr 30", "15 Nov 30"]);
    expect([SEASON.validDays, SEASON.seatBlock]).toEqual([7, 50000]);
    expect("deposit" in SEASON).toBe(false); // the Refundable Security Deposit is no longer part of the letters
    expect(SEASON.ugcRefundPolicy).toBe("https://www.ugc.gov.in/pdfnews/1857727_Fee-Refund-Policy-2025-26.pdf");
    expect(PUNE.campusPage).toBe("https://www.vedam.org/program/vst-adypu-pune");
    expect(GGN.campusPage).toBe("https://www.vedam.org/program/vst-gurugram");
    expect(PUNE.university).toBe("Ajeenkya DY Patil University, Pune");
    expect(GGN.university).toBe("Sushant University, Gurgaon");
  });
});

describe("offer letters · helpers", () => {
  it("Indian grouping", () => {
    expect(inr(1885000)).toBe("18,85,000");
    expect(inr(221250)).toBe("2,21,250");
    expect(inr(600)).toBe("600");
  });
  it("letter date: the release day in IST, else today", () => {
    expect(letterDate("2026-12-15T06:00:00Z")).toBe("15 December 2026");
    expect(letterDate("2026-12-14T19:00:00Z")).toBe("15 December 2026"); // 12:30 am IST
    expect(letterDate(null, new Date("2026-12-01T10:00:00Z"))).toBe("1 December 2026");
    expect(letterDate("not a date", new Date("2026-12-01T10:00:00Z"))).toBe("1 December 2026");
  });
  it("days the offer is valid (IST calendar days, deadline 11:59 pm IST)", () => {
    expect(offerDays("2026-11-23T10:00:00Z", "2026-11-25T18:29:59Z", 9)).toBe(2);
    expect(offerDays("2026-11-23T18:20:00Z", "2026-11-28T18:29:59Z", 9)).toBe(5);
    expect(offerDays(null, "2026-11-28T18:29:59Z", 5)).toBe(5);
    expect(offerDays("2026-11-28T18:29:59Z", "2026-11-23T10:00:00Z", 5)).toBe(5);
  });
  it("campus key, letter kind and file names (as the approved samples)", () => {
    expect(campusKey("Ajeenkya DY Patil University — Pune")).toBe("pune");
    expect(campusKey("Sushant University — Gurgaon")).toBe("gurugram");
    expect(campusKey("Mumbai")).toBeNull();
    expect(letterKind("ol1")).toBe("ol1");
    expect(letterKind("OL1")).toBeNull();
    expect(letterKind(undefined)).toBeNull();
    expect(letterFileName("ol1", "pune", "Chiranth Gowda")).toBe("EarlyIntake_OL1_ADYPU_Provisional_Offer_Chiranth_Gowda.pdf");
    expect(letterFileName("ol2", "pune", "Chiranth Gowda")).toBe("EarlyIntake_OL2_Vedam_Provisional_Offer_Chiranth_Gowda.pdf");
    expect(letterFileName("ol1", "gurugram", "Joyjeet Banerjee")).toBe("EarlyIntake_OL1_SU_Provisional_Offer_Joyjeet_Banerjee.pdf");
    expect(letterFileName("ol2", "gurugram", "Joyjeet Banerjee")).toBe("EarlyIntake_OL2_Vedam_Provisional_Offer_Joyjeet_Banerjee.pdf");
    expect(letterFileName("ol2", "pune", "../../etc/passwd")).toBe("EarlyIntake_OL2_Vedam_Provisional_Offer_etc_passwd.pdf");
    expect(letterFileName("ol1", "pune", null)).toBe("EarlyIntake_OL1_ADYPU_Provisional_Offer.pdf");
  });
});

describe("offer letters · PDF", () => {
  it("OL1 is 2 A4 pages and OL2 is 4, for both campuses, with and without a scholarship", async () => {
    for (const campus of ["pune", "gurugram"] as const) {
      for (const [kind, pages] of [["ol1", 2], ["ol2", 4]] as const) {
        for (const pct of [40, 0]) {
          const pdf = await buildOfferLetterPdf({ kind, name: "Ravi Kumar", campus, pct, releasedAt: "2026-12-16T06:00:00Z" });
          const s = pdf.toString("latin1");
          expect(s.startsWith("%PDF-")).toBe(true);
          expect(s).toMatch(new RegExp(`/Type /Pages[\\s\\S]*?/Count ${pages}`));
          expect(s).toContain("/MediaBox [0 0 595.28 841.89]");
          expect(s).toContain("Selawik");
          expect(pdf.length).toBeLessThan(400_000);
        }
      }
    }
  }, 60_000);

  it("links: both letters link the UGC refund policy; only OL2 links the dashboard and its campus page", async () => {
    const links = async (kind: "ol1" | "ol2", campus: "pune" | "gurugram") =>
      (await buildOfferLetterPdf({ kind, name: "Ravi Kumar", campus, pct: 40, releasedAt: "2026-12-16T06:00:00Z" })).toString("latin1");
    for (const campus of ["pune", "gurugram"] as const) {
      const ol1 = await links("ol1", campus);
      const ol2 = await links("ol2", campus);
      expect(ol1).toContain(`/URI (${SEASON.ugcRefundPolicy})`);
      expect(ol2).toContain(`/URI (${SEASON.ugcRefundPolicy})`);
      expect(ol1).not.toContain("/URI (https://one.vedam.org/apply)"); // the university letter no longer sends students to the dashboard
      expect(ol2).toContain("/URI (https://one.vedam.org/apply)");
      expect(ol2).toContain(`/URI (${CAMPUS_LETTER[campus].campusPage})`);
      expect(ol1).not.toContain("vedam.org/program");
    }
    expect(await links("ol2", "pune")).not.toContain(GGN.campusPage);
  }, 60_000);
});
