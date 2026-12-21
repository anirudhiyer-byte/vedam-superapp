import { describe, expect, it } from "vitest";
import { canViewVedantu, isVedantuViewer } from "./is-vedantu-viewer";

type Fn = "is_admin" | "is_vedantu_viewer";
type Answer = { data: unknown; error: unknown };
const client = (answers: Partial<Record<Fn, Answer[]>>) => {
  const seen: Record<string, number> = {};
  const calls: string[] = [];
  return {
    calls,
    rpc: (fn: Fn) => {
      calls.push(fn);
      const list = answers[fn] ?? [{ data: false, error: null }];
      const i = seen[fn] ?? 0;
      seen[fn] = i + 1;
      return Promise.resolve(list[Math.min(i, list.length - 1)]);
    },
  };
};

describe("isVedantuViewer: the vedantu_viewer role = is_vedantu_viewer() (0264)", () => {
  it("true only when the database says true", async () => {
    expect(await isVedantuViewer(client({ is_vedantu_viewer: [{ data: true, error: null }] }))).toBe(true);
    expect(await isVedantuViewer(client({ is_vedantu_viewer: [{ data: "true", error: null }] }))).toBe(false);
    expect(await isVedantuViewer(client({ is_vedantu_viewer: [{ data: 1, error: null }] }))).toBe(false);
    expect(await isVedantuViewer(client({ is_vedantu_viewer: [{ data: null, error: null }] }))).toBe(false);
  });

  it("a plain 'no' is not retried", async () => {
    const c = client({ is_vedantu_viewer: [{ data: false, error: null }, { data: true, error: null }] });
    expect(await isVedantuViewer(c)).toBe(false);
    expect(c.calls).toEqual(["is_vedantu_viewer"]);
  });

  it("retries once after an error, then gives up", async () => {
    const ok = client({ is_vedantu_viewer: [{ data: null, error: { message: "network" } }, { data: true, error: null }] });
    expect(await isVedantuViewer(ok)).toBe(true);
    const bad = client({ is_vedantu_viewer: [{ data: null, error: { message: "x" } }, { data: null, error: { message: "x" } }, { data: true, error: null }] });
    expect(await isVedantuViewer(bad)).toBe(false);
    expect(bad.calls).toHaveLength(2);
  });
});

describe("canViewVedantu: Vedantu viewer or admin", () => {
  it("a Vedantu viewer gets in without asking is_admin", async () => {
    const c = client({ is_vedantu_viewer: [{ data: true, error: null }] });
    expect(await canViewVedantu(c)).toBe(true);
    expect(c.calls).toEqual(["is_vedantu_viewer"]);
  });

  it("an admin gets in (to see what Vedantu sees)", async () => {
    const c = client({ is_vedantu_viewer: [{ data: false, error: null }], is_admin: [{ data: true, error: null }] });
    expect(await canViewVedantu(c)).toBe(true);
    expect(c.calls).toEqual(["is_vedantu_viewer", "is_admin"]);
  });

  it("anyone else is refused, also when the checks fail", async () => {
    expect(await canViewVedantu(client({}))).toBe(false);
    expect(await canViewVedantu(client({
      is_vedantu_viewer: [{ data: null, error: { message: "x" } }], is_admin: [{ data: null, error: { message: "x" } }],
    }))).toBe(false);
  });
});
