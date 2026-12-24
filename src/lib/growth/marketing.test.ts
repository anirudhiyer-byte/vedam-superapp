import { describe, expect, it } from "vitest";
import {
  activeSpan, adCards, bestV2l, countTicks, cplGuides, cumulative, nearestIndex, niceCeil, shortPlatform, csvToRows, errorText, fillWeeks, fmtCompact, groupTotals, highestL2p, importErrors, inRange, inflCards,
  aliasesByRow, labelIndexes, lastDays, lowestCpp, parseAliasInput, parseAmount, shareBar, unmatchedTotals, matchesTerms, metrics, mondayOf, splitTerms, timingParts, totals, youTubeId,
  type AdRow, type CustomColumn, type PerfRow, type PostRow,
} from "./marketing";
import { fmtInr, fmtInr2, whenSpent } from "./marketing";

const perf = (o: Partial<PerfRow>): PerfRow => ({
  id: "r", utm_key: null, campaign_id: null, campaign: null, cost: 0, platform: "Meta", live_date: null, label: "x",
  influencer_id: null, influencer: null, views: null, status: "Enabled", live_link: null, utm_link: null, leads: 0, payments: 0, enrollments: 0, ...o,
});
const ad = (o: Partial<AdRow>): AdRow => ({
  id: "a", serial_no: 1, ad_name: "x", platform: "Meta", campaign_id: "c9", campaign: "VSAT-9", campaign_status: "Enabled", live_date: null,
  spend: 0, utm_link: null, notes: null, extra: {}, updated_at: "", utm_key: null, leads: null, payments: null, enrollments: null,
  leads_all: 0, payments_all: 0, enrollments_all: 0, ...o,
});

describe("search", () => {
  it("splits on commas and ORs the terms", () => {
    expect(splitTerms(" Meta, google ,, ")).toEqual(["meta", "google"]);
    expect(matchesTerms(["Ad A", "Meta"], splitTerms("google, meta"))).toBe(true);
    expect(matchesTerms(["Ad A", "Meta"], splitTerms("google"))).toBe(false);
    expect(matchesTerms(["x"], [])).toBe(true);
  });
  it("date range is inclusive and a missing date is out when a bound is set", () => {
    expect(inRange("2026-05-12", "2026-05-01", "2026-05-12")).toBe(true);
    expect(inRange("2026-05-13", "2026-05-01", "2026-05-12")).toBe(false);
    expect(inRange(null, "2026-05-01", "")).toBe(false);
    expect(inRange(null, "", "")).toBe(true);
  });
});

