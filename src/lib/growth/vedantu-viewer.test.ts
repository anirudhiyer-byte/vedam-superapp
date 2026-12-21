import { describe, expect, it } from "vitest";
import { parseViewerList, toVdColumn, toVdRow, viewerError, VIEWER_ROW_KEYS } from "./vedantu-viewer";
import { kpis, totalCpa, totalSpend, valueOf } from "./vedantu";
import { perfKpis } from "./vedantu-perf";

// one row exactly as growth_vd_viewer_list (0264) returns it
const apiRow = (o: Record<string, unknown> = {}) => ({
  id: "r1", channel: "Chan A", live_link: "https://youtu.be/a", utm_link: "https://x.test/a?utm_source=yt", live_date: "2026-01-10",
  campaign: "VSAT-10", expected_views: 1000, actual_views: 1200, video_spend: 5000, cpa: 100,
  leads: 4, payments: 2, enrollments: 1, leads_all: 6, payments_all: 3, enrollments_all: 2, ...o,
});
const apiCol = (key: string, type = "computed", label = key) => ({ key, label, type });

describe("toVdRow: only the allowed fields", () => {
  it("copies the 16 fields and leaves Notes, added values and audit fields empty", () => {
    const r = toVdRow(apiRow())!;
    expect(r).toMatchObject({ id: "r1", channel: "Chan A", campaign: "VSAT-10", video_spend: 5000, cpa: 100, leads_all: 6, payments_all: 3 });
    expect(r.notes).toBeNull();
    expect(r.extra).toEqual({});
    expect(r.utm_key).toBeNull();
    expect(r.deleted_at).toBeNull();
    expect(r.campaign_id).toBeNull();
  });

  it("ignores fields the database should never send (notes, extra, created_by)", () => {
    const r = toVdRow(apiRow({ notes: "SECRET", extra: { x_city: "SECRET" }, created_by: "u1", utm_key: "k" }))!;
    expect(JSON.stringify(r)).not.toContain("SECRET");
    expect(r.utm_key).toBeNull();
    expect(Object.keys(r)).not.toContain("created_by");
  });

  it("numbers: strings from numeric columns become numbers, junk becomes 0, empty views stay empty", () => {
    const r = toVdRow(apiRow({ video_spend: "2500.50", cpa: "x", expected_views: null, actual_views: undefined, leads: "3" }))!;
    expect(r.video_spend).toBe(2500.5);
    expect(r.cpa).toBe(0);
    expect(r.expected_views).toBeNull();
    expect(r.actual_views).toBeNull();
    expect(r.leads).toBe(3);
  });

  it("a row without an id is dropped", () => {
    expect(toVdRow(apiRow({ id: null }))).toBeNull();
    expect(toVdRow(apiRow({ id: 5 }))).toBeNull();
  });

  it("the row keys the page reads are exactly the 16 the database sends", () => {
    expect([...VIEWER_ROW_KEYS].sort()).toEqual(Object.keys(apiRow()).sort());
  });
});

describe("toVdColumn: only the allowed columns", () => {
  it("keeps the standard columns, read only and visible", () => {
    expect(toVdColumn(apiCol("video_spend", "number", "Video Spend"))).toEqual({
      key: "video_spend", label: "Video Spend", type: "number", required: false, standard: true, hidden: false,
    });
  });

  it("drops Notes, added (x_) columns and unknown keys", () => {
    expect(toVdColumn(apiCol("notes", "text"))).toBeNull();
    expect(toVdColumn(apiCol("x_city", "text"))).toBeNull();
    expect(toVdColumn(apiCol("created_by", "text"))).toBeNull();
    expect(toVdColumn(apiCol("", "text"))).toBeNull();
  });

  it("an unknown type is shown as text; an empty label falls back to the key", () => {
    expect(toVdColumn(apiCol("channel", "weird", "  "))).toMatchObject({ key: "channel", label: "channel", type: "text" });
  });
});

describe("parseViewerList", () => {
  it("rows and columns in the database order; bad entries and repeated columns dropped", () => {
    const out = parseViewerList({
      rows: [apiRow(), apiRow({ id: "r2" }), null, "x", apiRow({ id: null })],
      columns: [apiCol("channel", "text"), apiCol("notes", "text"), apiCol("video_spend", "number"), apiCol("channel", "text"), 7],
    })!;
    expect(out.rows.map((r) => r.id)).toEqual(["r1", "r2"]);
    expect(out.columns.map((c) => c.key)).toEqual(["channel", "video_spend"]);
  });

  it("anything that is not { rows: [], columns: [] } is refused", () => {
    expect(parseViewerList(null)).toBeNull();
    expect(parseViewerList([])).toBeNull();
    expect(parseViewerList({ rows: [] })).toBeNull();
    expect(parseViewerList({ rows: {}, columns: [] })).toBeNull();
    expect(parseViewerList({ rows: [], columns: [] })).toEqual({ rows: [], columns: [] });
  });
});

describe("the same numbers as the admin screens (same helpers)", () => {
  it("Total CPA = CPA × Payments (all time), Total Spend = Video Spend + Total CPA", () => {
    const r = toVdRow(apiRow())!;
    expect(totalCpa(r)).toBe(300);
    expect(totalSpend(r)).toBe(5300);
    expect(valueOf(r, "total_spend")).toBe(5300);
    expect(valueOf(r, "enrollments")).toBe(2);   // the Listing's Enrollments column is all time
  });

  it("Listing cards and Performance cards add the rows up", () => {
    const rows = parseViewerList({ rows: [apiRow(), apiRow({ id: "r2", video_spend: 1000, cpa: 0, actual_views: 800, payments_all: 0 })], columns: [] })!.rows;
    const k = kpis(rows);
    expect(k).toEqual({ postsLive: 2, totalSpend: 6300, videoSpend: 6000, totalCpaSpend: 300, totalViews: 2000 });
    const p = perfKpis(rows, "2026-12-31");
    expect(p.leadsAll).toBe(12);
    expect(p.totalViews).toBe(2000);
  });
});

describe("viewerError", () => {
  it("a sentence for each code; nothing technical leaks", () => {
    expect(viewerError("FORBIDDEN")).toMatch(/does not have access/);
    expect(viewerError("RATE_LIMITED")).toMatch(/Wait a minute/);
    expect(viewerError("NOT_SIGNED_IN")).toMatch(/Sign in again/);
    expect(viewerError("NETWORK")).toMatch(/connection/);
    expect(viewerError("relation does not exist")).toBe("Could not load the Vedantu dashboard. Please try again.");
    expect(viewerError(null)).toBe("Could not load the Vedantu dashboard. Please try again.");
  });
});
