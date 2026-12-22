import { describe, expect, it } from "vitest";
import {
  parseRefundAmount, refundActions, refundRequest, reportByCampus, reportByVsat, sumReport, todayIndia, validAsOn, type ReportCell,
} from "./offer-report";
import { pct1 } from "./offer-tracker";

const cell = (o: Partial<ReportCell>): ReportCell => ({
  exam_date_id: "v1", vsat: "VSAT - 1", exam_date: "2026-12-03", campus: "pune",
  offers: 0, paid: 0, refund_requested: 0, refunded: 0, refund_amount: 0, lapsed: 0, cancelled: 0, pending: 0, payment_started: 0,
  net_sum: 0, net_n: 0, paid_net_sum: 0, paid_net_n: 0, ...o,
});

// Production on 22 Dec 2026 (read-only), as on that day: VSAT - 1, 15 OLs, 1 paid (Pune 35%), no refund
const PROD: ReportCell[] = [
  cell({ campus: "pune", offers: 8, paid: 1, pending: 7, payment_started: 2,
         net_sum: 1225250 + 1696500 + 1319500 + 1131000 + 1413750 + 1508000 + 1225250 + 1696500, net_n: 8, paid_net_sum: 1225250, paid_net_n: 1 }),
  cell({ campus: "gurugram", offers: 7, pending: 7, payment_started: 2,
         net_sum: 1192750 + 1376250 + 1101000 + 1559750 + 1101000 + 1192750 + 1651500, net_n: 7 }),
];

describe("sumReport", () => {
  it("gives the two ARPUs from the sums (same totals as the hand-made tracker of 22 Dec)", () => {
    const r = sumReport("t", "Total", PROD);
    expect([r.offers, r.paid, r.rejected, r.pending, r.started]).toEqual([15, 1, 0, 14, 4]);
    expect(pct1(r.acceptPct)).toBe("6.7%");
    expect(Math.round(r.arpuOl!)).toBe(1359383);
    expect(r.arpuPaid).toBe(1225250);
  });
  it("counts refunds: refunded seats leave ARPU (Paid) and seats after refund, refund requests stay", () => {
    // 3 payments received: one plain (₹10 L), one refund requested (₹12 L, still in), one refunded (left out of paid sums by the database)
    const r = sumReport("t", "x", [cell({ offers: 5, paid: 3, refund_requested: 1, refunded: 1, refund_amount: 50000, lapsed: 1, pending: 1,
                                          net_sum: 5_000_000, net_n: 5, paid_net_sum: 2_200_000, paid_net_n: 2 })]);
    expect([r.paid, r.refundRequested, r.refunded, r.seatsAfterRefund, r.refundAmount]).toEqual([3, 1, 1, 2, 50000]);
    expect(r.arpuOl).toBe(1_000_000);
    expect(r.arpuPaid).toBe(1_100_000);
    expect(pct1(r.acceptPct)).toBe("60%");
    expect(pct1(r.rejectPct)).toBe("20%");
  });
  it("has no ARPU and no % when there is nothing to divide by", () => {
    const r = sumReport("t", "x", []);
    expect([r.offers, r.acceptPct, r.rejectPct, r.arpuOl, r.arpuPaid]).toEqual([0, null, null, null, null]);
  });
  it("treats missing or text numbers safely", () => {
    const r = sumReport("t", "x", [cell({ offers: "3" as unknown as number, paid: undefined as unknown as number, net_sum: NaN, net_n: 1 })]);
    expect([r.offers, r.paid, r.arpuOl]).toEqual([3, 0, 0]);
  });
});

