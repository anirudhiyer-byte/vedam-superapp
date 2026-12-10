import { describe, expect, it } from "vitest";
import { MODE_BUCKETS, barWidths, parseModes, proofNote, sharePct } from "./season-modes";

const row = (bucket: string, mode: string, leads = 0, paid = 0, enrolled = 0) => ({ mode, bucket, leads, paid, enrolled });
const answer = () => ({
  buckets: [
    row("influencer", "online", 2, 0, 0),
    row("paid_ads", "online", 97, 20, 0),
    row("other_products", "online", 5, 1, 0),
    row("organic", "online", 250, 26, 1),
    row("school_connect", "offline", 550, 103, 2),
    row("education_fair", "offline", 4, 1, 0),
    row("consultant", "offline", 3, 0, 0),
    row("other_offline", "offline", 1, 0, 0),
  ],
  proof: { leads: 12, paid: 12, enrolled: 1 },
  from: "2026-07-01", to: "2026-12-11", locked: false, campaign: null,
});

describe("parseModes (the answer of growth_season_modes)", () => {
  it("reads the eight buckets in the chart's order with their labels", () => {
    const m = parseModes(answer());
    expect(m).not.toBeNull();
    expect(m!.buckets.map((b) => b.key)).toEqual(MODE_BUCKETS.map((b) => b.key));
    expect(m!.buckets[1]).toMatchObject({ key: "paid_ads", mode: "online", label: "Paid Ads", leads: 97, paid: 20, enrolled: 0 });
    expect(m!.buckets[4]).toMatchObject({ key: "school_connect", mode: "offline", label: "School Connect", leads: 550, paid: 103, enrolled: 2 });
  });

  it("adds up Online, Offline and both for every stage", () => {
    const m = parseModes(answer())!;
    expect(m.totals.online).toEqual({ leads: 354, paid: 47, enrolled: 1 });
    expect(m.totals.offline).toEqual({ leads: 558, paid: 104, enrolled: 2 });
    expect(m.totals.all).toEqual({ leads: 912, paid: 151, enrolled: 3 });
    expect(m.proof).toEqual({ leads: 12, paid: 12, enrolled: 1 });
  });

  it("does not depend on the order the database sends the buckets in", () => {
    const a = answer();
    a.buckets.reverse();
    expect(parseModes(a)).toEqual(parseModes(answer()));
  });

  it("accepts an empty window (all zeros)", () => {
    const a = { buckets: MODE_BUCKETS.map((b) => row(b.key, b.mode)), proof: { leads: 0, paid: 0, enrolled: 0 } };
    const m = parseModes(a)!;
    expect(m.totals.all).toEqual({ leads: 0, paid: 0, enrolled: 0 });
  });

  it("refuses an answer that is not an object", () => {
    for (const bad of [null, undefined, "x", 5, [], true]) expect(parseModes(bad)).toBeNull();
  });

  it("refuses a missing, extra or repeated bucket", () => {
    const missing = answer(); missing.buckets.pop();
    expect(parseModes(missing)).toBeNull();
    const extra = answer(); extra.buckets.push(row("mystery", "online", 1));
    expect(parseModes(extra)).toBeNull();
    const twice = answer(); twice.buckets[7] = row("organic", "online", 1);
    expect(parseModes(twice)).toBeNull();
    const renamed = answer(); renamed.buckets[0] = row("influencers", "online", 2);
    expect(parseModes(renamed)).toBeNull();
  });

  it("refuses a bucket on the wrong side", () => {
    const a = answer(); a.buckets[4] = row("school_connect", "online", 550, 103, 2);
    expect(parseModes(a)).toBeNull();
  });

  it("refuses counts that are not whole numbers of 0 or more", () => {
    for (const bad of [-1, 1.5, NaN, Infinity, "7", null, undefined]) {
      const a = answer() as unknown as { buckets: Record<string, unknown>[] };
      a.buckets[3].paid = bad;
      expect(parseModes(a)).toBeNull();
    }
  });

  it("refuses a missing or bad proof, and more proof students than Offline students", () => {
    const none = answer() as Record<string, unknown>; delete none.proof;
    expect(parseModes(none)).toBeNull();
    const bad = answer() as unknown as { proof: Record<string, unknown> }; bad.proof.paid = -2;
    expect(parseModes(bad)).toBeNull();
    const tooMany = answer(); tooMany.proof.enrolled = 3;
    expect(parseModes(tooMany)).toBeNull();
  });
});

describe("sharePct", () => {
  it("is the part's share of the whole", () => {
    expect(sharePct(104, 151)).toBeCloseTo(68.874, 2);
    expect(sharePct(0, 151)).toBe(0);
    expect(sharePct(151, 151)).toBe(100);
  });
  it("is null when the whole is 0 or the numbers make no sense", () => {
    expect(sharePct(0, 0)).toBeNull();
    expect(sharePct(5, 4)).toBeNull();
    expect(sharePct(-1, 4)).toBeNull();
    expect(sharePct(1.5, 4)).toBeNull();
    expect(sharePct(NaN, 4)).toBeNull();
  });
});

describe("barWidths (the Online and Offline parts of a stage's bar)", () => {
  it("splits 100% by the two counts", () => {
    expect(barWidths(25, 75)).toEqual({ online: 25, offline: 75 });
    expect(barWidths(47, 104)!.online + barWidths(47, 104)!.offline).toBeCloseTo(100, 6);
  });
  it("keeps a small side visible and still adds up to 100", () => {
    expect(barWidths(1, 999)).toEqual({ online: 4, offline: 96 });
    expect(barWidths(999, 1)).toEqual({ online: 96, offline: 4 });
  });
  it("gives a side with nobody no width", () => {
    expect(barWidths(0, 7)).toEqual({ online: 0, offline: 100 });
    expect(barWidths(7, 0)).toEqual({ online: 100, offline: 0 });
  });
  it("is null when the stage has no students or a count is bad", () => {
    expect(barWidths(0, 0)).toBeNull();
    expect(barWidths(-1, 5)).toBeNull();
    expect(barWidths(2.5, 5)).toBeNull();
  });
});

describe("proofNote", () => {
  it("is null when nobody was counted by coupon or Elevate payment", () => {
    expect(proofNote({ leads: 0, paid: 0, enrolled: 0 })).toBeNull();
  });
  it("names the three counts", () => {
    expect(proofNote({ leads: 1200, paid: 12, enrolled: 1 })).toBe(
      "Offline includes 1,200 leads, 12 paid and 1 enrolments counted by a BDM coupon or an Elevate payment (their UTM source is not an offline one).");
  });
});
