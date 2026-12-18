import { describe, expect, it } from "vitest";
import {
  CSV_HEAD, QUESTION_MAX, callingLabel, checkQuestion, cleanQuestion, codeMessage, csvCell, csvFileName, fmtIst, parseCode,
  pickRequestFields, sourceFromParam, toCsv, type CtcRow,
} from "./request";

describe("sourceFromParam", () => {
  it("only ?from=vedam_org counts as vedam.org; anything else is Vedam One", () => {
    expect(sourceFromParam("vedam_org")).toBe("vedam_org");
    expect(sourceFromParam(null)).toBe("vedam_one");
    expect(sourceFromParam(undefined)).toBe("vedam_one");
    expect(sourceFromParam("VEDAM_ORG")).toBe("vedam_one");
    expect(sourceFromParam("evil.example")).toBe("vedam_one");
  });
});

describe("pickRequestFields", () => {
  it("keeps question + source and drops everything else (user_id, status, prototype keys)", () => {
    const body = JSON.parse('{"question":"q","source":"vedam_org","user_id":"x","status":"called","__proto__":{"admin":true}}');
    expect(pickRequestFields(body)).toEqual({ question: "q", source: "vedam_org" });
  });
  it("leaves missing fields out instead of sending undefined", () => {
    expect(Object.keys(pickRequestFields({ question: "q" }))).toEqual(["question"]);
  });
});

describe("cleanQuestion / checkQuestion", () => {
  it("drops control characters, squeezes 3+ new lines, trims (same as the database)", () => {
    expect(cleanQuestion("  Fees?\u0007 Hostel?\n\n\n\nScholarship please  ")).toBe("Fees? Hostel?\n\nScholarship please");
  });
  it("accepts 10 to 500 characters after cleaning", () => {
    expect(checkQuestion("What are the fees?")).toEqual({ ok: true, value: "What are the fees?" });
    expect(checkQuestion("a".repeat(QUESTION_MAX))).toEqual({ ok: true, value: "a".repeat(QUESTION_MAX) });
  });
  it("refuses too short (spaces do not count), too long, and non-text", () => {
    expect(checkQuestion("   short   ")).toEqual({ ok: false, code: "QUESTION_LENGTH" });
    expect(checkQuestion("")).toEqual({ ok: false, code: "QUESTION_LENGTH" });
    expect(checkQuestion("a".repeat(QUESTION_MAX + 1))).toEqual({ ok: false, code: "QUESTION_LENGTH" });
    expect(checkQuestion(12345678901)).toEqual({ ok: false, code: "BAD_REQUEST" });
    expect(checkQuestion(null)).toEqual({ ok: false, code: "BAD_REQUEST" });
    expect(checkQuestion(["What are the fees?"])).toEqual({ ok: false, code: "BAD_REQUEST" });
  });
});

describe("parseCode / codeMessage", () => {
  it("passes known codes through and turns anything else into SERVER", () => {
    expect(parseCode({ ok: true, code: "OK" })).toBe("OK");
    expect(parseCode({ ok: false, code: "ALREADY_WAITING" })).toBe("ALREADY_WAITING");
    expect(parseCode({ ok: false, code: "DROP TABLE" })).toBe("SERVER");
    expect(parseCode(null)).toBe("SERVER");
    expect(parseCode("OK")).toBe("SERVER");
  });
  it("uses the manager's wording on success", () => {
    expect(codeMessage("OK")).toBe("Thank you! A counsellor will give you a call back.");
    expect(codeMessage("ALREADY_WAITING")).toContain("A counsellor will give you a call back.");
  });
  it("never shows a raw code to the student", () => {
    for (const c of ["RATE_LIMITED", "QUESTION_LENGTH", "NOT_A_LEAD", "NOT_LOGGED_IN", "BAD_REQUEST", "FORBIDDEN", "SERVER"] as const) {
      expect(codeMessage(c)).not.toMatch(/[A-Z]{2,}_[A-Z]/);
    }
  });
});

