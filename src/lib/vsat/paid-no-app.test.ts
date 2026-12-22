import { describe, expect, it } from "vitest";
import { PNA_CAMPUSES, PNA_CAMPUS_LABEL, csvSafe, pnaCsv, pnaDate, pnaOptions, pnaRequest, type PnaRow } from "./paid-no-app";

const row = (o: Partial<PnaRow> = {}): PnaRow => ({
  lead_id: "l1", name: "Asha Rao", mobile: "+91 98765 22201", email: "asha@example.invalid", city: "Indore", state: "MP",
  school: "DPS", bdm: "Ravi", campus: "pune", source: "schoolconnect", via: "partner", paid_at: "2026-12-20T06:30:00Z", days: 2, ...o,
});

describe("pnaRequest", () => {
  it("sends nothing for an empty view", () => {
    expect(pnaRequest({})).toEqual({});
  });
  it("trims the search and leaves out one that is too short", () => {
    expect(pnaRequest({ search: "  asha " })).toEqual({ search: "asha" });
    expect(pnaRequest({ search: " a " })).toEqual({});
  });
  it("cuts a long search to 100 characters", () => {
    expect((pnaRequest({ search: "x".repeat(150) }).search as string).length).toBe(100);
  });
  it("keeps only known campuses and paid-via values", () => {
    expect(pnaRequest({ campuses: ["pune", "delhi"], via: ["partner", "bank"] })).toEqual({ campuses: ["pune"], via: ["partner"] });
  });
  it("sends a whole, non-negative offset only when it is not 0", () => {
    expect(pnaRequest({ offset: 0 })).toEqual({});
    expect(pnaRequest({ offset: 50.7 })).toEqual({ offset: 50 });
    expect(pnaRequest({ offset: -5 })).toEqual({});
  });
});

describe("pnaOptions", () => {
  it("lists values with a count, plus picked ones, in the fixed order", () => {
    const o = pnaOptions(PNA_CAMPUSES, PNA_CAMPUS_LABEL, { none: 3, pune: 5 }, ["gurugram"]);
    expect(o).toEqual([
      { value: "pune", label: "Pune", count: 5 },
      { value: "gurugram", label: "Gurugram", count: 0 },
      { value: "none", label: "No campus", count: 3 },
    ]);
  });
  it("shows no counts before the first answer", () => {
    expect(pnaOptions(PNA_CAMPUSES, PNA_CAMPUS_LABEL, undefined, ["pune"])).toEqual([{ value: "pune", label: "Pune", count: null }]);
  });
});

describe("pnaDate", () => {
  it("formats in IST", () => {
    expect(pnaDate("2026-12-21T20:00:00Z")).toBe("22 Dec 2026");
  });
  it("is empty for nothing or a bad date", () => {
    expect(pnaDate(null)).toBe("");
    expect(pnaDate("not a date")).toBe("");
  });
});

describe("csvSafe", () => {
  it("keeps phone numbers and ordinary text", () => {
    expect(csvSafe("+91 98765 22201")).toBe("+91 98765 22201");
    expect(csvSafe("-5")).toBe("-5");
    expect(csvSafe("Asha")).toBe("Asha");
  });
  it("defuses cells a spreadsheet would run as a formula", () => {
    expect(csvSafe("=HYPERLINK(\"x\")")).toBe("'=HYPERLINK(\"x\")");
    expect(csvSafe("@SUM(A1)")).toBe("'@SUM(A1)");
    expect(csvSafe("+cmd|x")).toBe("'+cmd|x");
    expect(csvSafe("-2+3")).toBe("'-2+3");
  });
});

describe("pnaCsv", () => {
  it("writes the header and one quoted line per student", () => {
    const lines = pnaCsv([row(), row({ name: 'Ka"ran', campus: "none", via: "other", days: null, paid_at: null, school: null })]).split("\n");
    expect(lines[0]).toBe('"Name","Mobile","Email","City","State","School","BDM","Campus","Source","Paid via","Paid on","Days since paid"');
    expect(lines[1]).toBe('"Asha Rao","+91 98765 22201","asha@example.invalid","Indore","MP","DPS","Ravi","Pune","schoolconnect","Elevate","20 Dec 2026","2"');
    expect(lines[2]).toBe('"Ka""ran","+91 98765 22201","asha@example.invalid","Indore","MP","","Ravi","No campus","schoolconnect","Other","",""');
  });
  it("defuses a formula in a name", () => {
    expect(pnaCsv([row({ name: "=1+1" })]).split("\n")[1].startsWith("\"'=1+1\"")).toBe(true);
  });
});
