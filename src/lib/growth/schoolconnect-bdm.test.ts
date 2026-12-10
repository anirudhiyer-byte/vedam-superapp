import { describe, expect, it } from "vitest";
import {
  bdmTotals, codeValue, conversion, fmtDay, normaliseReport, stageLabel, studentsOf, type BdmStudent,
} from "./schoolconnect-bdm";

const stu = (p: Partial<BdmStudent>): BdmStudent => ({
  bdm_key: "a", bdm: "A", coupon: "AA750", user_id: null, full_name: null, email: null, phone: null,
  paid_on: null, amount: null, application_no: null, enrollment_stage: null, enrolled: false, ...p,
});

describe("normaliseReport", () => {
  it("keeps a full answer as it is", () => {
    const r = normaliseReport({
      bdms: [{ key: "shubham raut", bdm: "Shubham Raut", paid: 6, enrolled: 1,
               codes: [{ code: "SRBDM750", amount: 750, discount_type: "flat", active: true, used_count: 6, paid: 6, enrolled: 1 }] }],
      students: [{ bdm_key: "shubham raut", bdm: "Shubham Raut", coupon: "SRBDM750", user_id: "VED-1", full_name: "X",
                   email: "x@example.invalid", phone: "+91999", paid_on: "2026-12-01", amount: 250, application_no: "A1",
                   enrollment_stage: "approved", enrolled: true }],
    });
    expect(r.bdms[0]).toEqual({ key: "shubham raut", bdm: "Shubham Raut", paid: 6, enrolled: 1,
      codes: [{ code: "SRBDM750", amount: 750, discount_type: "flat", active: true, used_count: 6, paid: 6, enrolled: 1 }] });
    expect(r.students[0].enrolled).toBe(true);
    expect(r.students[0].amount).toBe(250);
  });

  it("never throws on a missing or odd answer", () => {
    expect(normaliseReport(null)).toEqual({ bdms: [], students: [] });
    expect(normaliseReport("x")).toEqual({ bdms: [], students: [] });
    const r = normaliseReport({ bdms: [{ paid: "3", codes: [{ amount: "500.00" }] }], students: [{ amount: "250.00", enrolled: "true" }] });
    expect(r.bdms[0].paid).toBe(3);
    expect(r.bdms[0].codes[0].amount).toBe(500);
    expect(r.bdms[0].codes[0].active).toBeNull();
    expect(r.students[0].amount).toBe(250);
    expect(r.students[0].enrolled).toBe(false); // only a real true counts as enrolled
  });

  it("turns empty strings into null", () => {
    expect(normaliseReport({ students: [{ email: "", phone: null }] }).students[0]).toMatchObject({ email: null, phone: null });
  });
});

describe("totals and conversion", () => {
  it("adds BDMs, codes, paid and enrolled", () => {
    const b = normaliseReport({ bdms: [
      { key: "a", bdm: "A", paid: 6, enrolled: 2, codes: [{ code: "A500" }, { code: "A750" }] },
      { key: "b", bdm: "B", paid: 5, enrolled: 0, codes: [{ code: "B750" }] },
    ] }).bdms;
    expect(bdmTotals(b)).toEqual({ bdms: 2, codes: 3, paid: 11, enrolled: 2 });
    expect(bdmTotals([])).toEqual({ bdms: 0, codes: 0, paid: 0, enrolled: 0 });
  });

  it("shows a percentage, and a dash when nobody paid", () => {
    expect(conversion(6, 2)).toBe("33.3%");
    expect(conversion(5, 0)).toBe("0.0%");
    expect(conversion(0, 0)).toBe("—");
  });

  it("writes the coupon value", () => {
    expect(codeValue({ amount: 750, discount_type: "flat" })).toBe("₹750 off");
    expect(codeValue({ amount: 1000, discount_type: "flat" })).toBe("₹1,000 off");
    expect(codeValue({ amount: 10, discount_type: "percent" })).toBe("10% off");
  });
});

describe("studentsOf", () => {
  const all = [
    stu({ bdm_key: "a", full_name: "Riya Shah", coupon: "SRBDM750", email: "riya@example.invalid" }),
    stu({ bdm_key: "a", full_name: "Aman", coupon: "SRBDM500", phone: "+919811" }),
    stu({ bdm_key: "b", full_name: "Kabir", coupon: "YKBDM750", application_no: "VSAT-77" }),
  ];

  it("picks one BDM, or everyone with null", () => {
    expect(studentsOf(all, "a", "").map((s) => s.full_name)).toEqual(["Riya Shah", "Aman"]);
    expect(studentsOf(all, null, "")).toHaveLength(3);
    expect(studentsOf(all, "zz", "")).toEqual([]);
  });

  it("searches name, email, phone, coupon and application, any case, trimmed", () => {
    expect(studentsOf(all, "a", "  RIYA ").map((s) => s.full_name)).toEqual(["Riya Shah"]);
    expect(studentsOf(all, "a", "srbdm500").map((s) => s.full_name)).toEqual(["Aman"]);
    expect(studentsOf(all, "a", "9811").map((s) => s.full_name)).toEqual(["Aman"]);
    expect(studentsOf(all, null, "vsat-77").map((s) => s.full_name)).toEqual(["Kabir"]);
    expect(studentsOf(all, "b", "riya")).toEqual([]);
  });
});

describe("display text", () => {
  it("names the enrolment stage", () => {
    expect(stageLabel({ enrollment_stage: "approved", application_no: "A1" })).toBe("Enrolled");
    expect(stageLabel({ enrollment_stage: "initiated", application_no: "A1" })).toBe("Started");
    expect(stageLabel({ enrollment_stage: null, application_no: "A1" })).toBe("Not started");
    expect(stageLabel({ enrollment_stage: null, application_no: null })).toBe("No application");
    expect(stageLabel({ enrollment_stage: "something_new", application_no: "A1" })).toBe("something_new");
  });

  it("writes the paid day without shifting it", () => {
    expect(fmtDay("2026-12-01")).toBe("1 Dec 2026");
    expect(fmtDay("2093-03-11")).toBe("11 Mar 2093");
    expect(fmtDay(null)).toBe("—");
    expect(fmtDay("not a date")).toBe("not a date");
    expect(fmtDay("2026-13-01")).toBe("2026-13-01");
  });
});