describe("metrics", () => {
  it("CPL, CPP, L2P, V2L; no divide by zero", () => {
    const m = metrics(10000, 50, 5, 1, 100000);
    expect([m.cpl, m.cpp, m.l2p, m.v2l, m.p2e]).toEqual([200, 2000, 10, 0.05, 20]);
    const z = metrics(500, 0, 0, 0, 0);
    expect([z.cpl, z.cpp, z.l2p, z.v2l]).toEqual([null, null, null, null]);
  });
  // Since migration 0113 the database gives each lead to ONE row, even when rows share a UTM
  // (the VSAT-8 reel and its VSAT-9 rerun: 67 + 50 = the UTM's 117), so totals are a plain sum.
  // Before 0113 every such row carried all of the UTM's leads and this function de-duplicated them.
  it("rows sharing a UTM have their own leads (0113): totals add the rows up", () => {
    const rows = [
      // a past Live Date: spend counts only for rows dated on or before today (spend-rule.ts, owner approved 17 Dec 2026)
      perf({ id: "1", utm_key: "u", campaign_id: "c8", cost: 100, leads: 67, payments: 5, enrollments: 1, live_date: "2026-11-01" }),
      perf({ id: "2", utm_key: "u", campaign_id: "c9", cost: 50, leads: 50, payments: 5, live_date: "2026-11-01" }),
      perf({ id: "3", utm_key: "u", campaign_id: "c9", cost: 25, leads: 4, payments: 1, live_date: "2026-11-01" }),
      perf({ id: "4", utm_key: null, cost: 10, leads: 0, live_date: "2026-11-01" }),
    ];
    expect(totals(rows)).toMatchObject({ spend: 185, leads: 121, payments: 11, enrollments: 1 });
    expect(totals([])).toMatchObject({ spend: 0, leads: 0, cpl: null });
    const g = groupTotals(rows, (r) => r.campaign_id ?? "-");
    expect(g.map((x) => [x.key, x.m.spend, x.m.leads, x.m.payments])).toEqual([["c8", 100, 67, 5], ["c9", 75, 54, 6], ["-", 10, 0, 0]]);
  });
  it("funnel bar width: share of the base, at least 2 when above zero, never over 100", () => {
    expect([shareBar(395, 395), shareBar(41, 395), shareBar(1, 1000), shareBar(0, 395), shareBar(5, 0), shareBar(500, 395)])
      .toEqual([100, (41 / 395) * 100, 2, 0, 0, 100]);
  });
  it("lead timing: non-empty parts in order with their share; nothing for no data or zero leads", () => {
    const t = timingParts({ before: 10, d0_7: 14, d8_30: 3, d31p: 3, no_live: 0 });
    expect(t.total).toBe(30);
    expect(t.parts.map((p) => [p.k, p.n, Math.round(p.pct)])).toEqual([["before", 10, 33], ["d0_7", 14, 47], ["d8_30", 3, 10], ["d31p", 3, 10]]);
    expect(t.parts.reduce((a, p) => a + p.pct, 0)).toBeCloseTo(100);
    expect(timingParts({ before: 0, d0_7: 0, d8_30: 0, d31p: 0, no_live: 2 }).parts).toEqual([{ k: "no_live", label: "No live date", n: 2, pct: 100 }]);
    expect(timingParts(null)).toEqual({ total: 0, parts: [] });
    expect(timingParts({ before: 0, d0_7: 0, d8_30: 0, d31p: 0, no_live: 0 })).toEqual({ total: 0, parts: [] });
  });
  it("best cards: lowest CPP needs a payment; L2P and V2L need at least 20 leads", () => {
    const rows = [
      perf({ id: "tiny", cost: 1000, leads: 1, payments: 1, views: 10 }),            // 100% L2P but only 1 lead
      perf({ id: "good", cost: 40000, leads: 40, payments: 8, views: 20000 }),       // 20% L2P, CPP 5000
      perf({ id: "cheap", cost: 8000, leads: 25, payments: 4, views: 100000 }),      // CPP 2000, 16%
      perf({ id: "none", cost: 500, leads: 30, payments: 0 }),
    ];
    expect(lowestCpp(rows)?.row.id).toBe("tiny");
    expect(highestL2p(rows)?.row.id).toBe("good");
    expect(bestV2l(rows)?.row.id).toBe("good");
    expect(highestL2p([perf({ leads: 19, payments: 10 })])).toBeNull();
  });
});

describe("listing cards", () => {
  it("ads: unique / running / paused by UTM; in-window per UTM+campaign; all-time per UTM", () => {
    const rows = [
      ad({ id: "1", utm_key: "u1", campaign_id: "c9", spend: 100, leads: 3, payments: 2, enrollments: 1, leads_all: 4, payments_all: 3, enrollments_all: 1 }),
      ad({ id: "2", utm_key: "u1", campaign_id: "c9", spend: 50, leads: 3, payments: 2, enrollments: 1, leads_all: 4, payments_all: 3, enrollments_all: 1, campaign_status: "Paused" }),
      ad({ id: "3", utm_key: "u1", campaign_id: "c10", spend: 10, leads: 1, payments: 1, enrollments: 0, leads_all: 4, payments_all: 3, enrollments_all: 1 }),
      ad({ id: "4", utm_key: "u2", campaign_id: "c9", spend: 5, leads: 2, payments: 1, enrollments: 0, leads_all: 2, payments_all: 1, enrollments_all: 0, campaign_status: "Paused" }),
      ad({ id: "5", utm_key: null, spend: 1 }),
    ];
    const c = adCards(rows);
    expect([c.uniqueAds, c.running, c.paused, c.spend]).toEqual([3, 2, 2, 166]);
    expect(c.iw).toEqual({ l: 6, p: 4, e: 1 });
    expect(c.all).toEqual({ l: 6, p: 4, e: 1 });
    expect(c.anyWindow).toBe(true);
  });
  it("influencers: live posts, unique channels, spend, views", () => {
    const p = (o: Partial<PostRow>) => ({ influencer_id: "i1", live_status: "Live", live_date: "2026-11-01", cost: 0, actual_views: null, ...o }) as PostRow;
    expect(inflCards([p({ cost: 25000, actual_views: 17200 }), p({ influencer_id: "i2", live_status: "Planned", cost: 0 }), p({ cost: 100, actual_views: 5 })]))
      .toEqual({ postsLive: 2, channels: 2, spend: 25100, views: 17205 });
  });
});

