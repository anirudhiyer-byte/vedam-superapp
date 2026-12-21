import { describe, expect, it } from "vitest";
import {
  DASH, fmtCount, fmtMoney, fmtPct, parseSources, ratio, rowCells, sourceLabel, totalCells, windowLine, SOURCE_COLUMNS, SOURCE_LABELS,
  type SourceRow, type SourceTotal,
} from "./vcamp-sources";

// the staging answer for VSAT-10 (Demo) on 21 Dec 2026 (growth_vcamp_sources, 0265), shortened
const api = {
  campaign: { id: "42e9a82e-dd83-4070-89f8-534d8756b9a0", name: "VSAT-10 (Demo)", campaign_start: "2026-10-20", campaign_end: "2026-11-30" },
  today: "2026-12-21",
  window: { from: "2026-10-20", to: "2026-11-30", open: true },
  rows: [
    { key: "instagram", total_leads: null, mql: null, leads: 6, paid: 0, enrolled: 0, spend: 12000 },
    { key: "youtube", total_leads: null, mql: null, leads: 56, paid: 6, enrolled: 1, spend: 160000 },
    { key: "codesprint", total_leads: 556, mql: 243, leads: 0, paid: 0, enrolled: 0, spend: null },
    { key: "organic", total_leads: null, mql: null, leads: 421, paid: 8, enrolled: 7, spend: null },
  ],
  total: { total_leads: 1528, mql: 635, leads: 540, paid: 22, enrolled: 12, spend: 328050, spend_leads: 119, spend_paid: 14, spend_enrolled: 5 },
};
const row = (o: Partial<SourceRow> = {}): SourceRow => ({ key: "youtube", totalLeads: null, mql: null, leads: 56, paid: 6, enrolled: 1, spend: 160000, ...o });

describe("ratio", () => {
  it("divides; nothing to divide → null", () => {
    expect(ratio(100, 4)).toBe(25);
    expect(ratio(0, 4)).toBe(0);
    expect(ratio(100, 0)).toBeNull();
    expect(ratio(100, -1)).toBeNull();
    expect(ratio(null, 4)).toBeNull();
    expect(ratio(Number.NaN, 4)).toBeNull();
    expect(ratio(100, Number.NaN)).toBeNull();
    expect(ratio(100, Number.POSITIVE_INFINITY)).toBeNull();
  });
});

describe("formatters", () => {
  it("counts: en-IN grouping; null → dash", () => {
    expect(fmtCount(74610)).toBe("74,610");
    expect(fmtCount(0)).toBe("0");
    expect(fmtCount(null)).toBe(DASH);
  });
  it("money: ₹, Indian grouping, whole rupees; null / NaN → dash", () => {
    expect(fmtMoney(10768744)).toBe("₹1,07,68,744");
    expect(fmtMoney(2857.14)).toBe("₹2,857");
    expect(fmtMoney(0)).toBe("₹0");
    expect(fmtMoney(null)).toBe(DASH);
    expect(fmtMoney(Number.NaN)).toBe(DASH);
  });
  it("percent: one decimal; null → dash", () => {
    expect(fmtPct(10.714)).toBe("10.7%");
    expect(fmtPct(0)).toBe("0.0%");
    expect(fmtPct(null)).toBe(DASH);
  });
});

describe("rowCells", () => {
  it("a row with spend: L2P, CPL, CPP, CAC", () => {
    expect(rowCells(row())).toEqual({
      key: "youtube", source: "YouTube Influencers", totalLeads: DASH, mql: DASH, leads: "56", paid: "6", l2p: "10.7%", enrolled: "1",
      spend: "₹1,60,000", cpl: "₹2,857", cpp: "₹26,667", cac: "₹1,60,000",
    });
  });
  it("divide by 0 → dash (no payment, nobody enrolled), not ₹∞ or NaN", () => {
    const c = rowCells(row({ key: "instagram", leads: 6, paid: 0, enrolled: 0, spend: 12000 }));
    expect(c).toMatchObject({ l2p: "0.0%", spend: "₹12,000", cpl: "₹2,000", cpp: DASH, cac: DASH });
    expect(rowCells(row({ leads: 0, paid: 0, enrolled: 0, spend: 500 }))).toMatchObject({ l2p: DASH, cpl: DASH, cpp: DASH, cac: DASH });
  });
  it("no spend stored → dash for Spend, CPL, CPP and CAC; the counts stay", () => {
    expect(rowCells(row({ key: "organic", leads: 421, paid: 8, enrolled: 7, spend: null }))).toMatchObject({
      source: "Organic / Other online", leads: "421", paid: "8", l2p: "1.9%", enrolled: "7", spend: DASH, cpl: DASH, cpp: DASH, cac: DASH,
    });
  });
  it("spend 0 is a real 0, not a dash", () => {
    expect(rowCells(row({ spend: 0 }))).toMatchObject({ spend: "₹0", cpl: "₹0", cpp: "₹0", cac: "₹0" });
  });
  it("product rows show Total Leads and MQL; the others a dash", () => {
    expect(rowCells(row({ key: "codesprint", totalLeads: 556, mql: 243, leads: 0, paid: 0, enrolled: 0, spend: null }))).toMatchObject({
      source: "Codesprint", totalLeads: "556", mql: "243", leads: "0",
    });
    expect(rowCells(row())).toMatchObject({ totalLeads: DASH, mql: DASH });
  });
});

