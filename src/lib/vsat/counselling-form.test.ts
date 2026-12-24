import { describe, expect, it } from "vitest";
import { awardedPct, counsellingPayload, type CounsellingFormInput } from "./counselling-form";
import { adjustment, countText, feedbackLabel, modeLabel, pct, rupees, rupeesShort, share } from "./counselling-evaluation";
import { COUNSELLOR_FEEDBACK, FEEDBACK_LABEL, FEEDBACK_TITLE, feedbackMissing, finalPct, parseOverride } from "./counselling-form";

const blank: CounsellingFormInput = { feedback: "", parentPresent: "", connected: "", heardFrom: "", remarks: "", adjust: "", adjustReason: "" };

describe("counselling form → request (0184)", () => {
  it("an old-style form (remarks only) sends only what it always sent", () => {
    const r = counsellingPayload("APP-1", { ...blank, remarks: "  zz ok  " });
    expect(r).toEqual({ ok: true, adjust: 0, payload: { application_id: "APP-1", remarks: "zz ok" } });
  });
  it("the sheet's answers go under the keys the database accepts", () => {
    const r = counsellingPayload("APP-1", { ...blank, feedback: "likely", parentPresent: "mother", connected: "yes", heardFrom: " Referral ", adjust: "+5", adjustReason: " Strong projects " });
    expect(r).toEqual({ ok: true, adjust: 5, payload: {
      application_id: "APP-1", feedback: "likely", parent_present: "mother", connected_students: true, heard_from: "Referral",
      adjust_pct: 5, adjust_reason: "Strong projects",
    } });
  });
  it("Offline Form Filled (0186): yes / no go as true / false; blank is left out", () => {
    const yes = counsellingPayload("APP-1", { ...blank, offlineForm: "yes" });
    expect(yes.ok && yes.payload.offline_form_filled).toBe(true);
    const no = counsellingPayload("APP-1", { ...blank, offlineForm: "no" });
    expect(no.ok && no.payload.offline_form_filled).toBe(false);
    const none = counsellingPayload("APP-1", { ...blank, offlineForm: "" });
    expect(none.ok && "offline_form_filled" in none.payload).toBe(false);
  });
  it("connected = no is sent as false (not left out)", () => {
    const r = counsellingPayload("APP-1", { ...blank, connected: "no" });
    expect(r.ok && r.payload.connected_students).toBe(false);
  });
  it("adjustment: whole numbers −5 … +5 only", () => {
    for (const bad of ["6", "-6", "2.5", "abc", "1e1"]) expect(counsellingPayload("A", { ...blank, adjust: bad, adjustReason: "x" }).ok).toBe(false);
    for (const good of ["-5", "0", "5", " 3 "]) expect(counsellingPayload("A", { ...blank, adjust: good, adjustReason: "x" }).ok).toBe(true);
  });
  it("any adjustment other than 0 needs a reason; 0 sends no adjustment at all", () => {
    expect(counsellingPayload("A", { ...blank, adjust: "-2" })).toMatchObject({ ok: false });
    const zero = counsellingPayload("A", { ...blank, adjust: "0", adjustReason: "ignored" });
    expect(zero.ok && "adjust_pct" in zero.payload).toBe(false);
  });
  it("a value outside the lists is refused before it reaches the database", () => {
    expect(counsellingPayload("A", { ...blank, feedback: "maybe" }).ok).toBe(false);
    expect(counsellingPayload("A", { ...blank, parentPresent: "uncle" }).ok).toBe(false);
    expect(counsellingPayload("A", { ...blank, heardFrom: "x".repeat(301) }).ok).toBe(false);
  });
  it("the awarded % shown = formula + adjustment, kept within 0–100", () => {
    expect(awardedPct(30, 5)).toBe(35);
    expect(awardedPct(2, -5)).toBe(0);
    expect(awardedPct(98, 5)).toBe(100);
    expect(awardedPct(null, 3)).toBeNull();
  });
});

describe("Counselling Evaluation formatting (0184)", () => {
  it("rupees: whole, Indian grouping; short form in lakh", () => {
    expect(rupees(1202500)).toBe("₹12,02,500");
    expect(rupees(null)).toBe("—");
    expect(rupeesShort(1433750)).toBe("₹14.34 L");
    expect(rupeesShort(1800000)).toBe("₹18 L");
    expect(rupeesShort(92500)).toBe("₹92,500");
  });
  it("percent and share", () => {
    expect(pct(32.5)).toBe("32.5%");
    expect(pct(null)).toBe("—");
    expect(share(1, 3)).toBe("33%");
    expect(share(0, 0)).toBe("—");
  });
  it("labels: mode and feedback, with the empty case named", () => {
    expect(modeLabel("online")).toBe("Online");
    expect(modeLabel(null)).toBe("Not chosen");
    expect(feedbackLabel("may_or_may_not")).toBe("Medium");
    expect(feedbackLabel(null)).toBe("Not given");
  });
  it("the counsellor's adjustment shows as a signed difference", () => {
    expect(adjustment({ calculated_pct: 30, awarded_pct: 35 })).toBe("+5");
    expect(adjustment({ calculated_pct: 30, awarded_pct: 28 })).toBe("−2");
    expect(adjustment({ calculated_pct: 30, awarded_pct: 30 })).toBe("");
    expect(adjustment({ calculated_pct: null, awarded_pct: 30 })).toBe("");
  });
});