describe("weeks", () => {
  it("monday of a week; gaps filled with zero", () => {
    expect(mondayOf("2026-05-03")).toBe("2026-04-27");
    expect(mondayOf("2026-05-04")).toBe("2026-05-04");
    const w = fillWeeks([{ week: "2026-04-27", leads: 2, payments: 0, enrollments: 0 }, { week: "2026-05-18", leads: 0, payments: 1, enrollments: 0 }]);
    expect(w.map((x) => [x.week, x.leads, x.payments])).toEqual([["2026-04-27", 2, 0], ["2026-05-04", 0, 0], ["2026-05-11", 0, 0], ["2026-05-18", 0, 1]]);
    // 1 May 2026 is a Friday and 12 May a Tuesday: the weeks of 27 Apr, 4 May and 11 May
    expect(fillWeeks([], "2026-05-01", "2026-05-12").map((x) => x.week)).toEqual(["2026-04-27", "2026-05-04", "2026-05-11"]);
    expect(fillWeeks([])).toEqual([]);
  });

  it("money typed with Indian commas or ₹ is read as a number", () => {
    expect(parseAmount("1,00,000")).toBe(100000);
    expect(parseAmount("₹50,000")).toBe(50000);
    expect(parseAmount(" 2500 ")).toBe(2500);
    expect(parseAmount("12.5")).toBe(12.5);
    expect(parseAmount("")).toBeNull();
    expect(parseAmount("abc")).toBeNull();
  });

  it("y ticks are whole numbers with no repeats", () => {
    expect(countTicks(0)).toEqual({ top: 1, ticks: [0, 1] });
    expect(countTicks(1)).toEqual({ top: 1, ticks: [0, 1] });
    expect(countTicks(3)).toEqual({ top: 4, ticks: [0, 2, 4] });
    expect(countTicks(7)).toEqual({ top: 10, ticks: [0, 5, 10] });
    expect(countTicks(16)).toEqual({ top: 20, ticks: [0, 10, 20] });
    expect(countTicks(950)).toEqual({ top: 1000, ticks: [0, 500, 1000] });
    for (const m of [0, 1, 2, 3, 4, 5, 9, 11, 37, 101, 2500]) {
      const { top, ticks } = countTicks(m);
      expect(top).toBeGreaterThanOrEqual(m);
      expect(new Set(ticks).size).toBe(ticks.length);
      expect(ticks.every((v) => Number.isInteger(v))).toBe(true);
    }
  });

  it("x labels never closer than the gap; first and last always shown", () => {
    const xs = Array.from({ length: 30 }, (_, i) => 40 + i * 12);   // 30 weeks, 12px apart
    const idx = labelIndexes(xs, 60);
    expect(idx[0]).toBe(0);
    expect(idx[idx.length - 1]).toBe(29);
    for (let i = 1; i < idx.length; i++) expect(xs[idx[i]] - xs[idx[i - 1]]).toBeGreaterThanOrEqual(60);
    expect(labelIndexes([100], 60)).toEqual([0]);
    expect(labelIndexes([40, 380], 60)).toEqual([0, 1]);
    expect(labelIndexes([40, 70], 60)).toEqual([0, 1]);                 // two points: both labelled (start / end anchored)
  });
});

