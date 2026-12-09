import { describe, expect, it } from "vitest";
import { kpis, type ScRow } from "./schoolconnect";
import { perfKpis } from "./schoolconnect-perf";

const row = (p: Partial<ScRow>): ScRow => ({
  id: "r", channel: "School Connect", live_link: null, utm_link: "https://x.invalid/?utm_source=a", live_date: "2026-11-20",
  campaign_id: null, campaign: null, notes: null, extra: {}, created_at: "", updated_at: "", deleted_at: null, utm_key: null,
  signups: 0, leads: 0, applications: 0, payments: 0, enrollments: 0,
  signups_all: 0, leads_all: 0, applications_all: 0, payments_all: 0, enrollments_all: 0, ...p,
});

describe("Listing kpis", () => {
  it("adds up every row when every UTM is different", () => {
    const k = kpis([
      row({ id: "1", utm_key: "school connect/a/x", utm_link: "https://x.invalid/?a", signups_all: 5, leads_all: 4, applications_all: 2, payments_all: 1, enrollments_all: 1 }),
      row({ id: "2", utm_key: "school connect/b/x", utm_link: "https://x.invalid/?b", signups_all: 3, leads_all: 3, applications_all: 1, payments_all: 2 }),
    ]);
    expect(k).toEqual({ touchpoints: 2, signups: 8, leads: 7, applications: 3, payments: 3, enrollments: 1 });
  });

  it("counts a UTM once when it has a row in two VSATs (the same people are on both rows)", () => {
    const k = kpis([
      row({ id: "1", utm_key: "school connect/a/x", utm_link: "https://x.invalid/?a", campaign_id: "v1", signups_all: 1, leads_all: 1, payments_all: 1 }),
      row({ id: "2", utm_key: "school connect/a/x", utm_link: "https://x.invalid/?a", campaign_id: "v2", signups_all: 1, leads_all: 1, payments_all: 1 }),
    ]);
    expect(k).toEqual({ touchpoints: 1, signups: 1, leads: 1, applications: 0, payments: 1, enrollments: 0 });
  });

  it("counts rows without a UTM key on their own", () => {
    const k = kpis([
      row({ id: "1", utm_key: null, utm_link: "https://x.invalid/?a", signups_all: 4 }),
      row({ id: "2", utm_key: null, utm_link: "https://x.invalid/?b", signups_all: 6 }),
    ]);
    expect(k.signups).toBe(10);
    expect(k.touchpoints).toBe(2);
  });

  it("gives zeros for no rows and treats missing or bad numbers as 0", () => {
    expect(kpis([])).toEqual({ touchpoints: 0, signups: 0, leads: 0, applications: 0, payments: 0, enrollments: 0 });
    const bad = row({ id: "1", utm_key: "school connect/a/x", signups_all: null as unknown as number, payments_all: "x" as unknown as number, leads_all: 2 });
    expect(kpis([bad])).toMatchObject({ signups: 0, payments: 0, leads: 2 });
  });

  it("shows the same All Time totals and touchpoints as the Performance cards for the same rows", () => {
    const rows = [
      row({ id: "1", utm_key: "school connect/a/x", utm_link: "https://x.invalid/?a", campaign_id: "v1", signups_all: 5, leads_all: 4, applications_all: 2, payments_all: 2, enrollments_all: 1 }),
      row({ id: "2", utm_key: "school connect/a/x", utm_link: "https://x.invalid/?a", campaign_id: "v2", signups_all: 5, leads_all: 4, applications_all: 2, payments_all: 2, enrollments_all: 1 }),
      row({ id: "3", utm_key: "school connect/b/y", utm_link: "https://x.invalid/?b", signups_all: 3, leads_all: 2, payments_all: 1 }),
      row({ id: "4", utm_key: null, utm_link: "https://x.invalid/?c", signups_all: 2, leads_all: 1 }),
    ];
    const l = kpis(rows);
    const p = perfKpis(rows);
    expect(l).toEqual({
      touchpoints: p.touchpoints, signups: p.signupsAll, leads: p.leadsAll,
      applications: p.appsAll, payments: p.payAll, enrollments: p.enrollments,
    });
  });
});