describe("Counselling Evaluation · the Enrolled card's number (0278)", () => {
  it("a count shows as it is, zero included", () => {
    expect(countText(3)).toBe("3");
    expect(countText(0)).toBe("0");
    expect(countText(1000)).toBe("1000");
  });
  it("no count (a database still on the old function, or after a rollback) shows a dash, never \"undefined\" or \"null\"", () => {
    expect(countText(undefined)).toBe("—");
    expect(countText(null)).toBe("—");
  });
  it("anything that is not a whole count is not shown as a number", () => {
    for (const bad of [-1, 2.5, Number.NaN, Number.POSITIVE_INFINITY, 2 ** 53]) expect(countText(bad)).toBe("—");
    for (const wrong of ["3", "", true, {}, []]) expect(countText(wrong as unknown as number)).toBe("—");
  });
});

describe("counselling setup checks (0184)", async () => {
  const { offlineDateText, zoomLinkProblem } = await import("./counselling-setup");
  it("Zoom link: same rule as the database", () => {
    expect(zoomLinkProblem("https://us06web.zoom.us/j/87616210964?pwd=abc.1")).toBeNull();
    expect(zoomLinkProblem("https://zoom.us/j/1")).toBeNull();
    expect(zoomLinkProblem("http://us06web.zoom.us/j/1")).not.toBeNull();
    expect(zoomLinkProblem("https://meet.google.com/abc-defg-hij")).not.toBeNull();
    expect(zoomLinkProblem("https://evilzoom.us/j/1")).not.toBeNull();
    expect(zoomLinkProblem("https://zoom.us.evil.com/j/1")).not.toBeNull();
    expect(zoomLinkProblem("https://zoom.us/j/1 x")).not.toBeNull();
    expect(zoomLinkProblem("")).not.toBeNull();
  });
  it("offline date: the email's words", () => {
    expect(offlineDateText("2026-11-28")).toBe("Sat, 28 Nov 2026");
    expect(offlineDateText("bad")).toBe("bad");
  });
});

describe("the counsellor's Override % (0217)", () => {
  it("parses the box: blank = no override; whole 0–100 only", () => {
    expect(parseOverride("")).toBeNull();
    expect(parseOverride("   ")).toBeNull();
    expect(parseOverride(undefined)).toBeNull();
    expect(parseOverride(" 45 ")).toBe(45);
    expect(parseOverride("0")).toBe(0);
    expect(parseOverride("100")).toBe(100);
    for (const bad of ["101", "-1", "52.5", "abc", "1e1", "+5", "50%"]) expect(parseOverride(bad)).toBe("bad");
  });
  it("an override goes as override_pct + override_reason (trimmed); the adjustment is left out", () => {
    const r = counsellingPayload("APP-1", { ...blank, adjust: "0", override: " 48 ", overrideReason: "  Sibling at Vedam  " });
    expect(r).toEqual({ ok: true, adjust: 0, payload: { application_id: "APP-1", override_pct: 48, override_reason: "Sibling at Vedam" } });
  });
  it("an override needs a reason of 3 or more characters, and at most 500", () => {
    expect(counsellingPayload("A", { ...blank, override: "48" })).toMatchObject({ ok: false });
    expect(counsellingPayload("A", { ...blank, override: "48", overrideReason: " ab " })).toMatchObject({ ok: false });
    expect(counsellingPayload("A", { ...blank, override: "48", overrideReason: "x".repeat(501) })).toMatchObject({ ok: false });
    expect(counsellingPayload("A", { ...blank, override: "48", overrideReason: "abc" }).ok).toBe(true);
  });
  it("the ±5 and an override together are refused before the database sees them", () => {
    const r = counsellingPayload("A", { ...blank, adjust: "3", adjustReason: "x", override: "48", overrideReason: "special" });
    expect(r.ok).toBe(false);
    expect(!r.ok && r.error).toMatch(/not both/);
  });
  it("a bad override is refused; a reason with no override % is not sent", () => {
    expect(counsellingPayload("A", { ...blank, override: "52.5", overrideReason: "special" }).ok).toBe(false);
    expect(counsellingPayload("A", { ...blank, override: "101", overrideReason: "special" }).ok).toBe(false);
    const r = counsellingPayload("A", { ...blank, override: "", overrideReason: "typed but no %" });
    expect(r).toEqual({ ok: true, adjust: 0, payload: { application_id: "A" } });
  });
  it("the final % shown = the override when given, else formula + adjustment", () => {
    expect(finalPct(60, 0, 48)).toBe(48);
    expect(finalPct(60, 0, 0)).toBe(0);
    expect(finalPct(60, 3, null)).toBe(63);
    expect(finalPct(null, 0, 40)).toBe(40);
    expect(finalPct(null, 0, null)).toBeNull();
  });
});

describe("Likeliness to pay (Dec 2026, was Counsellor feedback)", () => {
  it("the question and its three answers; the stored values are unchanged", () => {
    expect(FEEDBACK_TITLE).toBe("Likeliness to pay");
    expect([...COUNSELLOR_FEEDBACK]).toEqual(["likely", "may_or_may_not", "unlikely"]);
    expect(COUNSELLOR_FEEDBACK.map((v) => FEEDBACK_LABEL[v])).toEqual(["High", "Medium", "Low"]);
  });
  it("answers saved before the rename show under the new names", () => {
    expect(feedbackLabel("likely")).toBe("High");
    expect(feedbackLabel("unlikely")).toBe("Low");
    expect(feedbackLabel(null)).toBe("Not given");
  });
  it("is required on the form: blank is refused, any listed answer passes", () => {
    expect(feedbackMissing("")).toMatch(/likeliness to pay/i);
    expect(feedbackMissing("   ")).not.toBeNull();
    for (const v of COUNSELLOR_FEEDBACK) expect(feedbackMissing(v)).toBeNull();
  });
  it("a value outside the list is still refused by the payload check", () => {
    const r = counsellingPayload("A", { ...blank, feedback: "high" });
    expect(r.ok).toBe(false);
    expect(!r.ok && r.error).toMatch(/likeliness to pay/i);
  });
});
