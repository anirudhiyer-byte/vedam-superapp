import { describe, expect, it } from "vitest";
import { isCommsManager } from "./is-comms-manager";

type Answer = { data: unknown; error: unknown };
const client = (answers: Answer[]) => {
  const calls: string[] = [];
  let i = 0;
  return {
    calls,
    rpc: (fn: "is_comms_manager") => {
      calls.push(fn);
      const a = answers[Math.min(i, answers.length - 1)] ?? { data: false, error: null };
      i += 1;
      return Promise.resolve(a);
    },
  };
};

describe("isCommsManager: the comms_manager role = is_comms_manager() (0279)", () => {
  it("true only when the database says true", async () => {
    expect(await isCommsManager(client([{ data: true, error: null }]))).toBe(true);
    expect(await isCommsManager(client([{ data: "true", error: null }]))).toBe(false);
    expect(await isCommsManager(client([{ data: 1, error: null }]))).toBe(false);
    expect(await isCommsManager(client([{ data: null, error: null }]))).toBe(false);
    expect(await isCommsManager(client([{ data: { ok: true }, error: null }]))).toBe(false);
  });

  it("a plain 'no' is not retried", async () => {
    const c = client([{ data: false, error: null }, { data: true, error: null }]);
    expect(await isCommsManager(c)).toBe(false);
    expect(c.calls).toEqual(["is_comms_manager"]);
  });

  it("retries once after an error, then gives up", async () => {
    const ok = client([{ data: null, error: { message: "network" } }, { data: true, error: null }]);
    expect(await isCommsManager(ok)).toBe(true);
    const bad = client([{ data: null, error: { message: "x" } }, { data: null, error: { message: "x" } }, { data: true, error: null }]);
    expect(await isCommsManager(bad)).toBe(false);
    expect(bad.calls).toHaveLength(2);
  });
});
