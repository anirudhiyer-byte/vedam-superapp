import { describe, expect, it } from "vitest";
import { FAQS, FAQ_URL, TOPICS, isTopic } from "./faqs";
import {
  CSV_HEAD, DEFAULT_HOURS, QUESTION_MAX, REMINDER_FIELDS, callTimingLine, callingLabel, dayLabel, checkQuestion, fmtHour, istMinutes, pctLine, reminderOpen, cleanQuestion, codeMessage, csvCell, csvFileName, fmtIst, parseCode,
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

describe("0262 · topic + reminder fields to the API", () => {
  it("topic goes through to the request; the reminder takes only the message", () => {
    expect(pickRequestFields({ question: "q", topic: "fees", user_id: "x" })).toEqual({ question: "q", topic: "fees" });
    expect(pickRequestFields({ message: "m", reminders: 9, id: "x" }, REMINDER_FIELDS)).toEqual({ message: "m" });
  });
  it("reminder codes are known and read well", () => {
    expect(parseCode({ code: "TOO_SOON" })).toBe("TOO_SOON");
    expect(parseCode({ code: "NOT_WAITING" })).toBe("NOT_WAITING");
    expect(codeMessage("TOO_SOON")).toBe("You can send a reminder once 24 hours have passed.");
  });
});

describe("decision 6 · 9 am – 9 pm line (from the calling hours)", () => {
  const at = (ist: string) => new Date(`2026-12-18T${ist}:00+05:30`);
  it("formats hours", () => {
    expect(fmtHour("09:00")).toBe("9 am");
    expect(fmtHour("21:00")).toBe("9 pm");
    expect(fmtHour("12:00")).toBe("12 pm");
    expect(fmtHour("00:00")).toBe("12 am");
    expect(fmtHour("13:30")).toBe("1:30 pm");
    expect(fmtHour("bad")).toBe("bad");
  });
  it("inside the hours → within 24 hours", () => {
    expect(callTimingLine(at("09:00"))).toBe("We call between 9 am and 9 pm. Expect a call within 24 hours.");
    expect(callTimingLine(at("20:59"))).toBe("We call between 9 am and 9 pm. Expect a call within 24 hours.");
  });
  it("early morning → after 9 am today; after closing → after 9 am tomorrow", () => {
    expect(callTimingLine(at("06:10"))).toBe("We call between 9 am and 9 pm, so expect a call after 9 am today.");
    expect(callTimingLine(at("21:00"))).toBe("We call between 9 am and 9 pm, so expect a call after 9 am tomorrow.");
    expect(callTimingLine(at("23:45"))).toBe("We call between 9 am and 9 pm, so expect a call after 9 am tomorrow.");
  });
  it("follows the hours in the settings, and falls back to 9–9 on bad data", () => {
    expect(callTimingLine(at("09:30"), { start: "10:00", end: "19:00" })).toBe("We call between 10 am and 7 pm, so expect a call after 10 am today.");
    expect(callTimingLine(at("12:00"), { start: "x", end: "19:00" })).toBe(callTimingLine(at("12:00")));
    expect(callTimingLine(at("12:00"), null)).toBe(callTimingLine(at("12:00"), DEFAULT_HOURS));
  });
  it("uses India time whatever the browser's time zone", () => {
    expect(istMinutes(new Date("2026-12-18T15:30:00Z"))).toBe(21 * 60);
  });
});

describe("24-hour reminder window", () => {
  it("opens exactly at reminder_at", () => {
    const t = "2026-12-19T11:42:39Z";
    expect(reminderOpen(t, new Date("2026-12-19T11:42:38Z"))).toBe(false);
    expect(reminderOpen(t, new Date("2026-12-19T11:42:39Z"))).toBe(true);
    expect(reminderOpen(null)).toBe(false);
    expect(reminderOpen("rubbish")).toBe(false);
  });
});

describe("admin · stats line + CSV columns", () => {
  it("percentage line", () => {
    expect(pctLine(3, 4)).toBe("3 of 4 (75%)");
    expect(pctLine(0, 0)).toBe("—");
  });
  it("CSV has topic, reminders and over-24-h", () => {
    const row: CtcRow = {
      id: "1", created_at: "2026-12-16T06:59:04Z", status: "open", source: "vedam_one", question: "Fees please",
      note: null, closed_at: null, closed_by: null, name: "A", phone: "6000000000", email: null, lead_stage: "lead",
      topic: "scholarship", reminders: 2, overdue: true,
    };
    const head = CSV_HEAD.join(",");
    expect(head).toContain("Topic,Question");
    expect(head).toContain("Calling,Reminders,Over 24 h");
    expect(toCsv([row]).split("\r\n")[1]).toContain(",Scholarship,Fees please,");
    expect(toCsv([row]).split("\r\n")[1]).toContain(",2,Yes,");
  });
});

describe("decision 5 · topics + FAQs", () => {
  it("five topics in the owner's order, each with FAQs", () => {
    expect(TOPICS.map((t) => t.label)).toEqual(["Fees", "Scholarship", "VSAT exam", "Campus", "Other"]);
    for (const t of TOPICS) expect(FAQS[t.id].length).toBeGreaterThan(0);
    expect(isTopic("vsat_exam")).toBe(true);
    expect(isTopic("hostel")).toBe(false);
    expect(FAQ_URL).toBe("https://www.vedam.org/faqs");
  });
  it("no fee amounts and no 'Vedam B.Tech' wording", () => {
    const all = Object.values(FAQS).flat().map((f) => f.q + " " + f.a).join(" ");
    expect(all).not.toMatch(/₹|lakh|\bRs\.?\b|\d{2},\d{3}/i);
    expect(all).not.toMatch(/Vedam B\.?Tech/i);
    expect(FAQS.campus.find((f) => f.q === "Which degree will I get?")?.a).toContain("partner university");
  });
});

describe("isTopic + dayLabel edge cases", () => {
  it("prototype keys are not topics", () => {
    for (const k of ["constructor", "toString", "__proto__", "hasOwnProperty", ""]) expect(isTopic(k)).toBe(false);
    expect(isTopic(null)).toBe(false);
  });
  it("day labels", () => {
    expect(dayLabel("2026-12-18")).toBe("18 Dec");
    expect(dayLabel("2026-01-05")).toBe("5 Jan");
    expect(dayLabel("2026-13-05")).toBe("2026-13-05");
    expect(dayLabel("today")).toBe("today");
  });
});

describe("FAQ honesty · internship / job", () => {
  it("says plainly that internships and jobs are not guaranteed", () => {
    const f = FAQS.other.find((x) => x.q === "Is an internship or a job guaranteed?");
    expect(f?.a.startsWith("No.")).toBe(true);
    expect(f?.a).toMatch(/not guaranteed/);
    expect(Object.values(FAQS).flat().map((x) => x.a).join(" ")).not.toMatch(/guaranteed (job|placement|internship)|100% placement/i);
  });
});
