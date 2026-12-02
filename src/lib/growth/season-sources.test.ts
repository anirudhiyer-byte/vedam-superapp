import { describe, expect, it } from "vitest";
import {
  buildRanking, buildSlices, DONUT_TOP, NONE_COLOR, NONE_LABEL, OTHER_COLOR, pct, SLICE_COLORS, SOURCE_FILTER_COL, sourceLabel,
  type SourcesResult,
} from "./season-sources";
import { columnsFor } from "./season";

const res = (sources: { source: string | null; leads: number }[], rest = { sources: 0, leads: 0 }): SourcesResult => ({
  total: sources.reduce((a, s) => a + s.leads, 0) + rest.leads,
  sources,
  rest,
  from: "2026-11-01",
  to: "2026-12-02",
  locked: false,
  campaign: null,
});
const sum = (xs: { leads: number }[]) => xs.reduce((a, s) => a + s.leads, 0);

describe("sourceLabel", () => {
  it("names known sources", () => {
    expect(sourceLabel("whatsapp")).toBe("WhatsApp");
    expect(sourceLabel("youtube")).toBe("YouTube");
    expect(sourceLabel("school connect")).toBe("School Connect");
    expect(sourceLabel("schoolconnect")).toBe("School Connect");
  });
  it("title-cases the rest and turns _ / - into spaces", () => {
    expect(sourceLabel("vedam_website")).toBe("Vedam Website");
    expect(sourceLabel("early registration")).toBe("Early Registration");
    expect(sourceLabel("education_fair")).toBe("Education Fair");
    expect(sourceLabel("paid")).toBe("Paid");
    expect(sourceLabel("  Meta  ")).toBe("Meta");
    expect(sourceLabel("a__b--c")).toBe("A B C");
  });
  it("calls an empty or missing source No source", () => {
    expect(sourceLabel(null)).toBe(NONE_LABEL);
    expect(sourceLabel("")).toBe(NONE_LABEL);
    expect(sourceLabel("   ")).toBe(NONE_LABEL);
  });
  it("keeps odd text as text (React escapes it)", () => {
    expect(sourceLabel("<script>alert(1)</script>")).toBe("<script>alert(1)</script>");
  });
});

describe("pct", () => {
  it("rounds to one decimal", () => {
    expect(pct(437, 673)).toBe(64.9);
    expect(pct(1, 3)).toBe(33.3);
    expect(pct(2, 3)).toBe(66.7);
  });
  it("is 0 for a 0 or missing total and for 0 leads", () => {
    expect(pct(5, 0)).toBe(0);
    expect(pct(0, 10)).toBe(0);
    expect(pct(5, Number.NaN)).toBe(0);
  });
});

