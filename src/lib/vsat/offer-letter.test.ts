import { describe, expect, it } from "vitest";
import { CAMPUS_LETTER, SEASON, campusKey, inr, letterDate, letterFileName, letterKind, offerDays, scholarship } from "./offer-letter";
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

describe("offer letters · fee tables copied from the approved templates", () => {
  it("OL1 college fees: Pune ₹1,50,000 × 8 = ₹12,00,000; Gurugram ₹1,00,000 + ₹1,34,500 × 7 = ₹10,41,500", () => {
    expect(PUNE.collegeFees).toEqual(Array(8).fill(150000));
    expect(sum(PUNE.collegeFees)).toBe(PUNE.collegeTotal);
    expect(PUNE.collegeTotal).toBe(1200000);
    expect(GGN.collegeFees).toEqual([100000, ...Array(7).fill(134500)]);
    expect(sum(GGN.collegeFees)).toBe(GGN.collegeTotal);
    expect(GGN.collegeTotal).toBe(1041500);
  });

  it("OL2 Annexure 1, Pune: every row and total as printed, and they add up", () => {
    expect(PUNE.upskilling).toEqual([106250, ...Array(7).fill(71250)]);
    expect(sum(PUNE.upskilling)).toBe(PUNE.upskillingTotal);
    expect(PUNE.upskillingTotal).toBe(605000);
    expect(PUNE.subTotal).toBe(685000);
    expect(sum(PUNE.subTotals)).toBe(PUNE.subTotal);
    expect(PUNE.courseFee).toBe(1885000);
    expect(sum(PUNE.payable)).toBe(PUNE.courseFee);
    expect(PUNE.payable[0]).toBe(336250);
  });

  it("OL2 Annexure 1, Gurugram: rows and totals exactly as the template prints them (its rows add up to ₹4 more)", () => {
    expect(GGN.upskilling).toEqual([119813, ...Array(7).fill(84813)]);
    expect(GGN.upskillingTotal).toBe(713500);
    expect(GGN.subTotals).toEqual([199813, ...Array(7).fill(84813)]);
    expect(GGN.subTotal).toBe(793500);
    expect(GGN.payable).toEqual([299813, ...Array(7).fill(219313)]);
    expect(GGN.courseFee).toBe(1835000);
    // as printed in the approved template (owner, 15 Dec 2026: follow the OL exactly)
    expect(sum(GGN.upskilling) - GGN.upskillingTotal).toBe(4);
    expect(sum(GGN.payable) - GGN.courseFee).toBe(4);
  });

  it("each semester: Sub Total = (seat block + deposit in Sem 1) + upskilling; Payable = Sub Total + tuition", () => {
    for (const c of [PUNE, GGN]) {
      c.subTotals.forEach((v, i) => expect(v).toBe(c.upskilling[i] + (i === 0 ? SEASON.seatBlock + SEASON.deposit : 0)));
      c.payable.forEach((v, i) => expect(v).toBe(c.subTotals[i] + c.collegeFees[i]));
      expect(c.courseFee).toBe(c.subTotal + c.collegeTotal);
    }
  });

  it("add-on fees: each letter lists its own (Pune's OL1 and OL2 differ, as in the templates)", () => {
    expect(PUNE.ol1AddOn.rows.map((r) => [r.label, r.amount, r.when])).toEqual([
      ["Application Fee", 600, "Jul 15, 2027"], ["Caution Money", 5000, "Jul 15, 2027"], ["Uniform Fee", 5000, "Jul 15, 2027"], ["Exam Fee (per semester)", 3000, "Every semester"],
    ]);
    expect(PUNE.ol2AddOn.rows.map((r) => [r.label, r.amount, r.when])).toEqual([
      ["Application Fee", 1500, "One-time"], ["Registration Fee", 5000, "One-time"], ["Sports Activity Fee", 5000, "One-time"], ["Examination Fee", 3000, "Every semester"],
    ]);
    for (const a of [GGN.ol1AddOn.rows, GGN.ol2AddOn.rows]) {
      expect(a.map((r) => [r.label, r.amount, r.when])).toEqual([["Application Fee", 1500, "One-time"], ["Admission Fee", 45000, "One-time"], ["Examination Fee", 4000, "Every semester"]]);
    }
    expect(PUNE.ol1AddOn.intro).toBeNull();
    expect(GGN.ol1AddOn.intro).toBe("Additional fees payable directly to the University, over and above the course fee:");
  });

  it("season: class of 2027, 8 due dates, 7 days, ₹50,000 seat block, ₹30,000 deposit", () => {
    expect(SEASON.classOf).toBe(2027);
    expect(SEASON.semesterDue).toEqual(["Jul 26, 2027", "Nov 15, 2027", "Apr 15, 2028", "Nov 15, 2028", "Apr 15, 2029", "Nov 15, 2029", "Apr 15, 2030", "Nov 15, 2030"]);
    expect(SEASON.semesterDueShort).toHaveLength(8);
    expect([SEASON.validDays, SEASON.seatBlock, SEASON.deposit]).toEqual([7, 50000, 30000]);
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
  it("OL1 is 3 A4 pages and OL2 is 4, for both campuses, with and without a scholarship", async () => {
    for (const campus of ["pune", "gurugram"] as const) {
      for (const [kind, pages] of [["ol1", 3], ["ol2", 4]] as const) {
        for (const pct of [40, 0]) {
          const pdf = await buildOfferLetterPdf({ kind, name: "Ravi Kumar", campus, pct, releasedAt: "2026-12-15T06:00:00Z" });
          const s = pdf.toString("latin1");
          expect(s.startsWith("%PDF-")).toBe(true);
          expect(s).toMatch(new RegExp(`/Type /Pages[\\s\\S]*?/Count ${pages}`));
          expect(s).toContain("/MediaBox [0 0 595.28 841.89]");
          expect(s).toContain("/URI (https://one.vedam.org/apply)");
          expect(s).toContain("Selawik");
          expect(pdf.length).toBeLessThan(400_000);
        }
      }
    }
  }, 60_000);
});
