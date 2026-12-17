import { describe, expect, it } from "vitest";
import { countsAsSpend, fmtDayMonYear, PERF_SPEND_INFO, seasonSpendNotes, todayIst } from "./spend-rule";

// Same day / status cases as supabase/tests/growth_season_spend_live_posts_only.test.sql, so the TS and SQL rules agree.
const T = "2026-12-17", Y = "2026-12-16", TM = "2026-12-18";
const inr = (v: number) => `₹${v.toLocaleString("en-IN")}`;

describe("countsAsSpend: influencer posts (S2)", () => {
  it("a Live post dated yesterday counts", () => expect(countsAsSpend({ live_date: Y, status: "Live", kind: "influencers" }, T)).toBe(true));
  it("a Live post dated today counts", () => expect(countsAsSpend({ live_date: T, status: "Live", kind: "influencers" }, T)).toBe(true));
  it("a Planned post dated yesterday does not", () => expect(countsAsSpend({ live_date: Y, status: "Planned", kind: "influencers" }, T)).toBe(false));
  it("a Live post dated tomorrow does not", () => expect(countsAsSpend({ live_date: TM, status: "Live", kind: "influencers" }, T)).toBe(false));
  it("a Live post with no Live Date does not", () => expect(countsAsSpend({ live_date: null, status: "Live", kind: "influencers" }, T)).toBe(false));
  it("the status must be exactly Live (the database CHECK stores only 'Planned' / 'Live')", () => {
    expect(countsAsSpend({ live_date: Y, status: "live", kind: "influencers" }, T)).toBe(false);
    expect(countsAsSpend({ live_date: Y, status: undefined, kind: "influencers" }, T)).toBe(false);
  });
});

describe("countsAsSpend: ads and Vedantu keep their own status logic (S3)", () => {
  it("an ad counts up to today, whatever its status", () => {
    expect(countsAsSpend({ live_date: Y, status: "Paused", kind: "ads" }, T)).toBe(true);
    expect(countsAsSpend({ live_date: T, status: "Enabled", kind: "ads" }, T)).toBe(true);
  });
  it("an ad or a Vedantu video dated tomorrow, or with no date, does not count", () => {
    expect(countsAsSpend({ live_date: TM, status: "Enabled", kind: "ads" }, T)).toBe(false);
    expect(countsAsSpend({ live_date: null, kind: "ads" }, T)).toBe(false);
    expect(countsAsSpend({ live_date: TM, kind: "vedantu" }, T)).toBe(false);
    expect(countsAsSpend({ live_date: "", kind: "vedantu" }, T)).toBe(false);
  });
  it("a Vedantu video dated today counts", () => expect(countsAsSpend({ live_date: T, kind: "vedantu" }, T)).toBe(true));
  it("a timestamp-shaped date is read by its day", () => expect(countsAsSpend({ live_date: `${T}T23:59:00Z`, kind: "vedantu" }, T)).toBe(true));
  it("a malformed date or a malformed today never counts (no crash)", () => {
    expect(countsAsSpend({ live_date: "17-12-2026", kind: "ads" }, T)).toBe(false);
    expect(countsAsSpend({ live_date: Y, kind: "ads" }, "")).toBe(false);
    expect(countsAsSpend({ live_date: 20261216 as unknown as string, kind: "ads" }, T)).toBe(false);
  });
});

describe("todayIst / fmtDayMonYear", () => {
  it("today is the India date, not the UTC date", () => {
    expect(todayIst(new Date("2026-12-17T19:00:00Z"))).toBe("2026-12-18"); // 00:30 IST next day
    expect(todayIst(new Date("2026-12-17T18:00:00Z"))).toBe("2026-12-17"); // 23:30 IST
  });
  it("D Mon YYYY", () => {
    expect(fmtDayMonYear("2026-12-17")).toBe("17 Dec 2026");
    expect(fmtDayMonYear("2027-01-05")).toBe("5 Jan 2027");
    expect(fmtDayMonYear("bad")).toBe("bad");
  });
});

describe("seasonSpendNotes (Total Spend card)", () => {
  it("'Spend counted till' shows only when the window's To is after today", () => {
    expect(seasonSpendNotes({ to: TM, today: T, consultants: 0 }, inr).tillToday).toBe("Spend counted till 17 Dec 2026");
    expect(seasonSpendNotes({ to: "2026-12-22", today: T, consultants: 0 }, inr).tillToday).toBe("Spend counted till 17 Dec 2026");
    expect(seasonSpendNotes({ to: T, today: T, consultants: 0 }, inr).tillToday).toBeNull();
    expect(seasonSpendNotes({ to: Y, today: T, consultants: 0 }, inr).tillToday).toBeNull();
    expect(seasonSpendNotes({ to: null, today: T, consultants: 0 }, inr).tillToday).toBeNull();
    expect(seasonSpendNotes({ to: "soon", today: T, consultants: 0 }, inr).tillToday).toBeNull();
  });
  it("the consultant line shows only when consultants > 0", () => {
    expect(seasonSpendNotes({ to: T, today: T, consultants: 265000 }, inr).consultants)
      .toBe("Includes ₹2,65,000 consultant spend with no date (counts in every period)");
    expect(seasonSpendNotes({ to: T, today: T, consultants: 0 }, inr).consultants).toBeNull();
    expect(seasonSpendNotes({ to: T, today: T, consultants: null }, inr).consultants).toBeNull();
    expect(seasonSpendNotes({ to: T, today: T, consultants: -5 }, inr).consultants).toBeNull();
    expect(seasonSpendNotes({ to: T, today: T, consultants: Number.NaN }, inr).consultants).toBeNull();
  });
  it("the (i) text for the Performance screens", () => {
    expect(PERF_SPEND_INFO).toBe("Cost of the rows in this list (influencer posts only when Live), counted till today.");
  });
});
