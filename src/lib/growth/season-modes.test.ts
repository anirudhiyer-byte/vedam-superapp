import { describe, expect, it } from "vitest";
// Updated for 0254 (owner approved, 17 Dec 2026): nine buckets, vedantu (Online) after paid_ads. The fixture gives it 0,
// so every total below is unchanged; the old indexes moved by one after paid_ads.
import { MODE_BUCKETS, barWidths, parseModeSpend, parseModes, proofNote, sharePct, sideWidths } from "./season-modes";

const row = (bucket: string, mode: string, leads = 0, paid = 0, enrolled = 0) => ({ mode, bucket, leads, paid, enrolled });
const answer = () => ({
  buckets: [
    row("influencer", "online", 2, 0, 0),
    row("paid_ads", "online", 97, 20, 0),
    row("vedantu", "online", 0, 0, 0),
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
  it("reads the nine buckets in the chart's order with their labels", () => {
    const m = parseModes(answer());
    expect(m).not.toBeNull();
    expect(m!.buckets.map((b) => b.key)).toEqual(MODE_BUCKETS.map((b) => b.key));
    expect(m!.buckets[1]).toMatchObject({ key: "paid_ads", mode: "online", label: "Paid Ads", leads: 97, paid: 20, enrolled: 0 });
    expect(m!.buckets[5]).toMatchObject({ key: "school_connect", mode: "offline", label: "School Connect", leads: 550, paid: 103, enrolled: 2 });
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
    const twice = answer(); twice.buckets[8] = row("organic", "online", 1);
    expect(parseModes(twice)).toBeNull();
    const renamed = answer(); renamed.buckets[0] = row("influencers", "online", 2);
    expect(parseModes(renamed)).toBeNull();
  });

  it("refuses a bucket on the wrong side", () => {
    const a = answer(); a.buckets[5] = row("school_connect", "online", 550, 103, 2);
    expect(parseModes(a)).toBeNull();
  });

  it("refuses counts that are not whole numbers of 0 or more", () => {
    for (const bad of [-1, 1.5, NaN, Infinity, "7", null, undefined]) {
      const a = answer() as unknown as { buckets: Record<string, unknown>[] };
      a.buckets[4].paid = bad;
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

describe("0254: Vedantu bucket, Telegram inside Influencer", () => {
  it("lists vedantu as an Online bucket right after Paid Ads, and says Influencer includes Telegram", () => {
    expect(MODE_BUCKETS.map((b) => b.key)).toEqual(
      ["influencer", "paid_ads", "vedantu", "other_products", "organic", "school_connect", "education_fair", "consultant", "other_offline"]);
    expect(MODE_BUCKETS.find((b) => b.key === "vedantu")?.mode).toBe("online");
    expect(MODE_BUCKETS.find((b) => b.key === "influencer")?.hint).toMatch(/Telegram/);
  });
  it("counts the vedantu bucket into Online", () => {
    const a = answer(); a.buckets[2] = row("vedantu", "online", 30, 4, 1);
    const m = parseModes(a)!;
    expect(m.totals.online).toEqual({ leads: 384, paid: 51, enrolled: 2 });
    expect(m.totals.offline).toEqual({ leads: 558, paid: 104, enrolled: 2 });
  });
  it("refuses an answer of the old eight buckets (before 0254)", () => {
    const a = answer(); a.buckets.splice(2, 1);
    expect(parseModes(a)).toBeNull();
  });
});

describe("sideWidths (the two sides of a butterfly row)", () => {
  it("makes the larger side 100% and the other its share of it", () => {
    expect(sideWidths(420000, 60000)).toEqual({ online: 100, offline: (60000 / 420000) * 100 });
    expect(sideWidths(45, 103)).toEqual({ online: (45 / 103) * 100, offline: 100 });
    expect(sideWidths(7, 7)).toEqual({ online: 100, offline: 100 });
  });
  it("keeps a small side visible, gives 0 no width", () => {
    expect(sideWidths(1, 100000)).toEqual({ online: 2, offline: 100 });
    expect(sideWidths(0, 5)).toEqual({ online: 0, offline: 100 });
    expect(sideWidths(5, 0)).toEqual({ online: 100, offline: 0 });
  });
  it("works with paise", () => {
    expect(sideWidths(33.33, 66.66)?.offline).toBe(100);
  });
  it("is null when both sides are 0 or a number is bad", () => {
    expect(sideWidths(0, 0)).toBeNull();
    expect(sideWidths(-1, 5)).toBeNull();
    expect(sideWidths(NaN, 5)).toBeNull();
    expect(sideWidths(5, Infinity)).toBeNull();
  });
});

describe("parseModeSpend (the Online / Offline part of growth_season_spend, 0255)", () => {
  const spendAnswer = () => ({
    spend: 480000,
    by_channel: { ads: 210000, influencers: 120000, telegram: 40000, vedantu: 50000, consultants: 60000 },
    manual: { school_connect: 0, education_fair: 0 },
    by_mode: { online: 420000, offline: 60000 },
    from: "2026-12-03", to: "2026-12-22", locked: true, campaign: "VSAT 2",
  });

  it("reads the two totals and the channels inside each side, in order", () => {
    const s = parseModeSpend(spendAnswer())!;
    expect(s.online).toBe(420000);
    expect(s.offline).toBe(60000);
    expect(s.parts.online.map((p) => [p.key, p.amount])).toEqual([["ads", 210000], ["influencers", 120000], ["telegram", 40000], ["vedantu", 50000]]);
    expect(s.parts.offline.map((p) => [p.key, p.amount])).toEqual([["consultants", 60000], ["school_connect", 0], ["education_fair", 0]]);
    expect(s.parts.offline[1]).toMatchObject({ label: "School Connect", hint: "Filled by hand" });
  });

  it("counts the hand-filled School Connect / Education Fair spend into Offline", () => {
    const a = spendAnswer();
    a.manual = { school_connect: 37000, education_fair: 1100.5 };
    a.by_mode.offline = 98100.5; a.spend = 518100.5;
    const s = parseModeSpend(a)!;
    expect(s.offline).toBe(98100.5);
    expect(s.parts.offline.find((p) => p.key === "education_fair")?.amount).toBe(1100.5);
  });

  it("accepts amounts sent as text and sums that differ only by a float hair", () => {
    const a = spendAnswer() as unknown as Record<string, Record<string, unknown>>;
    a.by_channel.ads = "210000.00";
    expect(parseModeSpend(a)?.online).toBe(420000);
    const b = spendAnswer();
    b.by_channel = { ads: 0.1, influencers: 0.2, telegram: 0, vedantu: 0, consultants: 0 };
    b.by_mode = { online: 0.3, offline: 0 }; b.spend = 0.3;
    expect(parseModeSpend(b)?.online).toBe(0.3);
  });

  it("refuses an answer from before 0255 (no manual, no by_mode)", () => {
    const a = spendAnswer() as Record<string, unknown>;
    delete a.manual; delete a.by_mode;
    expect(parseModeSpend(a)).toBeNull();
  });

  it("refuses totals that do not equal their channels", () => {
    const a = spendAnswer(); a.by_mode.online = 999;
    expect(parseModeSpend(a)).toBeNull();
    const b = spendAnswer(); b.by_mode.offline = 1;
    expect(parseModeSpend(b)).toBeNull();
    const c = spendAnswer(); c.spend = 1;
    expect(parseModeSpend(c)).toBeNull();
  });

  it("refuses a side total that disagrees with its channels even when spend = online + offline", () => {
    const a = spendAnswer(); a.by_mode = { online: 999, offline: 60000 }; a.spend = 60999; // only Online is wrong
    expect(parseModeSpend(a)).toBeNull();
    const b = spendAnswer(); b.by_mode = { online: 420000, offline: 5 }; b.spend = 420005; // only Offline is wrong
    expect(parseModeSpend(b)).toBeNull();
  });

  it("refuses a missing or bad channel amount", () => {
    for (const bad of [undefined, null, -1, NaN, "abc", "", {}]) {
      const a = spendAnswer() as unknown as Record<string, Record<string, unknown>>;
      a.manual.school_connect = bad;
      expect(parseModeSpend(a)).toBeNull();
    }
    const b = spendAnswer() as unknown as Record<string, Record<string, unknown>>;
    delete b.by_channel.vedantu;
    expect(parseModeSpend(b)).toBeNull();
  });

  it("refuses an answer that is not an object", () => {
    for (const bad of [null, undefined, "x", 5, [], true]) expect(parseModeSpend(bad)).toBeNull();
  });
});
