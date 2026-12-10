import { describe, expect, it } from "vitest";
import { conversionPct, costPer, fmtInr, fmtPct, parseSpend, SPEND_CHANNELS } from "./season-spend";

const BY = { ads: 30691.9, influencers: 0, telegram: 0, vedantu: 0, consultants: 0 };

describe("parseSpend (the answer of growth_season_spend)", () => {
  it("reads the total and the five channels", () => {
    expect(parseSpend({ spend: 30691.9, by_channel: BY, from: "2026-11-01", to: "2026-12-10", locked: false, campaign: null }))
      .toEqual({ spend: 30691.9, byChannel: BY });
  });
  it("0 is a real spend, not a missing one", () => {
    const zero = { ads: 0, influencers: 0, telegram: 0, vedantu: 0, consultants: 0 };
    expect(parseSpend({ spend: 0, by_channel: zero })).toEqual({ spend: 0, byChannel: zero });
  });
  it("accepts amounts sent as text numbers (a numeric can arrive as text)", () => {
    expect(parseSpend({ spend: "150.50", by_channel: { ...BY, ads: "150.50" } })?.spend).toBe(150.5);
  });
  it.each([null, undefined, "x", 5, [], [{ spend: 1 }]])("refuses an answer that is not an object (%j)", (raw) => {
    expect(parseSpend(raw)).toBeNull();
  });
  it.each([undefined, null, "", "abc", -1, Number.NaN, Number.POSITIVE_INFINITY, {}, true])("refuses a total that is not an amount of 0 or more (%j)", (spend) => {
    expect(parseSpend({ spend, by_channel: BY })).toBeNull();
  });
  it("refuses an answer with a missing or bad channel (never shows a half total)", () => {
    expect(parseSpend({ spend: 10 })).toBeNull();
    expect(parseSpend({ spend: 10, by_channel: { ...BY, telegram: undefined } })).toBeNull();
    expect(parseSpend({ spend: 10, by_channel: { ...BY, vedantu: -5 } })).toBeNull();
    expect(parseSpend({ spend: 10, by_channel: [1, 2] })).toBeNull();
  });
  it("ignores keys it does not know", () => {
    expect(parseSpend({ spend: 1, by_channel: { ...BY, evil: 9e9 }, evil: 1 })).toEqual({ spend: 1, byChannel: BY });
  });
  it("knows exactly the five channels the database adds up", () => {
    expect([...SPEND_CHANNELS].sort()).toEqual(["ads", "consultants", "influencers", "telegram", "vedantu"]);
  });
});

describe("costPer (CPL = spend ÷ leads, CPP = spend ÷ paid, CPE = spend ÷ enrolments)", () => {
  it("divides the spend by the count", () => {
    expect(costPer(30691.9, 919)).toBeCloseTo(33.3971, 4);
    expect(costPer(30691.9, 151)).toBeCloseTo(203.2576, 4);
    expect(costPer(1000, 4)).toBe(250);
  });
  it("a spend of 0 costs 0 per head", () => {
    expect(costPer(0, 10)).toBe(0);
  });
  it("a count of 0 has no cost per head (shown as —), never Infinity", () => {
    expect(costPer(30691.9, 0)).toBeNull();
    expect(costPer(0, 0)).toBeNull();
  });
  it.each([[null, 5], [undefined, 5], [100, null], [100, undefined], [-1, 5], [100, -5], [Number.NaN, 5], [100, Number.NaN], [Number.POSITIVE_INFINITY, 5], [100, 2.5]])(
    "a missing or bad number gives no answer (%j, %j)", (s, n) => {
      expect(costPer(s as number, n as number)).toBeNull();
    });
});

describe("conversionPct (Leads → Paid, Paid → Enrolments)", () => {
  it("part ÷ whole × 100", () => {
    expect(conversionPct(151, 919)).toBeCloseTo(16.4309, 4);
    expect(conversionPct(1, 4)).toBe(25);
    expect(conversionPct(4, 4)).toBe(100);
  });
  it("0 of something is 0%", () => {
    expect(conversionPct(0, 151)).toBe(0);
  });
  it("a whole of 0 has no percentage (shown as —)", () => {
    expect(conversionPct(0, 0)).toBeNull();
    expect(conversionPct(5, 0)).toBeNull();
  });
  it("can be above 100 (a range can hold more payments than new leads)", () => {
    expect(conversionPct(6, 4)).toBe(150);
  });
  it.each([[null, 5], [5, null], [undefined, 5], [5, undefined], [-1, 5], [5, -5], [Number.NaN, 5], [1.5, 5]])(
    "a missing or bad number gives no answer (%j, %j)", (a, b) => {
      expect(conversionPct(a as number, b as number)).toBeNull();
    });
});

describe("fmtInr", () => {
  it("from ₹100: whole rupees, Indian grouping", () => {
    expect(fmtInr(30691.9)).toBe("₹30,692");
    expect(fmtInr(203.2576)).toBe("₹203");
    expect(fmtInr(100)).toBe("₹100");
    expect(fmtInr(12345678)).toBe("₹1,23,45,678");
  });
  it("under ₹100: keeps the paise", () => {
    expect(fmtInr(33.3971)).toBe("₹33.40");
    expect(fmtInr(0.5)).toBe("₹0.50");
    expect(fmtInr(99.99)).toBe("₹99.99");
  });
  it("99.996 rounds to ₹100, not ₹100.00", () => {
    expect(fmtInr(99.996)).toBe("₹100");
  });
  it("0 is ₹0", () => {
    expect(fmtInr(0)).toBe("₹0");
  });
  it.each([null, undefined, Number.NaN, Number.POSITIVE_INFINITY, -5])("no amount → — (%j)", (n) => {
    expect(fmtInr(n as number)).toBe("—");
  });
});

describe("fmtPct", () => {
  it("one decimal, no trailing .0", () => {
    expect(fmtPct(16.4309)).toBe("16.4%");
    expect(fmtPct(25)).toBe("25%");
    expect(fmtPct(0)).toBe("0%");
    expect(fmtPct(100)).toBe("100%");
    expect(fmtPct(99.96)).toBe("100%");
    expect(fmtPct(0.04)).toBe("0%");
    expect(fmtPct(150)).toBe("150%");
  });
  it.each([null, undefined, Number.NaN, Number.POSITIVE_INFINITY, -1])("no percentage → — (%j)", (n) => {
    expect(fmtPct(n as number)).toBe("—");
  });
});