describe("csv import", () => {
  const cols: CustomColumn[] = [{ channel: "ads", key: "x_creative_type", label: "Creative Type", type: "select", required: true, options: ["Static", "Video"] }];
  it("maps the usual headings and custom labels; computed columns are ignored, unknown ones reported", () => {
    const r = csvToRows('Ad Name,Used In,Platform,Spend,UTM Link,Leads,Creative Type,Mood\n"Ad, one",VSAT-9,Meta,"12,000",https://x.org/?utm_source=a,15,Video,happy\n', "ads", cols);
    expect(r.ok).toBe(true);
    if (!r.ok) return;
    expect(r.data.rows).toEqual([{ ad_name: "Ad, one", campaign: "VSAT-9", platform: "Meta", spend: "12,000", utm_link: "https://x.org/?utm_source=a", extra: { x_creative_type: "Video" } }]);
    expect(r.data.ignored).toEqual(["Leads"]);
    expect(r.data.unknown).toEqual(["Mood"]);
  });
  it("influencer headings, empty cells left out, header-only file refused", () => {
    const r = csvToRows("Influencer,Platform,Live Status,Views\nHiten Codes,YouTube Shorts,Live,\n", "influencers", []);
    expect(r.ok && r.data.rows).toEqual([{ influencer: "Hiten Codes", platform: "YouTube Shorts", live_status: "Live" }]);
    expect(csvToRows("Ad Name\n", "ads", []).ok).toBe(false);
    expect(csvToRows("Foo,Bar\n1,2\n", "ads", []).ok).toBe(false);
  });
  it("database import errors become row-numbered lines (header = row 1)", () => {
    expect(importErrors('[{"row":2,"error":"BAD_VALUE: platform"},{"row":5,"error":"REQUIRED: x_creative_type"}]', () => "Creative Type"))
      .toEqual(["Row 3: Platform has a value that is not allowed.", "Row 6: Creative Type is required."]);
    expect(importErrors("not json", (k) => k)).toEqual([]);
  });
});

describe("errors + format", () => {
  it("codes become plain sentences; unknown text is never echoed", () => {
    expect(errorText("REQUIRED: campaign")).toBe("Used in (campaign) is required.");
    expect(errorText("BAD_VALUE: campaign")).toMatch(/does not exist/);
    expect(errorText("REQUIRED: x_creative_type", () => "Creative Type")).toBe("Creative Type is required.");
    expect(errorText("FORBIDDEN")).toMatch(/Only admins/);
    expect(errorText("VD_UTM_CONFLICT")).toMatch(/same UTM into one VSAT/);
    expect(errorText("<script>alert(1)</script>")).toBe("Something went wrong. Please try again.");
  });
  it("compact numbers in lakh / crore", () => {
    expect(fmtCompact(43044767)).toBe("4.30Cr");
    expect(fmtCompact(1502000)).toBe("15.02L");
    expect(fmtCompact(9266)).toBe("9,266");
  });
  it("YouTube ids from every link shape; others null", () => {
    expect(youTubeId("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=10")).toBe("dQw4w9WgXcQ");
    expect(youTubeId("https://youtu.be/dQw4w9WgXcQ?si=x")).toBe("dQw4w9WgXcQ");
    expect(youTubeId("https://youtube.com/shorts/dQw4w9WgXcQ")).toBe("dQw4w9WgXcQ");
    expect(youTubeId("https://www.instagram.com/reel/abc")).toBeNull();
    expect(youTubeId("javascript:alert(1)")).toBeNull();
  });
});

describe("compare charts helpers", () => {
  it("cumulative: running total", () => {
    expect(cumulative([0, 7, 0, 2, 1])).toEqual([0, 7, 7, 9, 10]);
    expect(cumulative([])).toEqual([]);
  });
  it("activeSpan: first to last week with activity on either side, padded, kept in range", () => {
    expect(activeSpan([0, 0, 0, 3, 0, 0, 0], [0, 0, 1, 0, 0, 2, 0])).toEqual([1, 6]);
    expect(activeSpan([5, 0], [0, 0])).toEqual([0, 1]);
    expect(activeSpan([0, 0, 4], [0, 0, 0], 0)).toEqual([2, 2]);
    expect(activeSpan([0, 0], [0, 0])).toBeNull();
  });
  it("nearestIndex: closest point, ties to the earlier one", () => {
    expect(nearestIndex([10, 20, 30], 24)).toBe(1);
    expect(nearestIndex([10, 20, 30], 25)).toBe(1);
    expect(nearestIndex([10, 20, 30], 99)).toBe(2);
    expect(nearestIndex([10], -5)).toBe(0);
  });
  it("niceCeil: 1-2-5 steps", () => {
    expect([niceCeil(0.7), niceCeil(1), niceCeil(1.2), niceCeil(3), niceCeil(1688), niceCeil(35000), niceCeil(0)]).toEqual([1, 1, 2, 5, 2000, 50000, 1]);
  });
  it("cplGuides: median CPL rounded, half and double; posts without cost or leads skipped", () => {
    // CPLs 2000, 1500, 1563, 2143 → median 1781 → 2000; guides 1000 / 2000 / 5000
    expect(cplGuides([{ cost: 12000, leads: 6 }, { cost: 15000, leads: 10 }, { cost: 25000, leads: 16 }, { cost: 30000, leads: 14 }, { cost: 0, leads: 5 }, { cost: 9000, leads: 0 }]))
      .toEqual([1000, 2000, 5000]);
    expect(cplGuides([{ cost: 0, leads: 3 }])).toEqual([]);
  });
  it("shortPlatform: short labels for pins and dots", () => {
    expect(["Instagram Reel", "Instagram Story", "YouTube Shorts", "YouTube - Dedicated", "YouTube - Semi-Dedicated"].map(shortPlatform))
      .toEqual(["Reel", "Story", "Shorts", "YT Dedicated", "YT Semi-Dedicated"]);
  });
});

