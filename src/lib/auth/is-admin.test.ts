import { describe, expect, it } from "vitest";
import { isAdminUser } from "./is-admin";

const client = (answers: { data: unknown; error: unknown }[]) => {
  let i = 0;
  const calls: string[] = [];
  return {
    calls,
    rpc: (fn: "is_admin") => { calls.push(fn); const a = answers[Math.min(i++, answers.length - 1)]; return Promise.resolve(a); },
  };
};

describe("isAdminUser: one admin rule = is_admin() (H3)", () => {
  it("true only when the database says true", async () => {
    expect(await isAdminUser(client([{ data: true, error: null }]))).toBe(true);
    expect(await isAdminUser(client([{ data: "true", error: null }]))).toBe(false);
    expect(await isAdminUser(client([{ data: 1, error: null }]))).toBe(false);
  });

  it("a plain 'no' is not retried (no extra call for every student page)", async () => {
    const c = client([{ data: false, error: null }, { data: true, error: null }]);
    expect(await isAdminUser(c)).toBe(false);
    expect(c.calls).toHaveLength(1);
  });

  it("retries once after an error", async () => {
    const c = client([{ data: null, error: { message: "network" } }, { data: true, error: null }]);
    expect(await isAdminUser(c)).toBe(true);
    expect(c.calls).toHaveLength(2);
  });

  it("middleware mode retries once after a 'no' (cold session)", async () => {
    const c = client([{ data: false, error: null }, { data: true, error: null }]);
    expect(await isAdminUser(c, { retryOnFalse: true })).toBe(true);
    expect(c.calls).toHaveLength(2);
  });

  it("gives up after the one retry", async () => {
    const c = client([{ data: null, error: { message: "x" } }, { data: null, error: { message: "x" } }, { data: true, error: null }]);
    expect(await isAdminUser(c)).toBe(false);
    expect(c.calls).toHaveLength(2);
  });
});
