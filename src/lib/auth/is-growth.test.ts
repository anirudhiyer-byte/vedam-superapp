import { describe, expect, it } from "vitest";
import { hasGrowthAccess, isGrowthUser } from "./is-growth";

type Answer = { data: unknown; error: unknown };
const client = (answers: Partial<Record<"is_admin" | "is_growth", Answer[]>>) => {
  const seen: Record<string, number> = {};
  const calls: string[] = [];
  return {
    calls,
    rpc: (fn: "is_admin" | "is_growth") => {
      calls.push(fn);
      const list = answers[fn] ?? [{ data: false, error: null }];
      const i = seen[fn] ?? 0;
      seen[fn] = i + 1;
      return Promise.resolve(list[Math.min(i, list.length - 1)]);
    },
  };
};

describe("isGrowthUser: the growth role = is_growth() (0237)", () => {
  it("true only when the database says true", async () => {
    expect(await isGrowthUser(client({ is_growth: [{ data: true, error: null }] }))).toBe(true);
    expect(await isGrowthUser(client({ is_growth: [{ data: "true", error: null }] }))).toBe(false);
    expect(await isGrowthUser(client({ is_growth: [{ data: 1, error: null }] }))).toBe(false);
    expect(await isGrowthUser(client({ is_growth: [{ data: null, error: null }] }))).toBe(false);
  });

  it("a plain 'no' is not retried", async () => {
    const c = client({ is_growth: [{ data: false, error: null }, { data: true, error: null }] });
    expect(await isGrowthUser(c)).toBe(false);
    expect(c.calls).toEqual(["is_growth"]);
  });

  it("retries once after an error, then gives up", async () => {
    const ok = client({ is_growth: [{ data: null, error: { message: "network" } }, { data: true, error: null }] });
    expect(await isGrowthUser(ok)).toBe(true);
    const bad = client({ is_growth: [{ data: null, error: { message: "x" } }, { data: null, error: { message: "x" } }, { data: true, error: null }] });
    expect(await isGrowthUser(bad)).toBe(false);
    expect(bad.calls).toHaveLength(2);
  });
});

describe("hasGrowthAccess: admin or growth", () => {
  it("an admin gets in without asking is_growth", async () => {
    const c = client({ is_admin: [{ data: true, error: null }] });
    expect(await hasGrowthAccess(c)).toBe(true);
    expect(c.calls).toEqual(["is_admin"]);
  });

  it("a growth member who is not an admin gets in", async () => {
    const c = client({ is_admin: [{ data: false, error: null }], is_growth: [{ data: true, error: null }] });
    expect(await hasGrowthAccess(c)).toBe(true);
    expect(c.calls).toEqual(["is_admin", "is_growth"]);
  });

  it("anyone else is refused", async () => {
    expect(await hasGrowthAccess(client({}))).toBe(false);
    expect(await hasGrowthAccess(client({ is_admin: [{ data: null, error: { message: "x" } }], is_growth: [{ data: null, error: { message: "x" } }] }))).toBe(false);
  });
});