describe("buildSlices", () => {
  // the production shape on 2 Dec 2026: one large source and a long tail
  const prod = res([
    { source: "school connect", leads: 437 }, { source: "whatsapp", leads: 93 }, { source: "paid", leads: 53 },
    { source: "vedam_website", leads: 46 }, { source: "direct", leads: 13 }, { source: "email", leads: 11 },
    { source: "telegram", leads: 5 }, { source: "early registration", leads: 4 }, { source: "consultant", leads: 3 },
    { source: "google", leads: 2 }, { source: "instagram", leads: 2 }, { source: "meta", leads: 1 },
    { source: "education_fair", leads: 1 }, { source: "schoolconnect", leads: 1 }, { source: null, leads: 1 },
  ]);

  it("keeps the top named sources, groups the rest into Other, and adds No source", () => {
    const s = buildSlices(prod);
    expect(s.map((x) => x.kind)).toEqual(["source", "source", "source", "source", "source", "source", "other", "none"]);
    expect(s.slice(0, DONUT_TOP).map((x) => x.source)).toEqual(["school connect", "whatsapp", "paid", "vedam_website", "direct", "email"]);
    expect(s[6]).toMatchObject({ kind: "other", leads: 19, members: 8, label: "Other (8)", color: OTHER_COLOR, source: null });
    expect(s[7]).toMatchObject({ kind: "none", leads: 1, label: NONE_LABEL, color: NONE_COLOR, source: null });
  });

  it("always adds up to the total (the Total Leads card)", () => {
    expect(sum(buildSlices(prod))).toBe(prod.total);
    expect(prod.total).toBe(673);
  });

  it("gives the named slices the palette colours in order", () => {
    expect(buildSlices(prod).slice(0, DONUT_TOP).map((x) => x.color)).toEqual([...SLICE_COLORS]);
  });

  it("works when most leads have no source (staging shape)", () => {
    const r = res([{ source: null, leads: 414 }, { source: "youtube", leads: 46 }, { source: "meta", leads: 18 }]);
    const s = buildSlices(r);
    expect(s.map((x) => x.key)).toEqual(["s:youtube", "s:meta", "none"]);
    expect(sum(s)).toBe(478);
    expect(s[2].pct).toBe(86.6);
  });

  it("adds sources beyond the 100 rows the database sends into Other", () => {
    const r = res([{ source: "a", leads: 10 }, { source: "b", leads: 5 }], { sources: 7, leads: 9 });
    const s = buildSlices(r, 1);
    expect(s.map((x) => x.key)).toEqual(["s:a", "other"]);
    expect(s[1]).toMatchObject({ leads: 14, members: 8 });
    expect(sum(s)).toBe(r.total);
  });

  it("has no Other when everything fits, and no No source when there is none", () => {
    const s = buildSlices(res([{ source: "a", leads: 2 }, { source: "b", leads: 1 }]));
    expect(s.map((x) => x.kind)).toEqual(["source", "source"]);
  });

  it("is empty for a window without leads", () => {
    expect(buildSlices(res([]))).toEqual([]);
  });

  it("ignores broken rows (0, negative or not a number)", () => {
    const r = res([{ source: "a", leads: 3 }]);
    r.sources.push({ source: "b", leads: 0 }, { source: "c", leads: -2 }, { source: "d", leads: Number.NaN });
    expect(buildSlices(r).map((x) => x.key)).toEqual(["s:a"]);
  });

  it("handles a top of 0 (everything named goes to Other)", () => {
    const s = buildSlices(res([{ source: "a", leads: 2 }, { source: null, leads: 1 }]), 0);
    expect(s.map((x) => x.kind)).toEqual(["other", "none"]);
  });

  it("does not change its input", () => {
    const r = res([{ source: "a", leads: 2 }, { source: "b", leads: 1 }]);
    const copy = JSON.parse(JSON.stringify(r));
    buildSlices(r);
    buildRanking(r);
    expect(r).toEqual(copy);
  });
});

describe("buildRanking", () => {
  it("lists every named source, then the rest, then No source; also adds up to the total", () => {
    const r = res([{ source: "a", leads: 5 }, { source: "b", leads: 3 }, { source: "c", leads: 1 }, { source: null, leads: 4 }], { sources: 2, leads: 2 });
    const rows = buildRanking(r, 2);
    expect(rows.map((x) => x.key)).toEqual(["s:a", "s:b", "s:c", "rest", "none"]);
    expect(rows[2].color).toBe(OTHER_COLOR); // c is inside "Other" in the donut
    expect(rows[3]).toMatchObject({ label: "2 more sources", kind: "other", leads: 2 });
    expect(sum(rows)).toBe(r.total);
  });
  it("says 1 more source (singular)", () => {
    expect(buildRanking(res([{ source: "a", leads: 1 }], { sources: 1, leads: 1 }))[1].label).toBe("1 more source");
  });
});

describe("list filter column", () => {
  it("is a column the Total Leads list really has", () => {
    expect(columnsFor("leads").map((c) => c.key)).toContain(SOURCE_FILTER_COL);
  });
});