describe("fmtIst", () => {
  it("shows the time in IST", () => {
    expect(fmtIst("2026-12-18T06:59:04Z")).toMatch(/18 Dec 2026.*12:29\s?pm/i);
  });
  it("shows a dash for nothing or rubbish", () => {
    expect(fmtIst(null)).toBe("—");
    expect(fmtIst("not a date")).toBe("—");
  });
});

describe("CSV export", () => {
  const row: CtcRow = {
    id: "1", created_at: "2026-12-18T06:59:04Z", status: "no_answer", source: "vedam_org",
    question: 'Fees, "hostel"\nand scholarship', note: "=HYPERLINK(\"x\")", closed_at: null, closed_by: null,
    name: "Test Student", phone: "+916000000802", email: "student@example.invalid", lead_stage: "lead",
  };
  it("guards formula injection and quotes commas, quotes and new lines", () => {
    expect(csvCell("=1+1")).toBe("'=1+1");
    expect(csvCell("+91 600")).toBe("'+91 600");
    expect(csvCell("a,b")).toBe('"a,b"');
    expect(csvCell(null)).toBe("");
    expect(csvCell(42)).toBe("42");
  });
  it("one header line + one line per row, with labels instead of raw values", () => {
    const csv = toCsv([row]);
    expect(csv.startsWith(CSV_HEAD.join(","))).toBe(true);
    expect(csv).toContain("vedam.org");
    expect(csv).toContain("No answer");
    expect(csv).toContain(`"Fees, ""hostel""\nand scholarship"`);
    expect(csv).toContain(`"'=HYPERLINK(""x"")"`);
    expect(csv).toContain("'+916000000802");
    expect(csv.split("\r\n")).toHaveLength(2);
  });
  it("names the file by date", () => {
    expect(csvFileName(new Date(2026, 11, 18))).toBe("callback-requests-2026-12-18.csv");
  });
});

describe("callingLabel (Phase 2, 0260)", () => {
  it("explains why a request is not in Calling", () => {
    expect(callingLabel(undefined)).toBe("—");
    expect(callingLabel({ linked: false, skip: null })).toBe("—");
    expect(callingLabel({ linked: false, skip: "no_phone" })).toBe("Not in Calling: no phone");
    expect(callingLabel({ linked: false, skip: "error" })).toBe("Not in Calling: error");
    expect(callingLabel({ linked: true, skip: "stage_closed", closed_reason: "self_converted" })).toBe("Not queued: closed by VSAT stage");
  });
  it("shows the queue position, the caller and the last outcome", () => {
    expect(callingLabel({ linked: true, skip: null, hold: "priority", level: 1 })).toBe("Top of queue");
    expect(callingLabel({ linked: true, skip: null, hold: "priority", level: 1, caller: "Rashi R" })).toBe("Top of queue · Rashi R");
    expect(callingLabel({ linked: true, skip: null, hold: "retry", level: 4, last_outcome: "not_connected" }))
      .toBe("Retry · last: not connected");
    expect(callingLabel({ linked: true, skip: null, level: 5, last_outcome: "not_interested:fees" }))
      .toBe("Queue level 5 · last: not interested");
    expect(callingLabel({ linked: true, skip: null, closed_reason: "wrong_number", last_outcome: "wrong_number" }))
      .toBe("Closed (wrong number) · last: wrong number");
    expect(callingLabel({ linked: true, skip: null, callback_at: "2026-12-19T05:30:00Z" })).toMatch(/^Callback 19 Dec 2026, 11:00\s?am$/i);
    expect(callingLabel({ linked: true, skip: null })).toBe("In Calling");
  });
  it("goes into the CSV after Status", () => {
    const row: CtcRow = {
      id: "1", created_at: "2026-12-18T06:59:04Z", status: "open", source: "vedam_one", question: "Fees please",
      note: null, closed_at: null, closed_by: null, name: "A", phone: "6000000000", email: null, lead_stage: "lead",
      calling: { linked: true, skip: null, hold: "priority", level: 1 },
    };
    expect(CSV_HEAD.indexOf("Calling")).toBe(CSV_HEAD.indexOf("Status") + 1);
    expect(toCsv([row]).split("\r\n")[1]).toContain(",Open,Top of queue,");
  });
});
