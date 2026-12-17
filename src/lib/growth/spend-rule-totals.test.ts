import { describe, expect, it } from "vitest";
import { groupTotals, inflCards, totals, type PerfRow, type PostRow } from "./marketing";
import { perfKpis } from "./vedantu-perf";
import type { VdRow } from "./vedantu";

// totals() / inflCards() / perfKpis() follow the spend rule (docs/metrics/spend-rules.md S2, S3) with a fixed "today".
const T = "2026-12-17", Y = "2026-12-16", TM = "2026-12-18";

const perf = (o: Partial<PerfRow>): PerfRow => ({
  id: "r", utm_key: null, campaign_id: null, campaign: null, cost: 0, platform: "Meta", live_date: Y, label: "x",
  influencer_id: null, influencer: null, views: null, status: "Enabled", live_link: null, utm_link: null, leads: 0, payments: 0, enrollments: 0, ...o,
});
const post = (o: Partial<PerfRow>): PerfRow => perf({ influencer_id: "i1", influencer: "ZZ", platform: "Instagram Reel", status: "Live", ...o });

describe("totals(): Ads / Influencer Performance spend", () => {
  const rows = [
    post({ id: "live-y", cost: 1000, leads: 10, payments: 2, enrollments: 1, views: 500 }),
    post({ id: "live-t", live_date: T, cost: 200, leads: 1 }),
    post({ id: "planned-y", status: "Planned", cost: 72000, leads: 4, payments: 1, views: 100 }),
    post({ id: "live-tomorrow", live_date: TM, cost: 5000, leads: 3 }),
    post({ id: "no-date", live_date: null, cost: 900, leads: 2 }),
  ];
  it("only Live posts dated on or before today add spend", () => expect(totals(rows, T).spend).toBe(1200));
  it("leads, payments, enrolments and views still count for every row", () =>
    expect(totals(rows, T)).toMatchObject({ leads: 20, payments: 3, enrollments: 1, views: 600 }));
  it("CPL / CPP are worked out from the counted spend", () => expect(totals(rows, T)).toMatchObject({ cpl: 60, cpp: 400 }));

  const ads = [
    perf({ id: "a-y", cost: 100, status: "Paused", leads: 5 }),
    perf({ id: "a-t", live_date: T, cost: 50, status: "Enabled" }),
    perf({ id: "a-tomorrow", live_date: TM, cost: 7000, leads: 1 }),
    perf({ id: "a-nodate", live_date: null, cost: 300, leads: 1 }),
  ];
  it("ads: any status counts, but not a future or undated row", () => expect(totals(ads, T)).toMatchObject({ spend: 150, leads: 7 }));
  it("groupTotals (By campaign / By platform) uses the same rule for each group", () => {
    // groupTotals takes no "today": it uses the real today, so these rows are dated well before any real today
    const old = [
      post({ id: "old", live_date: "2020-01-01", cost: 10, platform: "Instagram Reel" }),
      post({ id: "oldp", live_date: "2020-01-01", status: "Planned", cost: 99, platform: "Instagram Reel", leads: 2 }),
      perf({ id: "olda", live_date: "2020-01-01", cost: 5, platform: "Meta" }),
    ];
    const g = groupTotals(old, (r) => r.platform);
    expect(g.map((x) => [x.key, x.m.spend, x.m.leads])).toEqual([["Instagram Reel", 10, 2], ["Meta", 5, 0]]);
  });
});

describe("inflCards(): Influencer Listing 'Total spend'", () => {
  const p = (o: Partial<PostRow>) => ({ influencer_id: "i1", live_status: "Live", live_date: Y, cost: 0, actual_views: null, ...o }) as PostRow;
  it("only Live posts dated on or before today; posts and views are unchanged", () => {
    const c = inflCards([
      p({ cost: 25000, actual_views: 17200 }),
      p({ live_status: "Planned", cost: 72000, actual_views: 3 }),
      p({ live_date: TM, cost: 5000 }),
      p({ live_date: null, cost: 900 }),
      p({ influencer_id: "i2", live_date: T, cost: 100, actual_views: 5 }),
    ], T);
    expect(c).toEqual({ postsLive: 4, channels: 2, spend: 25100, views: 17208 });
  });
});

describe("perfKpis(): Vedantu Performance 'Total spend'", () => {
  const vd = (o: Partial<VdRow> & { id: string }): VdRow => ({
    channel: "Chan A", live_link: `https://youtu.be/${o.id}`, utm_link: `https://x.test/${o.id}?utm_source=yt`, live_date: Y,
    campaign_id: "c1", campaign: "VSAT-10", expected_views: null, actual_views: 0, video_spend: 0, cpa: 0, notes: null, extra: {},
    created_at: "", updated_at: "", deleted_at: null, utm_key: null,
    leads: 0, payments: 0, enrollments: 0, leads_all: 0, payments_all: 0, enrollments_all: 0, ...o,
  });
  const rows = [
    vd({ id: "y", video_spend: 2000, cpa: 50, payments_all: 2, leads_all: 10, actual_views: 100 }),  // 2100
    vd({ id: "t", live_date: T, video_spend: 300 }),                                                  // 300
    vd({ id: "tomorrow", live_date: TM, video_spend: 9000, cpa: 10, payments_all: 5, leads_all: 4 }), // 0, counts stay
    vd({ id: "nodate", live_date: "" as unknown as string, video_spend: 700, leads_all: 6 }),          // 0
  ];
  it("Video Spend + CPA × Payments (all time) only for rows dated on or before today (same as 0225 + 0256)", () =>
    expect(perfKpis(rows, T).totalSpend).toBe(2400));
  it("views, leads and payments are unchanged; CPL / CPP use the counted spend", () =>
    expect(perfKpis(rows, T)).toMatchObject({ totalViews: 100, leadsAll: 20, payAll: 7, uniqueVideos: 4, cpl: 120, cpp: 2400 / 7 }));
});
