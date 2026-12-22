import { describe, expect, it } from "vitest";
import { byCampusRows, byLastDate, byVsatRows, ddmmyyyy, pct1, sumCells, type OfferCell } from "./offer-tracker";

const cell = (o: Partial<OfferCell>): OfferCell => ({
  exam_date_id: "v1", vsat: "VSAT - 1", exam_date: "2026-12-03", campus: "pune", last_date: "2026-12-24",
  offers: 0, paid: 0, lapsed: 0, cancelled: 0, pending: 0, payment_started: 0, net_sum: 0, net_n: 0, paid_net_sum: 0, paid_net_n: 0, ...o,
});

// Production on 22 Dec 2026 (read-only): VSAT - 1, 15 offers, 1 paid (Pune 35%), the rest pending
const PROD: OfferCell[] = [
  cell({ campus: "pune", last_date: "2026-12-24", offers: 4, paid: 1, pending: 3, payment_started: 2,
         net_sum: 1225250 + 1696500 + 1319500 + 1131000, net_n: 4, paid_net_sum: 1225250, paid_net_n: 1 }),
  cell({ campus: "gurugram", last_date: "2026-12-24", offers: 6, pending: 6, payment_started: 2,
         net_sum: 1192750 + 1376250 + 1101000 + 1559750 + 1101000 + 1192750, net_n: 6 }),
  cell({ campus: "pune", last_date: "2026-12-25", offers: 2, pending: 2, net_sum: 1413750 + 1508000, net_n: 2 }),
  cell({ campus: "pune", last_date: "2026-12-28", offers: 2, pending: 2, net_sum: 1225250 + 1696500, net_n: 2 }),
  cell({ campus: "gurugram", last_date: "2026-12-28", offers: 1, pending: 1, net_sum: 1651500, net_n: 1 }),
];

describe("sumCells", () => {
  it("adds counts and works out acceptance, rejection and ARPU from the sums", () => {
    const r = sumCells("t", "Total", PROD);
    expect([r.offers, r.paid, r.rejected, r.pending, r.started]).toEqual([15, 1, 0, 14, 4]);
    expect(pct1(r.acceptPct)).toBe("6.7%");
    expect(pct1(r.rejectPct)).toBe("0%");
    expect(Math.round(r.arpuOffers!)).toBe(1359383);   // the same as the hand-made tracker of 22 Dec
    expect(r.arpuPaid).toBe(1225250);
  });
  it("counts lapsed and cancelled as rejected", () => {
    const r = sumCells("t", "x", [cell({ offers: 5, paid: 1, lapsed: 2, cancelled: 1, pending: 1 })]);
    expect([r.rejected, pct1(r.acceptPct), pct1(r.rejectPct)]).toEqual([3, "20%", "60%"]);
  });
  it("gives no percentages or ARPU when there is nothing to divide by", () => {
    const r = sumCells("t", "x", []);
    expect([r.offers, r.acceptPct, r.rejectPct, r.arpuOffers, r.arpuPaid]).toEqual([0, null, null, null, null]);
  });
  it("ARPU is an exact average over students, not an average of group averages", () => {
    const r = sumCells("t", "x", [cell({ offers: 1, net_sum: 100, net_n: 1 }), cell({ offers: 3, net_sum: 900, net_n: 3 })]);
    expect(r.arpuOffers).toBe(250);   // (100 + 900) / 4, not (100 + 300) / 2
  });
  it("leaves offers without a fee out of the ARPU but keeps them in the counts", () => {
    const r = sumCells("t", "x", [cell({ offers: 2, net_sum: 1000, net_n: 1 })]);
    expect([r.offers, r.arpuOffers]).toEqual([2, 1000]);
  });
  it("reads numbers that arrive as strings", () => {
    const r = sumCells("t", "x", [cell({ offers: "3" as unknown as number, paid: "1" as unknown as number })]);
    expect([r.offers, r.paid]).toEqual([3, 1]);
  });
});

describe("tables", () => {
  it("by last date: one row per date × VSAT × campus, earliest date first", () => {
    const t = byLastDate(PROD);
    expect(t.rows.map((r) => `${r.label} ${r.sub} ${r.offers}/${r.paid}`)).toEqual([
      "24-12-2026 VSAT - 1 · Gurugram 6/0", "24-12-2026 VSAT - 1 · Pune 4/1", "25-12-2026 VSAT - 1 · Pune 2/0",
      "28-12-2026 VSAT - 1 · Gurugram 1/0", "28-12-2026 VSAT - 1 · Pune 2/0",
    ]);
    expect(t.total.offers).toBe(15);
  });
  it("by VSAT: one row per VSAT, oldest exam first", () => {
    const cells = [...PROD, cell({ exam_date_id: "v2", vsat: "VSAT 2", exam_date: "2026-12-23", offers: 2, paid: 1, net_sum: 2000, net_n: 2 })];
    const t = byVsatRows(cells);
    expect(t.rows.map((r) => `${r.label} ${r.offers} ${pct1(r.acceptPct)}`)).toEqual(["VSAT - 1 15 6.7%", "VSAT 2 2 50%"]);
    expect(t.total.offers).toBe(17);
  });
  it("by campus: Gurugram, Pune, then no campus; the totals match", () => {
    const t = byCampusRows([...PROD, cell({ campus: null, offers: 1 })]);
    expect(t.rows.map((r) => `${r.label} ${r.offers} ${pct1(r.acceptPct)}`)).toEqual(["Gurugram 7 0%", "Pune 8 12.5%", "No campus 1 0%"]);
    expect(Math.round(t.rows[1].arpuOffers!)).toBe(1401969);
    expect(t.total.offers).toBe(16);
  });
});

describe("formatting", () => {
  it("dates are DD-MM-YYYY like the team's sheet", () => {
    expect(ddmmyyyy("2026-12-24")).toBe("24-12-2026");
    expect(ddmmyyyy(null)).toBe("—");
    expect(ddmmyyyy("garbage")).toBe("—");
  });
  it("percent has at most one decimal", () => {
    expect(pct1(100 / 15)).toBe("6.7%");
    expect(pct1(12.5)).toBe("12.5%");
    expect(pct1(null)).toBe("—");
  });
});
