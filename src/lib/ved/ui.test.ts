import { describe, expect, it } from "vitest";
import { GENERIC_ERROR, checkAccount, cleanPhone, counsellorPath, e164, minutesLeft, readResponse, safeLink, sourceFromParam } from "./ui";

describe("readResponse", () => {
  it("an answer", () => {
    expect(readResponse({ ok: true, code: "OK", kind: "answer", reply: " VSAT is the entrance test. ", free: true, logged_in: false })).toEqual({
      code: "OK", say: { text: "VSAT is the entrance test.", actions: [], notice: false }, signup: false, pausedUntil: null, closed: false, loggedIn: false, mood: "happy",
    });
  });
  it("fees: the two vedam.org links become buttons", () => {
    const r = readResponse({ ok: true, code: "OK", kind: "fees", reply: "See the official fee pages.", actions: [
      { type: "link", label: "VST Pune", url: "https://www.vedam.org/program/vst-adypu-pune" },
      { type: "link", label: "VST Gurugram", url: "https://www.vedam.org/program/vst-gurugram" },
    ] });
    expect(r.say?.actions).toEqual([
      { type: "link", label: "VST Pune", url: "https://www.vedam.org/program/vst-adypu-pune" },
      { type: "link", label: "VST Gurugram", url: "https://www.vedam.org/program/vst-gurugram" },
    ]);
  });
  it("unanswered: counsellor button, Ved looks sorry", () => {
    const r = readResponse({ ok: true, code: "OK", kind: "unanswered", reply: "I do not have that yet.", actions: [{ type: "counsellor" }] });
    expect(r.say?.actions).toEqual([{ type: "counsellor" }]);
    expect(r.mood).toBe("sorry");
  });
  it("second question → the account card, nothing is said", () => {
    const r = readResponse({ ok: false, code: "SIGNUP_REQUIRED", logged_in: false });
    expect(r.signup).toBe(true);
    expect(r.say).toBeUndefined();
    expect(readResponse({ ok: false, code: "NOT_LOGGED_IN" }).signup).toBe(true);
  });
  it("abuse and cool-down: a notice, and the pause time when there is one", () => {
    expect(readResponse({ ok: false, code: "ABUSE", kind: "abuse", reply: "Let us keep it respectful.", until: null })).toMatchObject({ pausedUntil: null, say: { notice: true } });
    expect(readResponse({ ok: false, code: "COOL_DOWN", reply: "Paused.", until: "2026-12-22T08:26:53+00:00" }).pausedUntil).toBe("2026-12-22T08:26:53+00:00");
    expect(readResponse({ ok: false, code: "COOL_DOWN", until: "not a date" }).pausedUntil).toBeNull();
  });
  it("abuse and cool-down make Ved angry; nothing else does", () => {
    expect(readResponse({ ok: false, code: "ABUSE", kind: "abuse", reply: "Let us keep it respectful.", until: null }).mood).toBe("angry");
    expect(readResponse({ ok: false, code: "COOL_DOWN", reply: "Paused.", until: "2026-12-22T08:26:53+00:00" }).mood).toBe("angry");
    for (const r of [
      { ok: true, code: "OK", kind: "answer", reply: "x" }, { ok: true, code: "OK", kind: "unanswered", reply: "x" }, { ok: true, code: "OK", kind: "fees", reply: "x" },
      { ok: false, code: "AI_ERROR" }, { ok: false, code: "OFF" }, { ok: false, code: "RATE_LIMITED" }, { ok: false, code: "DAILY_LIMIT" }, { ok: false, code: "SIGNUP_REQUIRED" }, null,
    ]) expect(readResponse(r).mood).not.toBe("angry");
  });
  it("switched off closes the chat; limits and errors are notices", () => {
    expect(readResponse({ ok: false, code: "OFF" })).toMatchObject({ closed: true, say: { notice: true } });
    expect(readResponse({ ok: false, code: "RATE_LIMITED" }).say?.text).toContain("try again");
    expect(readResponse({ ok: false, code: "DAILY_LIMIT" }).say?.actions).toEqual([{ type: "counsellor" }]);
    expect(readResponse({ ok: false, code: "AI_ERROR", reply: "Sorry, try again." }).say).toEqual({ text: "Sorry, try again.", actions: [{ type: "counsellor" }], notice: true });
    expect(readResponse({ ok: false, code: "BUDGET", reply: "Busy.", actions: [{ type: "counsellor" }] }).say?.actions).toEqual([{ type: "counsellor" }]);
  });
  it("anything unexpected → a generic error, never a crash", () => {
    for (const v of [null, undefined, "text", 5, [], {}, { code: "HACKED" }, { code: 1 }, { ok: true, code: "OK" }, { ok: true, code: "OK", reply: "   " }, { ok: true, code: "OK", reply: 5 }]) {
      const r = readResponse(v);
      expect(r.code).toBe("SERVER");
      expect(r.say?.text).toBe(GENERIC_ERROR);
    }
  });
  it("unsafe or malformed actions are dropped (only https vedam.org links and the counsellor button)", () => {
    const r = readResponse({ ok: true, code: "OK", reply: "x", actions: [
      { type: "link", label: "evil", url: "https://evil.example/x" }, { type: "link", label: "js", url: "javascript:alert(1)" },
      { type: "link", label: "http", url: "http://www.vedam.org/x" }, { type: "link", label: "fake", url: "https://vedam.org.evil.example/x" },
      { type: "link", label: "", url: "https://www.vedam.org/a" }, { type: "script" }, null, "x",
      { type: "link", label: "ok", url: "https://one.vedam.org/apply" }, { type: "counsellor", url: "https://evil.example" },
    ] });
    expect(r.say?.actions).toEqual([]); // only the first 4 entries are read at all
    const r2 = readResponse({ ok: true, code: "OK", reply: "x", actions: [{ type: "link", label: "ok", url: "https://one.vedam.org/apply" }, { type: "counsellor", url: "https://evil.example" }, { type: "link", label: "evil", url: "https://evil.example" }] });
    expect(r2.say?.actions).toEqual([{ type: "link", label: "ok", url: "https://one.vedam.org/apply" }, { type: "counsellor" }]);
    expect(readResponse({ ok: true, code: "OK", reply: "x", actions: "nope" }).say?.actions).toEqual([]);
  });
});

