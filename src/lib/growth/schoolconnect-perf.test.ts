import { describe, expect, it } from "vitest";
import { perfKpis } from "./schoolconnect-perf";
import type { ScRow } from "./schoolconnect";

const row = (p: Partial<ScRow>): ScRow => ({
  id: "r", channel: "School Connect", live_link: null, utm_link: "https://x.invalid/?utm_source=a", live_date: "2026-11-20",
  campaign_id: null, campaign: null, notes: null, extra: {}, created_at: "", updated_at: "", deleted_at: null, utm_key: null,
  signups: 0, leads: 0, applications: 0, payments: 0, enrollments: 0,
  signups_all: 0, leads_all: 0, applications_all: 0, payments_all: 0, enrollments_all: 0, ...p,
});

describe("perfKpis", () => {
  it("adds up In Window per row and All Time per row when every UTM is different", () => {
    const k = perfKpis([
      row({ id: "1", utm_key: "school connect/a/x", utm_link: "https://x.invalid/?a", signups: 3, leads: 2, signups_all: 5, leads_all: 3, payments_all: 1 }),
      row({ id: "2", utm_key: "school connect/b/x", utm_link: "https://x.invalid/?b", signups: 1, leads: 1, signups_all: 2, leads_all: 1, enrollments_all: 1 }),
    ]);
    expect(k).toMatchObject({ touchpoints: 2, signupsWin: 4, leadsWin: 3, signupsAll: 7, leadsAll: 4, payAll: 1, enrollments: 1 });
  });

  it("counts All Time once for the same UTM in two VSATs; In Window still adds up", () => {
    const k = perfKpis([
      row({ id: "1", utm_key: "school connect/a/x", campaign_id: "v1", signups: 3, leads: 2, payments: 1,
        signups_all: 5, leads_all: 3, applications_all: 2, payments_all: 2, enrollments_all: 1 }),
      row({ id: "2", utm_key: "school connect/a/x", campaign_id: "v2", signups: 2, leads: 1, payments: 1,
        signups_all: 5, leads_all: 3, applications_all: 2, payments_all: 2, enrollments_all: 1 }),
    ]);
    expect(k).toMatchObject({ signupsWin: 5, leadsWin: 3, payWin: 2, signupsAll: 5, leadsAll: 3, appsAll: 2, payAll: 2, enrollments: 1 });
  });

  it("treats rows without a UTM key as separate (nothing is merged by mistake)", () => {
    const k = perfKpis([
      row({ id: "1", utm_key: null, signups_all: 4 }),
      row({ id: "2", utm_key: null, signups_all: 6 }),
    ]);
    expect(k.signupsAll).toBe(10);
  });

  it("works out the rates on the all-time totals, counted once per UTM", () => {
    const k = perfKpis([
      row({ id: "1", utm_key: "k", signups_all: 10, leads_all: 5, payments_all: 1 }),
      row({ id: "2", utm_key: "k", signups_all: 10, leads_all: 5, payments_all: 1 }),
    ]);
    expect(k.s2l).toBe(50);
    expect(k.l2p).toBe(20);
  });

  it("is all zero for no rows, and ignores missing numbers", () => {
    expect(perfKpis([])).toMatchObject({ touchpoints: 0, signupsWin: 0, signupsAll: 0, s2l: 0, l2p: 0 });
    const bad = row({ id: "1", utm_key: "k" }) as unknown as Record<string, unknown>;
    bad.signups_all = null;
    bad.signups = Number.NaN;
    expect(perfKpis([bad as unknown as ScRow])).toMatchObject({ signupsAll: 0, signupsWin: 0 });
  });
});