describe("totalCells", () => {
  const t: SourceTotal = { totalLeads: 1528, mql: 635, leads: 540, paid: 22, enrolled: 12, spend: 328050, spendLeads: 119, spendPaid: 14, spendEnrolled: 5 };
  it("sums as given; CPL / CPP / CAC divide by the students of the rows that have a spend", () => {
    expect(totalCells(t)).toEqual({
      key: "total", source: "Total", totalLeads: "1,528", mql: "635", leads: "540", paid: "22", l2p: "4.1%", enrolled: "12",
      spend: "₹3,28,050", cpl: "₹2,757", cpp: "₹23,432", cac: "₹65,610",
    });
  });
  it("nothing with spend → dashes, never a division by 0", () => {
    expect(totalCells({ ...t, spend: 0, spendLeads: 0, spendPaid: 0, spendEnrolled: 0 })).toMatchObject({ spend: "₹0", cpl: DASH, cpp: DASH, cac: DASH });
    expect(totalCells({ ...t, leads: 0, paid: 0 })).toMatchObject({ l2p: DASH });
  });
});

describe("parseSources", () => {
  it("reads the database answer", () => {
    const s = parseSources(api)!;
    expect(s.campaign).toEqual({ id: api.campaign.id, name: "VSAT-10 (Demo)" });
    expect(s.window).toEqual({ from: "2026-10-20", to: "2026-11-30", open: true });
    expect(s.rows).toHaveLength(4);
    expect(s.rows[0]).toEqual({ key: "instagram", totalLeads: null, mql: null, leads: 6, paid: 0, enrolled: 0, spend: 12000 });
    expect(s.rows[2]).toMatchObject({ key: "codesprint", totalLeads: 556, mql: 243, spend: null });
    expect(s.total).toMatchObject({ leads: 540, paid: 22, enrolled: 12, spend: 328050, spendLeads: 119, spendPaid: 14, spendEnrolled: 5 });
  });
  it("the rows add up to the Total row (the staging numbers)", () => {
    const full = { ...api, rows: [...api.rows, { key: "rest", total_leads: 972, mql: 392, leads: 57, paid: 8, enrolled: 4, spend: 156050 }] };
    const s = parseSources(full)!;
    expect(s.rows.reduce((n, r) => n + r.leads, 0)).toBe(s.total!.leads);
    expect(s.rows.reduce((n, r) => n + r.paid, 0)).toBe(s.total!.paid);
    expect(s.rows.reduce((n, r) => n + r.enrolled, 0)).toBe(s.total!.enrolled);
    expect(s.rows.reduce((n, r) => n + (r.spend ?? 0), 0)).toBe(s.total!.spend);
  });
  it("numbers sent as text are read; junk, negatives and NaN become 0; a missing spend stays null", () => {
    const s = parseSources({ ...api, rows: [{ key: "meta", leads: "35", paid: -4, enrolled: "x", spend: "100000.50" }, { key: "organic", leads: 1.9 }] })!;
    expect(s.rows[0]).toEqual({ key: "meta", totalLeads: null, mql: null, leads: 35, paid: 0, enrolled: 0, spend: 100000.5 });
    expect(s.rows[1]).toMatchObject({ leads: 1, spend: null });
  });
  it("rows without a key, and things that are not rows, are dropped", () => {
    expect(parseSources({ ...api, rows: [null, 7, "x", {}, { leads: 3 }, { key: "meta", leads: 3 }] })!.rows.map((r) => r.key)).toEqual(["meta"]);
    expect(parseSources({ ...api, rows: "x" })!.rows).toEqual([]);
  });
  it("no campaign / no dates / not started", () => {
    expect(parseSources({ campaign: null, today: "2026-12-21" })).toEqual({ campaign: null, today: "2026-12-21", window: null, rows: [], total: null });
    expect(parseSources({ ...api, window: null, rows: [], total: null })).toMatchObject({ window: null, rows: [], total: null });
    expect(parseSources({ ...api, window: { from: "2027-01-01", to: "2026-12-21", open: false } })!.window!.open).toBe(false);
    expect(parseSources({ ...api, window: { from: "2027-01-01", to: "2026-12-21", open: "true" } })!.window!.open).toBe(false);
  });
  it("anything that is not an object is refused", () => {
    expect(parseSources(null)).toBeNull();
    expect(parseSources([])).toBeNull();
    expect(parseSources("x")).toBeNull();
  });
});

describe("labels and texts", () => {
  it("every row key of migration 0265 has a name; an unknown key is shown as it is", () => {
    for (const k of ["instagram", "youtube", "infl_other", "telegram", "infl_unmatched", "google", "meta", "ads_other", "ads_unmatched",
      "vedantu", "college_predictor", "codesprint", "bootcamp", "pyq", "referral", "organic"]) expect(SOURCE_LABELS[k]).toBeTruthy();
    expect(Object.keys(SOURCE_LABELS)).toHaveLength(16);
    expect(sourceLabel("google")).toBe("Google Ads");
    expect(sourceLabel("something_new")).toBe("something_new");
  });
  it("the window line and the 11 columns", () => {
    expect(windowLine({ from: "2026-10-20", to: "2026-11-30", open: true })).toBe("2026-10-20 → 2026-11-30 · Spend counted till 2026-11-30");
    expect(SOURCE_COLUMNS).toEqual(["Source", "Total Leads", "MQL Leads", "Leads on NPF", "Paid Apps", "L2P%", "Enrolled", "Spend", "CPL", "CPP", "CAC"]);
  });
});