describe("safeLink", () => {
  it("https + vedam.org only", () => {
    expect(safeLink("https://www.vedam.org/program/vst-gurugram")).toBe("https://www.vedam.org/program/vst-gurugram");
    expect(safeLink("https://vedam.org/")).toBe("https://vedam.org/");
    for (const u of ["http://vedam.org", "https://notvedam.org", "https://vedam.org.evil.example", "javascript:alert(1)", "data:text/html,x", "//vedam.org", "", null, 5]) expect(safeLink(u)).toBeNull();
  });
});

describe("small helpers", () => {
  it("counsellor link and source", () => {
    expect(counsellorPath("vedam_org")).toBe("/talk-to-counsellor?from=vedam_org");
    expect(counsellorPath("vedam_one")).toBe("/talk-to-counsellor");
    expect(sourceFromParam("vedam_org")).toBe("vedam_org");
    for (const v of [null, undefined, "", "VEDAM_ORG", "evil"]) expect(sourceFromParam(v)).toBe("vedam_one");
  });
  it("minutesLeft rounds up and never goes below 0", () => {
    const now = Date.parse("2026-12-22T08:00:00Z");
    expect(minutesLeft("2026-12-22T08:10:00Z", now)).toBe(10);
    expect(minutesLeft("2026-12-22T08:00:20Z", now)).toBe(1);
    expect(minutesLeft("2026-12-22T07:59:00Z", now)).toBe(0);
    expect(minutesLeft(null, now)).toBe(0);
    expect(minutesLeft("junk", now)).toBe(0);
  });
  it("phone: 10 digits however it is typed", () => {
    expect(cleanPhone("98765 43210")).toBe("9876543210");
    expect(cleanPhone("+91-98765-43210")).toBe("9876543210");
    expect(cleanPhone("09876543210")).toBe("9876543210");
    expect(e164("9876543210")).toBe("+919876543210");
  });
  it("account card: name and Indian mobile number", () => {
    expect(checkAccount("Asha Rao", "9876543210")).toBeNull();
    expect(checkAccount("आशा राव", "+91 98765 43210")).toBeNull();
    expect(checkAccount("D'Souza-Rao Jr.", "9876543210")).toBeNull();
    expect(checkAccount("", "9876543210")).toMatch(/name/);
    expect(checkAccount("A", "9876543210")).toMatch(/name/);
    expect(checkAccount("<script>alert(1)</script>", "9876543210")).toMatch(/letters/);
    expect(checkAccount("Asha 123", "9876543210")).toMatch(/letters/);
    expect(checkAccount("x".repeat(81), "9876543210")).toMatch(/name/);
    for (const p of ["", "12345", "1234567890", "5876543210", "98765432101234"]) expect(checkAccount("Asha Rao", p)).toMatch(/mobile/);
  });
});