describe("extra UTM keys + unmatched leads (0216)", () => {
  it("parseAliasInput: one per line or comma, trimmed, blanks and repeats (any case) dropped", () => {
    expect(parseAliasInput(" Google/VSAT_27_PMAX \n\n google/vsat_27_pmax , Paid/Meta/X\n")).toEqual(["Google/VSAT_27_PMAX", "Paid/Meta/X"]);
    expect(parseAliasInput("")).toEqual([]);
    expect(parseAliasInput(" \n , ")).toEqual([]);
  });
  it("aliasesByRow: groups by row in order, skips bad entries", () => {
    const m = aliasesByRow([
      { row_id: "r1", alias_key: "a" }, { row_id: "r2", alias_key: "b" }, { row_id: "r1", alias_key: "c" },
      { row_id: 5 as unknown as string, alias_key: "x" }, null as unknown as { row_id: string; alias_key: string },
    ]);
    expect(m.get("r1")).toEqual(["a", "c"]);
    expect(m.get("r2")).toEqual(["b"]);
    expect(m.size).toBe(2);
    expect(aliasesByRow(null).size).toBe(0);
  });
  it("unmatchedTotals: adds up the keys", () => {
    const k = (leads: number, payments: number) => ({ key: "k", leads, payments, enrollments: 0, first_date: null, last_date: null, suggest: [] });
    expect(unmatchedTotals([k(9, 0), k(6, 1)])).toEqual({ keys: 2, leads: 15, payments: 1, enrollments: 0 });
    expect(unmatchedTotals([])).toEqual({ keys: 0, leads: 0, payments: 0, enrollments: 0 });
  });
  it("lastDays: IST dates, inclusive of today", () => {
    // 10 Dec 2026, 20:00 UTC = 11 Dec 01:30 IST
    expect(lastDays(30, new Date("2026-12-10T20:00:00Z"))).toEqual({ from: "2026-11-12", to: "2026-12-11" });
    expect(lastDays(1, new Date("2026-12-10T06:00:00Z"))).toEqual({ from: "2026-12-10", to: "2026-12-10" });
  });
  it("errorText: alias codes become plain sentences", () => {
    expect(errorText("ALIAS_TAKEN")).toMatch(/another row/);
    expect(errorText("ALIAS_OWN_KEY")).toMatch(/own UTM link/);
    expect(errorText("ALIAS_IS_ROW_KEY")).toMatch(/UTM link of another row/);
    expect(errorText("ALIAS_TOO_MANY")).toMatch(/at most 5/);
    expect(errorText("BAD_VALUE: keys")).toBe("Extra UTM keys has a value that is not allowed.");
  });
});

