import { describe, expect, it } from "vitest";
import {
  couponOf, EDITABLE_STD, filterRows, kpis, mapRecords, NO_FILTERS, parseCsv, scError, serialsOf, sortRows, toCsv, valueOf,
  type ScColumn, type ScRow,
} from "./schoolconnect";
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

describe("Coupon (0222)", () => {
  const col = (key: string, label: string, type: ScColumn["type"], standard = true): ScColumn =>
    ({ key, label, type, required: false, standard, hidden: false });
  const cols: ScColumn[] = [
    col("channel", "Channel", "text"), col("utm_link", "UTM Link", "url"), col("coupon_code", "Coupon Code", "text"),
    col("apps_coupon", "Applications (Coupon)", "computed"), col("enr_coupon", "Enrollments (Coupon)", "computed"),
  ];

  it("reads the coupon and its two counts; missing counts are 0, a missing coupon is empty", () => {
    const r = row({ coupon_code: "SCHOOL50", apps_coupon: 4, enr_coupon: 1 });
    expect(valueOf(r, "coupon_code")).toBe("SCHOOL50");
    expect(valueOf(r, "apps_coupon")).toBe(4);
    expect(valueOf(r, "enr_coupon")).toBe(1);
    const old = row({});
    expect(valueOf(old, "coupon_code")).toBeNull();
    expect(valueOf(old, "apps_coupon")).toBe(0);
    expect(valueOf(row({ enr_coupon: "x" as unknown as number }), "enr_coupon")).toBe(0);
  });

  it("is typed on the row (saved with the standard fields, not in extra)", () => {
    expect(EDITABLE_STD).toContain("coupon_code");
    const parsed = parseCsv("UTM Link,Coupon\r\nhttps://x.invalid/?a,  SCH10 \r\n", cols);
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    expect(parsed.data.guess).toEqual(["utm_link", "coupon_code"]);
    expect(mapRecords(parsed.data, parsed.data.guess, cols)).toEqual([{ utm_link: "https://x.invalid/?a", coupon_code: "SCH10" }]);
  });

  it("finds a header named like the column label, and never maps a computed count", () => {
    const parsed = parseCsv("UTM Link,Coupon Code,Applications (Coupon)\r\nhttps://x.invalid/?a,A1,7\r\n", cols);
    expect(parsed.ok && parsed.data.guess).toEqual(["utm_link", "coupon_code", ""]);
  });

  it("is part of the search, case-insensitive, with commas for several terms", () => {
    const rows = [
      row({ id: "1", coupon_code: "SCHOOL50", channel: "DPS" }),
      row({ id: "2", coupon_code: null, channel: "KV" }),
      row({ id: "3", coupon_code: "ELITE10", channel: "Ryan" }),
    ];
    expect(filterRows(rows, { ...NO_FILTERS, q: "school50" }).map((r) => r.id)).toEqual(["1"]);
    expect(filterRows(rows, { ...NO_FILTERS, q: "elite, school" }).map((r) => r.id)).toEqual(["1", "3"]);
    expect(filterRows(rows, { ...NO_FILTERS, q: "nomatch" })).toEqual([]);
  });

  it("is exported with the two counts", () => {
    const rows = [row({ id: "1", channel: "DPS", utm_link: "https://x.invalid/?a", coupon_code: "SCH10", apps_coupon: 3, enr_coupon: 2 })];
    const csv = toCsv(rows, cols, serialsOf(rows)).split("\r\n");
    expect(csv[0]).toBe("Channel,UTM Link,Coupon Code,Applications (Coupon),Enrollments (Coupon)");
    expect(csv[1]).toBe("DPS,https://x.invalid/?a,SCH10,3,2");
  });

  it("names the field in a database error", () => {
    expect(scError("BAD_VALUE: coupon_code")).toBe("Coupon Code has a value that is not allowed.");
  });
});

describe("BDM coupon (0224)", () => {
  const col = (key: string, label: string, type: ScColumn["type"]): ScColumn =>
    ({ key, label, type, required: false, standard: true, hidden: false });

  it("shows the typed coupon first, else the BDM's codes, else nothing", () => {
    expect(couponOf(row({ coupon_code: "TYPED10", coupon_auto: "SRBDM500, SRBDM750" }))).toBe("TYPED10");
    expect(couponOf(row({ coupon_code: "  ", coupon_auto: "SRBDM500, SRBDM750" }))).toBe("SRBDM500, SRBDM750");
    expect(couponOf(row({ coupon_code: null, coupon_auto: " " }))).toBeNull();
    expect(couponOf(row({}))).toBeNull();
  });

  it("search finds a row by its BDM code", () => {
    const rows = [row({ id: "a", coupon_auto: "SRBDM500, SRBDM750" }), row({ id: "b", coupon_auto: "YKBDM750" })];
    expect(filterRows(rows, { ...NO_FILTERS, q: "srbdm750" }).map((r) => r.id)).toEqual(["a"]);
    expect(filterRows(rows, { ...NO_FILTERS, q: "ykbdm" }).map((r) => r.id)).toEqual(["b"]);
  });

  it("sorting by Coupon Code uses the shown coupon; rows with none go last", () => {
    const rows = [row({ id: "n" }), row({ id: "y", coupon_auto: "YKBDM750" }), row({ id: "s", coupon_auto: "SRBDM500, SRBDM750" })];
    expect(sortRows(rows, { key: "coupon_code", dir: "asc" }, new Map()).map((r) => r.id)).toEqual(["s", "y", "n"]);
  });

  it("the BDM code is never saved as a typed coupon: the value, the CSV and the editable fields keep the typed one only", () => {
    const r = row({ coupon_auto: "SRBDM500, SRBDM750", apps_coupon: 1 });
    expect(valueOf(r, "coupon_code")).toBeNull();
    expect(valueOf(r, "apps_coupon")).toBe(1);
    const csv = toCsv([r], [col("utm_link", "UTM Link", "url"), col("coupon_code", "Coupon Code", "text")], new Map());
    expect(csv).not.toContain("SRBDM");
    expect(EDITABLE_STD).not.toContain("coupon_auto");
  });
});
