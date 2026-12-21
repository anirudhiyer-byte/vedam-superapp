/**
 * Referral · review flag (0251) · device cookie + best-effort signal writer.
 */
import { describe, expect, it, vi } from "vitest";
import type { SupabaseClient } from "@supabase/supabase-js";
import { DEVICE_COOKIE, deviceCookie, deviceFromCookie, newDeviceId, noteSignal } from "./signal";

const DEV = "0123456789abcdef0123456789abcdef";
const db = (rpc: ReturnType<typeof vi.fn>) => ({ rpc }) as unknown as SupabaseClient;

describe("deviceFromCookie", () => {
  it("reads our cookie among others and lower-cases it", () => {
    expect(deviceFromCookie(`a=1; ${DEVICE_COOKIE}=${DEV}; vedam_ref=${"f".repeat(32)}`)).toBe(DEV);
    expect(deviceFromCookie(`${DEVICE_COOKIE}=${DEV.toUpperCase()}`)).toBe(DEV);
  });
  it("no cookie, an empty header or another cookie → null", () => {
    expect(deviceFromCookie(null)).toBeNull();
    expect(deviceFromCookie(undefined)).toBeNull();
    expect(deviceFromCookie("")).toBeNull();
    expect(deviceFromCookie(`vedam_ref=${DEV}; x${DEVICE_COOKIE}=${DEV}`)).toBeNull();
  });
  it("a value that is not ours (wrong length, other characters, markup) → null", () => {
    for (const v of ["", "abc", DEV + "0", DEV.slice(1), "g".repeat(32), "<script>alert(1)</script>", "'; drop table x; --", " ".repeat(32)]) {
      expect(deviceFromCookie(`${DEVICE_COOKIE}=${v}`)).toBeNull();
    }
  });
});

describe("newDeviceId / deviceCookie", () => {
  it("a new id is 32 hex characters and different every time", () => {
    const ids = new Set(Array.from({ length: 200 }, () => newDeviceId()));
    expect(ids.size).toBe(200);
    for (const id of ids) expect(id).toMatch(/^[0-9a-f]{32}$/);
  });
  it("the cookie is httpOnly, Secure, SameSite=Lax, one year, whole site — and readable back", () => {
    const c = deviceCookie(DEV);
    expect(c).toBe(`vedam_dev=${DEV}; Path=/; Max-Age=31536000; HttpOnly; Secure; SameSite=Lax`);
    expect(deviceFromCookie(c.split(";")[0])).toBe(DEV);
  });
});

describe("noteSignal", () => {
  it("sends side, exactly one way to find the invite, and only the values it has", async () => {
    const rpc = vi.fn(async () => ({ data: { ok: true, noted: true }, error: null }));
    await noteSignal(db(rpc), { side: "referrer", invite_id: "63116b7a-bc8c-4f8c-9a97-51801d4746aa", ip: "203.0.113.7", device: DEV });
    await noteSignal(db(rpc), { side: "friend", token: "a".repeat(32), ip: null, device: DEV });
    await noteSignal(db(rpc), { side: "friend", code: "REFABCDEFG", ip: "2001:db8::1", device: null });
    expect(rpc.mock.calls).toEqual([
      ["referral_note_signal", { p: { side: "referrer", invite_id: "63116b7a-bc8c-4f8c-9a97-51801d4746aa", ip: "203.0.113.7", device: DEV } }],
      ["referral_note_signal", { p: { side: "friend", token: "a".repeat(32), device: DEV } }],
      ["referral_note_signal", { p: { side: "friend", code: "REFABCDEFG", ip: "2001:db8::1" } }],
    ]);
  });
  it("nothing to compare (no IP and no device) or no database client → no call", async () => {
    const rpc = vi.fn();
    await noteSignal(db(rpc), { side: "friend", token: "a".repeat(32), ip: null, device: null });
    await noteSignal(db(rpc), { side: "friend", token: "a".repeat(32), ip: "", device: "" });
    await noteSignal(null, { side: "friend", token: "a".repeat(32), ip: "203.0.113.7", device: DEV });
    expect(rpc).not.toHaveBeenCalled();
  });
  it("never throws: a rejected call, a thrown error and a database error are all swallowed", async () => {
    const s = { side: "friend" as const, code: "REFABCDEFG", ip: "203.0.113.7", device: DEV };
    await expect(noteSignal(db(vi.fn(async () => { throw new Error("network down"); })), s)).resolves.toBeUndefined();
    await expect(noteSignal(db(vi.fn(() => { throw new Error("sync boom"); })), s)).resolves.toBeUndefined();
    await expect(noteSignal(db(vi.fn(async () => ({ data: null, error: { code: "42501", message: "permission denied" } }))), s)).resolves.toBeUndefined();
  });
});