// ───────────────────────────── CPV + CPL on the influencer funnel card ─────────────────────────────
describe("CPV and CPL (influencer funnel card)", () => {
  it("CPV = spend ÷ views, CPL = spend ÷ leads, CPP unchanged", () => {
    const m = metrics(249000, 262, 12, 0, 17300);
    expect(m.cpv).toBeCloseTo(14.393, 3);
    expect(m.cpl).toBeCloseTo(950.38, 2);
    expect(m.cpp).toBe(20750);
  });
  it("no views → CPV is null (shown as —); no spend → CPV 0; views default to 0", () => {
    expect(metrics(249000, 262, 12, 0, 0).cpv).toBeNull();
    expect(metrics(249000, 262, 12, 0).cpv).toBeNull();
    expect(metrics(0, 0, 0, 0, 500).cpv).toBe(0);
    expect(metrics(0, 0, 0, 0, 0)).toMatchObject({ cpv: null, cpl: null, cpp: null });
  });
  it("fmtInr2: ₹ with 2 decimals, Indian grouping, — for nothing", () => {
    expect(fmtInr2(0.47)).toBe("₹0.47");
    expect(fmtInr2(14.393)).toBe("₹14.39");
    expect(fmtInr2(14.396)).toBe("₹14.40");
    expect(fmtInr2(950)).toBe("₹950.00");
    expect(fmtInr2(123456.5)).toBe("₹1,23,456.50");
    expect(fmtInr2(0)).toBe("₹0.00");
    expect(fmtInr2(null)).toBe("—");
    expect(fmtInr2(undefined)).toBe("—");
    expect(fmtInr2(Number.NaN)).toBe("—");
    expect(fmtInr2(Number.POSITIVE_INFINITY)).toBe("—");
  });
  it("fmtInr is not changed: it still rounds to whole rupees", () => {
    expect(fmtInr(0.47)).toBe("₹0");
    expect(fmtInr(950.38)).toBe("₹950");
    expect(fmtInr(null)).toBe("—");
  });
  it("totals(): a Planned post's cost is not in CPV or CPL; a Live post dated after today is not either", () => {
    const rows = [
      perf({ id: "live", influencer_id: "i1", status: "Live", live_date: "2026-12-01", cost: 1000, views: 100, leads: 4 }),
      perf({ id: "planned", influencer_id: "i2", status: "Planned", live_date: "2026-12-05", cost: 5000, views: 0, leads: 0 }),
      perf({ id: "future", influencer_id: "i3", status: "Live", live_date: "2026-12-25", cost: 7000, views: 0, leads: 0 }),
    ];
    const m = totals(rows, "2026-12-20");
    expect(m).toMatchObject({ spend: 1000, views: 100, leads: 4, cpv: 10, cpl: 250 });
    // CPV uses the same spend as the card's "Total cost"
    expect(m.cpv).toBe(m.spend / m.views);
  });
  it("totals(): nothing to show → CPV and CPL are null", () => {
    expect(totals([], "2026-12-20")).toMatchObject({ spend: 0, views: 0, cpv: null, cpl: null });
    const noViews = totals([perf({ id: "a", influencer_id: "i1", status: "Live", live_date: "2026-12-01", cost: 1000, views: null, leads: 0 })], "2026-12-20");
    expect(noViews).toMatchObject({ spend: 1000, cpv: null, cpl: null });
  });
});

// ───────────────────────────── no cost counted → no "cost per …" ─────────────────────────────
describe("whenSpent (CPV / CPL with no cost counted)", () => {
  it("keeps the value when some cost is counted, gives null for ₹0 spend", () => {
    expect(whenSpent(782000, 0.4725)).toBe(0.4725);
    expect(whenSpent(1, 0)).toBe(0);
    expect(whenSpent(0, 0)).toBeNull();
    expect(whenSpent(0, 12.5)).toBeNull();
    expect(whenSpent(-5, 12.5)).toBeNull();
    expect(whenSpent(Number.NaN, 12.5)).toBeNull();
    expect(whenSpent(782000, null)).toBeNull();
  });
  it("Planned only: views and leads but no cost → CPV and CPL show —, not ₹0", () => {
    const planned = [
      perf({ id: "p1", influencer_id: "i1", status: "Planned", live_date: "2026-12-05", cost: 40000, views: 30000, leads: 5 }),
      perf({ id: "p2", influencer_id: "i2", status: "Planned", live_date: null, cost: 25000, views: 17000, leads: 3 }),
    ];
    const m = totals(planned, "2026-12-20");
    expect(m).toMatchObject({ spend: 0, views: 47000, leads: 8, cpv: 0, cpl: 0 }); // metrics() itself is not changed
    expect(fmtInr2(whenSpent(m.spend, m.cpv))).toBe("—");
    expect(fmtInr(whenSpent(m.spend, m.cpl))).toBe("—");
  });
  it("Live only is unchanged: the card still shows the real CPV and CPL", () => {
    const m = metrics(782000, 306, 35, 9, 1655000);
    expect(fmtInr2(whenSpent(m.spend, m.cpv))).toBe("₹0.47");
    expect(fmtInr(whenSpent(m.spend, m.cpl))).toBe("₹2,556");
  });
  it("nothing at all still shows —", () => {
    const m = totals([], "2026-12-20");
    expect(fmtInr2(whenSpent(m.spend, m.cpv))).toBe("—");
    expect(fmtInr(whenSpent(m.spend, m.cpl))).toBe("—");
  });
});
