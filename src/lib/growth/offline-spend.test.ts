import { describe, expect, it } from "vitest";
import { MAX_DAYS, checkSpendForm, daysIn, fmtPeriod, isoDay, parseSpendList, type SpendForm } from "./offline-spend";

const form = (o: Partial<SpendForm> = {}): SpendForm => ({ channel: "school_connect", range: false, from: "2026-12-05", to: "", amount: "8000", note: "", ...o });

describe("isoDay / daysIn", () => {
  it("reads real calendar dates only", () => {
    expect(isoDay("2026-12-05")).not.toBeNull();
    expect(isoDay("2028-02-29")).not.toBeNull();
    for (const bad of ["2026-02-30", "2027-02-29", "2026-13-01", "05-12-2026", "", "abc", "1999-12-31", "2101-01-01"]) expect(isoDay(bad)).toBeNull();
  });
  it("counts both ends", () => {
    expect(daysIn("2026-12-10", "2026-12-12")).toBe(3);
    expect(daysIn("2026-12-05", "2026-12-05")).toBe(1);
    expect(daysIn("2026-12-25", "2027-01-03")).toBe(10);
    expect(daysIn("2026-12-12", "2026-12-10")).toBeNull();
  });
});

describe("checkSpendForm (mirrors growth_offline_spend_save)", () => {
  it("one day: To is the same day", () => {
    expect(checkSpendForm(form())).toEqual({ ok: true, payload: { channel: "school_connect", date_from: "2026-12-05", date_to: "2026-12-05", amount: 8000, note: null } });
  });
  it("one day ignores a To left over from the range mode", () => {
    const r = checkSpendForm(form({ to: "2026-12-30" }));
    expect(r.ok && r.payload.date_to).toBe("2026-12-05");
  });
  it("date range, amount with commas / ₹ / paise, trimmed note", () => {
    const r = checkSpendForm(form({ channel: "education_fair", range: true, from: "2026-12-10", to: "2026-12-12", amount: "₹30,000.50", note: "  Prayagraj fair stall " }));
    expect(r).toEqual({ ok: true, payload: { channel: "education_fair", date_from: "2026-12-10", date_to: "2026-12-12", amount: 30000.5, note: "Prayagraj fair stall" } });
  });
  it("₹0 is allowed", () => {
    expect(checkSpendForm(form({ amount: "0" })).ok).toBe(true);
  });
  it("refuses a channel that is not School Connect / Education Fair", () => {
    for (const channel of ["", "ads", "consultant", "School Connect"]) {
      const r = checkSpendForm(form({ channel }));
      expect(r.ok ? null : r.errors.channel).toBeTruthy();
    }
  });
  it("refuses missing or impossible dates and a To before From", () => {
    const bad = (o: Partial<SpendForm>) => { const r = checkSpendForm(form(o)); return r.ok ? {} : r.errors; };
    expect(bad({ from: "" }).from).toBe("Pick the date.");
    expect(bad({ from: "2026-02-30" }).from).toBe("Pick a real date.");
    expect(bad({ range: true, from: "" }).from).toBe("Pick the first day.");
    expect(bad({ range: true, to: "" }).to).toBe("Pick the last day.");
    expect(bad({ range: true, to: "2026-12-04" }).to).toBe("The last day cannot be before the first day.");
    expect(bad({ range: true, from: "2026-01-01", to: "2027-01-03" }).to).toBe(`A period can be at most ${MAX_DAYS} days.`);
  });
  it("allows exactly the longest period the database allows (367 days)", () => {
    expect(checkSpendForm(form({ range: true, from: "2026-01-01", to: "2027-01-02" })).ok).toBe(true);
  });
  it("refuses an amount that is empty, negative, text, too precise or too large", () => {
    for (const amount of ["", "  ", "-5", "abc", "12.345", "1e5", "NaN", "Infinity", "1000000001", "1,00,00,00,001"]) {
      const r = checkSpendForm(form({ amount }));
      expect(r.ok ? `accepted ${amount}` : r.errors.amount).toBeTruthy();
      expect(r.ok).toBe(false);
    }
    expect(checkSpendForm(form({ amount: "1,00,00,00,000" })).ok).toBe(true);
  });
  it("refuses a note over 300 characters, accepts 300", () => {
    expect(checkSpendForm(form({ note: "x".repeat(301) })).ok).toBe(false);
    expect(checkSpendForm(form({ note: "x".repeat(300) })).ok).toBe(true);
  });
  it("reports every bad field at once", () => {
    const r = checkSpendForm(form({ channel: "", from: "", amount: "" }));
    expect(r.ok ? [] : Object.keys(r.errors).sort()).toEqual(["amount", "channel", "from"]);
  });
});

describe("parseSpendList (the answer of growth_offline_spend_list)", () => {
  const ok = () => ({
    rows: [
      { id: "a", channel: "education_fair", date_from: "2026-12-10", date_to: "2026-12-12", amount: 30000, note: "Fair", updated_at: "x" },
      { id: "b", channel: "school_connect", date_from: "2026-12-05", date_to: "2026-12-05", amount: "8000.00", note: null, updated_at: "x" },
    ],
    totals: { school_connect: 8000, education_fair: 30000, all: 38000 },
  });
  it("reads rows and totals", () => {
    expect(parseSpendList(ok())).toEqual({
      rows: [
        { id: "a", channel: "education_fair", from: "2026-12-10", to: "2026-12-12", amount: 30000, note: "Fair" },
        { id: "b", channel: "school_connect", from: "2026-12-05", to: "2026-12-05", amount: 8000, note: null },
      ],
      totals: { school_connect: 8000, education_fair: 30000, all: 38000 },
    });
  });
  it("accepts an empty list", () => {
    expect(parseSpendList({ rows: [], totals: { school_connect: 0, education_fair: 0, all: 0 } })?.rows).toEqual([]);
  });
  it("refuses anything that makes no sense", () => {
    for (const bad of [null, "x", [], {}, { rows: [] }, { rows: {}, totals: {} }]) expect(parseSpendList(bad)).toBeNull();
    const ch = ok(); ch.rows[0].channel = "ads"; expect(parseSpendList(ch)).toBeNull();
    const neg = ok(); (neg.rows[0] as Record<string, unknown>).amount = -1; expect(parseSpendList(neg)).toBeNull();
    const back = ok(); back.rows[0].date_to = "2026-12-01"; expect(parseSpendList(back)).toBeNull();
    const tot = ok(); (tot.totals as Record<string, unknown>).all = "x"; expect(parseSpendList(tot)).toBeNull();
    const note = ok(); (note.rows[0] as Record<string, unknown>).note = 5; expect(parseSpendList(note)).toBeNull();
  });
});

describe("fmtPeriod", () => {
  it("writes one day, a range in one month, across months and across years", () => {
    expect(fmtPeriod("2026-12-05", "2026-12-05")).toBe("5 Dec 2026");
    expect(fmtPeriod("2026-12-10", "2026-12-12")).toBe("10 – 12 Dec 2026");
    expect(fmtPeriod("2026-11-28", "2026-12-03")).toBe("28 Nov – 3 Dec 2026");
    expect(fmtPeriod("2026-12-25", "2027-01-03")).toBe("25 Dec 2026 – 3 Jan 2027");
  });
});
