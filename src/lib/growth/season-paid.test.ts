import { describe, expect, it } from "vitest";
import { barKeyFor, buildPaidBars, fmtShare, paidArcs, share, sourceNote, type PaidResult } from "./season-paid";
import { buildSlices, DONUT_TOP, NONE_COLOR, OTHER_COLOR, SLICE_COLORS, type SourcesResult } from "./season-sources";

const res = (sources: { source: string | null; leads: number; paid: number }[], extra: Partial<PaidResult> = {}): PaidResult => ({
  total_leads: sources.reduce((a, s) => a + s.leads, 0) + (extra.rest?.leads ?? 0),
  total_paid: sources.reduce((a, s) => a + s.paid, 0),
  sources,
  rest: { sources: 0, leads: 0 },
  paid_outside_window: 0,
  paid_source_differs: 0,
  from: "2026-11-01",
  to: "2026-12-03",
  locked: false,
  campaign: null,
  ...extra,
});
const sumPaid = (xs: { paid: number }[]) => xs.reduce((a, s) => a + s.paid, 0);

// the staging shape on 3 Dec 2026 (1 Nov → 3 Dec): 504 leads, 19 paid
const staging = res([
  { source: "youtube", leads: 46, paid: 5 }, { source: "meta", leads: 18, paid: 3 }, { source: "google", leads: 9, paid: 2 },
  { source: "instagram", leads: 6, paid: 0 }, { source: "zzalpha_a", leads: 2, paid: 2 }, { source: "zzalpha_b", leads: 2, paid: 1 },
  { source: "zzqa_cons", leads: 2, paid: 1 }, { source: "direct", leads: 1, paid: 1 }, { source: "school connect", leads: 1, paid: 0 },
  { source: "zzqa_other", leads: 1, paid: 1 }, { source: "zzqa_tg", leads: 1, paid: 1 }, { source: "zzqa_vd", leads: 1, paid: 1 },
  { source: null, leads: 414, paid: 1 },
], { paid_outside_window: 3 });

describe("share / fmtShare", () => {
  it("is paid ÷ all paid with one decimal", () => {
    expect(share(5, 19)).toBe(26.3);
    expect(share(19, 19)).toBe(100);
    expect(share(0, 19)).toBe(0);
    expect(fmtShare(26.3)).toBe("26.3%");
    expect(fmtShare(0)).toBe("0.0%");
  });
  it("is 0 when nothing is paid (never NaN or Infinity)", () => {
    expect(share(0, 0)).toBe(0);
    expect(share(3, 0)).toBe(0);
    expect(share(Number.NaN, 10)).toBe(0);
  });
});

describe("buildPaidBars", () => {
  it("uses the donut's slices: same keys, labels, colours and order", () => {
    const bars = buildPaidBars(staging);
    const donut: SourcesResult = {
      total: staging.total_leads, sources: staging.sources.map((s) => ({ source: s.source, leads: s.leads })),
      rest: { sources: 0, leads: 0 }, from: null, to: null, locked: false, campaign: null,
    };
    const slices = buildSlices(donut);
    expect(bars.map((b) => b.key)).toEqual(slices.map((s) => s.key));
    expect(bars.map((b) => b.label)).toEqual(slices.map((s) => s.label));
    expect(bars.map((b) => b.color)).toEqual(slices.map((s) => s.color));
    expect(bars.map((b) => b.leads)).toEqual(slices.map((s) => s.leads));
  });

  it("adds up to the Paid card (all paid lands in some bar)", () => {
    const bars = buildPaidBars(staging);
    expect(sumPaid(bars)).toBe(staging.total_paid);
    expect(staging.total_paid).toBe(19);
  });

  it("puts the small sources in Other with their paid, and No source last", () => {
    const bars = buildPaidBars(staging);
    expect(bars.slice(0, DONUT_TOP).map((b) => b.source)).toEqual(["youtube", "meta", "google", "instagram", "zzalpha_a", "zzalpha_b"]);
    // Other = zzqa_cons 2 + direct 1 + school connect 1 + zzqa_other 1 + zzqa_tg 1 + zzqa_vd 1 = 7 leads, 5 paid
    expect(bars[DONUT_TOP]).toMatchObject({ key: "other", leads: 7, paid: 5, members: 6, color: OTHER_COLOR, clickable: false });
    expect(bars[DONUT_TOP + 1]).toMatchObject({ key: "none", leads: 414, paid: 1, color: NONE_COLOR, clickable: false });
    expect(bars.slice(0, DONUT_TOP).map((b) => b.color)).toEqual([...SLICE_COLORS]);
  });

  it("works out each bar's share of the Paid card (not paid ÷ leads)", () => {
    const bars = buildPaidBars(staging);
    expect(bars[0].share).toBe(26.3);  // youtube 5 / 19
    expect(bars[3].share).toBe(0);     // instagram 0 / 19
    expect(bars[DONUT_TOP].share).toBe(26.3);    // Other 5 / 19
    expect(bars[DONUT_TOP + 1].share).toBe(5.3); // No source 1 / 19
    expect(bars.every((b) => !("l2p" in b))).toBe(true);
  });

  it("a source with paid but no leads goes into Other (it is not a donut slice)", () => {
    const bars = buildPaidBars(res([{ source: "a", leads: 3, paid: 1 }, { source: "zzyoutube", leads: 0, paid: 2 }]));
    expect(bars.map((b) => b.key)).toEqual(["s:a", "other"]);
    expect(bars[1]).toMatchObject({ leads: 0, paid: 2, share: 66.7 });
    expect(sumPaid(bars)).toBe(3);
  });

  it("adds the sources beyond the 100 rows to Other's leads", () => {
    const bars = buildPaidBars(res([{ source: "a", leads: 5, paid: 1 }], { rest: { sources: 4, leads: 7 } }), 1);
    expect(bars.map((b) => b.key)).toEqual(["s:a", "other"]);
    expect(bars[1]).toMatchObject({ leads: 7, paid: 0, members: 4 });
  });

  it("only a named source with paid can be clicked", () => {
    const bars = buildPaidBars(staging);
    expect(bars[0]).toMatchObject({ source: "youtube", clickable: true, why: "" });
    expect(bars[3]).toMatchObject({ source: "instagram", clickable: false });
    expect(bars[3].why).toMatch(/No paid/);
  });

  it("does not open a list that would also catch another source (the filter is 'contains')", () => {
    const bars = buildPaidBars(res([{ source: "meta", leads: 5, paid: 1 }, { source: "metaads", leads: 4, paid: 2 }]));
    expect(bars[0]).toMatchObject({ source: "meta", clickable: false });
    expect(bars[0].why).toContain("metaads");
    expect(bars[1]).toMatchObject({ source: "metaads", clickable: true });
  });

  it("a source that only contains another as a lead-only source is still fine", () => {
    const bars = buildPaidBars(res([{ source: "meta", leads: 5, paid: 1 }, { source: "metaads", leads: 4, paid: 0 }]));
    expect(bars[0].clickable).toBe(true);
  });

  it("is empty for a window without leads or paid", () => {
    expect(buildPaidBars(res([]))).toEqual([]);
  });

  it("ignores broken rows and keeps odd text as text", () => {
    const r = res([{ source: "<script>alert(1)</script>", leads: 2, paid: 1 }]);
    r.sources.push({ source: "b", leads: Number.NaN, paid: -1 } as never, null as never);
    const bars = buildPaidBars(r);
    expect(bars.map((b) => b.label)).toEqual(["<script>alert(1)</script>"]);
    expect(sumPaid(bars)).toBe(1);
  });

  it("does not change its input", () => {
    const copy = JSON.parse(JSON.stringify(staging));
    buildPaidBars(staging);
    expect(staging).toEqual(copy);
  });
});