describe("reportByVsat / reportByCampus", () => {
  const cells = [
    cell({ exam_date_id: "v2", vsat: "VSAT 2", exam_date: "2026-12-20", campus: "gurugram", offers: 2, net_sum: 2_000_000, net_n: 2 }),
    cell({ exam_date_id: "v1", vsat: "VSAT - 1", exam_date: "2026-12-03", campus: "pune", offers: 1, paid: 1, net_sum: 1_200_000, net_n: 1, paid_net_sum: 1_200_000, paid_net_n: 1 }),
    cell({ exam_date_id: "v1", vsat: "VSAT - 1", exam_date: "2026-12-03", campus: "gurugram", offers: 1, net_sum: 900_000, net_n: 1 }),
    cell({ exam_date_id: null, vsat: null, exam_date: null, campus: null, offers: 1 }),
  ];
  it("one row per VSAT in exam-date order, no VSAT last, with an exact total", () => {
    const t = reportByVsat(cells);
    expect(t.rows.map((r) => [r.label, r.offers])).toEqual([["VSAT - 1", 2], ["VSAT 2", 2], ["No VSAT", 1]]);
    expect(t.rows[0].arpuOl).toBe(1_050_000);
    expect(t.total.offers).toBe(5);
    expect(t.total.arpuOl).toBe(4_100_000 / 4);
  });
  it("one row per campus, no campus last", () => {
    expect(reportByCampus(cells).rows.map((r) => [r.label, r.offers])).toEqual([["Gurugram", 3], ["Pune", 1], ["No campus", 1]]);
  });
});

describe("todayIndia / validAsOn", () => {
  it("uses the India date (late evening UTC is already the next day)", () => {
    expect(todayIndia(new Date("2026-12-21T19:00:00Z"))).toBe("2026-12-22");
    expect(todayIndia(new Date("2026-12-22T10:00:00Z"))).toBe("2026-12-22");
  });
  it("accepts real dates from 2024 up to today only", () => {
    expect(validAsOn("2026-12-22", "2026-12-22")).toBe(true);
    expect(validAsOn("2024-01-01", "2026-12-22")).toBe(true);
    expect(validAsOn("2026-12-23", "2026-12-22")).toBe(false);
    expect(validAsOn("2023-12-31", "2026-12-22")).toBe(false);
    expect(validAsOn("2026-02-30", "2026-12-22")).toBe(false);
    expect(validAsOn("22-12-2026", "2026-12-22")).toBe(false);
    expect(validAsOn("", "2026-12-22")).toBe(false);
  });
});

describe("refundActions", () => {
  it("not paid → nothing; paid → request or complete; requested → complete or withdraw; refunded → nothing", () => {
    expect(refundActions({ paid_now: false, refund_status: null })).toEqual([]);
    expect(refundActions({ paid_now: true, refund_status: null })).toEqual(["request", "complete"]);
    expect(refundActions({ paid_now: true, refund_status: "requested" })).toEqual(["complete", "withdraw"]);
    expect(refundActions({ paid_now: true, refund_status: "completed" })).toEqual([]);
  });
});

describe("parseRefundAmount", () => {
  it("empty means the seat fee paid (the database fills it in)", () => {
    expect(parseRefundAmount("  ", 50000)).toEqual({ ok: true, value: null });
  });
  it("accepts plain, comma and paise amounts up to the seat fee", () => {
    expect(parseRefundAmount("50000", 50000)).toEqual({ ok: true, value: 50000 });
    expect(parseRefundAmount("₹25,000", 50000)).toEqual({ ok: true, value: 25000 });
    expect(parseRefundAmount("49999.50", 50000)).toEqual({ ok: true, value: 49999.5 });
    expect(parseRefundAmount("70000", null)).toEqual({ ok: true, value: 70000 });
  });
  it("refuses zero, negative, too much, too many decimals and text", () => {
    for (const bad of ["0", "-5", "50000.001", "1e5", "abc", "5O000"]) expect(parseRefundAmount(bad, 50000).ok).toBe(false);
    const r = parseRefundAmount("60000", 50000);
    expect(r.ok).toBe(false);
    if (!r.ok) expect(r.error).toContain("₹50,000");
  });
});

describe("refundRequest", () => {
  it("sends only the keys the database accepts; the amount only when completing", () => {
    expect(refundRequest("A1", "request", 50000, "")).toEqual({ application_id: "A1", action: "request" });
    expect(refundRequest("A1", "complete", 25000, "  Parent asked ")).toEqual({ application_id: "A1", action: "complete", amount: 25000, note: "Parent asked" });
    expect(refundRequest("A1", "complete", null, "")).toEqual({ application_id: "A1", action: "complete" });
    expect(refundRequest("A1", "withdraw", 10, "x")).toEqual({ application_id: "A1", action: "withdraw", note: "x" });
  });
  it("cuts a long note to 500 characters", () => {
    expect((refundRequest("A1", "request", null, "y".repeat(600)).note as string).length).toBe(500);
  });
});