describe("barKeyFor (hover shared with the donut)", () => {
  const bars = buildPaidBars(staging);
  it("keeps a key that is a bar", () => {
    expect(barKeyFor("s:youtube", bars)).toBe("s:youtube");
    expect(barKeyFor("none", bars)).toBe("none");
  });
  it("sends a small source or the rest line from the donut list to Other", () => {
    expect(barKeyFor("s:zzqa_tg", bars)).toBe("other");
    expect(barKeyFor("rest", bars)).toBe("other");
  });
  it("is null for nothing", () => {
    expect(barKeyFor(null, bars)).toBeNull();
    expect(barKeyFor("s:x", buildPaidBars(res([{ source: "x", leads: 1, paid: 0 }])))).toBe("s:x");
  });
});

describe("sourceNote", () => {
  it("says how many paid have a different source on the lead and on the application (production, 3 Dec 2026)", () => {
    const prod = res([{ source: "school connect", leads: 435, paid: 40 }, { source: "whatsapp", leads: 93, paid: 37 }], { paid_source_differs: 37 });
    expect(sourceNote(prod)).toBe("37 of 77 paid have a different source on their lead (the leads donut) than on their application (this donut), so the two charts are not a conversion rate.");
  });
  it("is null when no paid lead differs (staging)", () => {
    expect(sourceNote(staging)).toBeNull();
  });
});

describe("paidArcs (the paid donut)", () => {
  it("one slice per bar with paid, in the bars' order and colours, adding up to the whole donut", () => {
    const bars = buildPaidBars(staging);
    const arcs = paidArcs(bars);
    const withPaid = bars.filter((b) => b.paid > 0);
    expect(arcs.map((a) => a.key)).toEqual(withPaid.map((b) => b.key));
    expect(arcs.map((a) => a.color)).toEqual(withPaid.map((b) => b.color));
    expect(arcs.reduce((a, x) => a + x.part, 0)).toBeCloseTo(1, 10);
    expect(arcs[0]).toMatchObject({ key: "s:youtube", clickable: true });
    expect(arcs[0].part).toBeCloseTo(5 / 19, 10);
  });
  it("a source with 0 paid gets no slice (it stays in the list)", () => {
    const bars = buildPaidBars(staging);
    expect(bars.some((b) => b.key === "s:instagram")).toBe(true);
    expect(paidArcs(bars).some((a) => a.key === "s:instagram")).toBe(false);
  });
  it("keeps each bar's clickable flag (Other, No source and a clashing source cannot be clicked)", () => {
    const arcs = paidArcs(buildPaidBars(staging));
    expect(arcs.find((a) => a.key === "other")?.clickable).toBe(false);
    expect(arcs.find((a) => a.key === "none")?.clickable).toBe(false);
    const clash = paidArcs(buildPaidBars(res([{ source: "meta", leads: 5, paid: 1 }, { source: "metaads", leads: 4, paid: 2 }])));
    expect(clash.map((a) => [a.key, a.clickable])).toEqual([["s:meta", false], ["s:metaads", true]]);
  });
  it("is empty when nothing is paid (no NaN slices)", () => {
    expect(paidArcs(buildPaidBars(res([{ source: "a", leads: 3, paid: 0 }])))).toEqual([]);
    expect(paidArcs([])).toEqual([]);
  });
  it("a single source with paid is the whole donut", () => {
    expect(paidArcs(buildPaidBars(res([{ source: "a", leads: 3, paid: 2 }])))).toEqual([{ key: "s:a", color: SLICE_COLORS[0], part: 1, clickable: true }]);
  });
});
