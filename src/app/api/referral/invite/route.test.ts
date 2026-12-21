/**
 * Referral · POST /api/referral/invite: integration + break-it.
 * Supabase is faked: a user client (auth + referral_create_invite) and the service-role
 * client, which may only hit the limiter, write a route block into the attempt log and (0251)
 * note the review signal of an invite that was made.
 */
import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({
  rpc: vi.fn(), getUser: vi.fn(), rateHit: vi.fn(), logInsert: vi.fn(),
  svcTables: [] as string[], tokenClients: [] as Array<{ key: string; authorization?: string }>,
}));

vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ auth: { getUser: m.getUser }, rpc: m.rpc }) }));
vi.mock("@supabase/supabase-js", () => ({
  createClient: (_u: string, key: string, opts?: { global?: { headers?: Record<string, string> } }) => {
    if (key === "service-key") {
      return {
        rpc: (fn: string, args: unknown) => m.rateHit(fn, args),
        from: (t: string) => { m.svcTables.push(t); return { insert: (row: unknown) => m.logInsert(row) }; },
      };
    }
    m.tokenClients.push({ key, authorization: opts?.global?.headers?.Authorization });
    return { auth: { getUser: m.getUser }, rpc: m.rpc };
  },
}));

import { POST } from "./route";

const ORIGIN = "https://staging.example";
const ID = "63116b7a-bc8c-4f8c-9a97-51801d4746aa";
const OK = { ok: true, code: "OK", invite_id: ID, expires_at: "2026-12-14T18:00:00+00:00", discount: 900 };
const GOOD = { friend_name: "Rahul Sharma", friend_phone: "919876543210" };

function req(body: unknown, headers: Record<string, string | null> = {}) {
  const h: Record<string, string> = { host: "staging.example", origin: ORIGIN, "content-type": "application/json", "x-vercel-forwarded-for": "203.0.113.7" };
  for (const [k, v] of Object.entries(headers)) { if (v === null) delete h[k]; else h[k] = v; }
  return new Request(`${ORIGIN}/api/referral/invite`, { method: "POST", body: typeof body === "string" ? body : JSON.stringify(body), headers: h });
}

beforeEach(() => {
  vi.clearAllMocks();
  m.svcTables.length = 0; m.tokenClients.length = 0;
  process.env.NEXT_PUBLIC_SUPABASE_URL = "https://staging-project.supabase.co";
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = "anon-key";
  process.env.SUPABASE_SERVICE_ROLE_KEY = "service-key";
  process.env.VERCEL = "1";
  m.getUser.mockResolvedValue({ data: { user: { id: "user-1" } }, error: null });
  m.rateHit.mockResolvedValue({ data: true, error: null });
  m.logInsert.mockResolvedValue({ error: null });
  m.rpc.mockResolvedValue({ data: OK, error: null });
  vi.spyOn(console, "error").mockImplementation(() => undefined);
});

describe("full flow (cookie session)", () => {
  it("creates the invite as the user and answers without link or coupon", async () => {
    m.rpc.mockResolvedValue({ data: { ...OK, token: "secret-token", coupon_code: "REFABCDEFG" }, error: null });
    const res = await POST(req(GOOD));
    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toContain("no-store");
    expect(res.headers.get("x-content-type-options")).toBe("nosniff");
    const body = await res.json();
    expect(body).toEqual({ ok: true, code: "OK", inviteId: ID, expiresAt: "2026-12-14T18:00:00.000Z", discount: 900 });
    expect(JSON.stringify(body)).not.toMatch(/secret-token|REFABCDEFG/);
    expect(m.rpc).toHaveBeenCalledTimes(1);
    expect(m.rpc).toHaveBeenCalledWith("referral_create_invite", { p: GOOD });
  });
  it("hits the per-IP limiter with the trusted IP before the login check", async () => {
    await POST(req(GOOD));
    expect(m.rateHit).toHaveBeenCalledWith("pp_rate_hit", { p_key: "ref_invite:ip:203.0.113.7", p_max: 60, p_window: 3600 });
    expect(m.rateHit.mock.invocationCallOrder[0]).toBeLessThan(m.getUser.mock.invocationCallOrder[0]);
  });
  it("passes a business refusal through with its code (200)", async () => {
    m.rpc.mockResolvedValue({ data: { ok: false, code: "FRIEND_NOT_NEW" }, error: null });
    const res = await POST(req(GOOD));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: false, code: "FRIEND_NOT_NEW" });
  });
  it("maps the database's own limits and login answers to 429 / 401", async () => {
    m.rpc.mockResolvedValue({ data: { ok: false, code: "RATE_LIMITED" }, error: null });
    expect((await POST(req(GOOD))).status).toBe(429);
    m.rpc.mockResolvedValue({ data: { ok: false, code: "NOT_LOGGED_IN" }, error: null });
    expect((await POST(req(GOOD))).status).toBe(401);
  });
});

describe("API clients (Bearer token)", () => {
  it("accepts a Bearer token without an Origin and calls the database with that token", async () => {
    const res = await POST(req(GOOD, { origin: null, authorization: "Bearer user.jwt.token" }));
    expect(res.status).toBe(200);
    expect(m.tokenClients).toEqual([{ key: "anon-key", authorization: "Bearer user.jwt.token" }]);
    expect(m.getUser).toHaveBeenCalledWith("user.jwt.token");
  });
});

describe("break it", () => {
  it("CSRF: a cookie request from another site, or without an Origin, is refused before anything else", async () => {
    for (const origin of ["https://evil.example", "https://staging.example.evil.example", "null", null]) {
      const res = await POST(req(GOOD, { origin }));
      expect(res.status).toBe(403);
      expect(await res.json()).toEqual({ ok: false, code: "FORBIDDEN" });
    }
    expect(m.rateHit).not.toHaveBeenCalled();
    expect(m.getUser).not.toHaveBeenCalled();
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("not JSON → 415; broken, empty, array or oversized JSON → 400; the database is never called", async () => {
    expect((await POST(req(GOOD, { "content-type": "text/plain" }))).status).toBe(415);
    expect((await POST(req(GOOD, { "content-type": "application/x-www-form-urlencoded" }))).status).toBe(415);
    for (const body of ["{", "", "[1,2]", '"text"', "null", JSON.stringify({ friend_name: "a".repeat(3000) })]) {
      const res = await POST(req(body));
      expect(res.status, body.slice(0, 20)).toBe(400);
      expect(await res.json()).toEqual({ ok: false, code: "INVALID" });
    }
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("no login → 401, the database function is not called", async () => {
    m.getUser.mockResolvedValue({ data: { user: null }, error: { message: "bad jwt" } });
    const res = await POST(req(GOOD));
    expect(res.status).toBe(401);
    expect(await res.json()).toEqual({ ok: false, code: "NOT_LOGGED_IN" });
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("a junk Bearer token → 401", async () => {
    m.getUser.mockResolvedValue({ data: { user: null }, error: { message: "invalid" } });
    expect((await POST(req(GOOD, { origin: null, authorization: "Bearer junk" }))).status).toBe(401);
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("protected fields from the browser are dropped, never forwarded", async () => {
    await POST(req({ ...GOOD, discount: 1000, discount_amount: 1000, status: "paid", referrer_id: "someone-else", user_id: "someone-else", expires_at: "2099-01-01", coupon_code: "FREE", token: "x", is_admin: true, __proto__: { friend_email: "x@y.com" } }));
    expect(m.rpc).toHaveBeenCalledWith("referral_create_invite", { p: GOOD });
  });
  it("wrong types and oversized values → 400, the database is never called", async () => {
    for (const body of [{ friend_name: 5, friend_phone: "9876543210" }, { friend_name: "Rahul", friend_phone: 9876543210 }, { friend_name: ["Rahul"] }, { friend_name: "a".repeat(201) }, { friend_name: "Rahul", friend_email: { $ne: null } }]) {
      const res = await POST(req(body));
      expect(res.status).toBe(400);
    }
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("per-IP limit reached → 429, logged as a route block, no login check, no database call", async () => {
    m.rateHit.mockResolvedValue({ data: false, error: null });
    const res = await POST(req(GOOD));
    expect(res.status).toBe(429);
    expect(await res.json()).toEqual({ ok: false, code: "RATE_LIMITED" });
    expect(m.svcTables).toEqual(["referral_invite_attempts"]);
    expect(m.logInsert).toHaveBeenCalledWith({ user_id: null, ip: "203.0.113.7", code: "RATE_LIMITED", source: "route" });
    expect(m.getUser).not.toHaveBeenCalled();
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("a failing block log never breaks the answer", async () => {
    m.rateHit.mockResolvedValue({ data: false, error: null });
    m.logInsert.mockRejectedValue(new Error("db down"));
    expect((await POST(req(GOOD))).status).toBe(429);
  });
  it("limiter down or not configured → 503 (fail closed), nothing else runs", async () => {
    m.rateHit.mockResolvedValue({ data: null, error: { message: "boom" } });
    expect((await POST(req(GOOD))).status).toBe(503);
    m.rateHit.mockRejectedValue(new Error("network"));
    expect((await POST(req(GOOD))).status).toBe(503);
    delete process.env.SUPABASE_SERVICE_ROLE_KEY;
    expect((await POST(req(GOOD))).status).toBe(503);
    expect(m.getUser).not.toHaveBeenCalled();
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("no trusted IP on Vercel → 429 (fail closed); the spoofable X-Forwarded-For is only a last resort", async () => {
    const res = await POST(req(GOOD, { "x-vercel-forwarded-for": null }));
    expect(res.status).toBe(429);
    expect(m.rpc).not.toHaveBeenCalled();
    m.rateHit.mockClear();
    await POST(req(GOOD, { "x-forwarded-for": "198.51.100.9, 10.0.0.1" }));
    // 0251: a successful invite now makes one more service call after the limiter (referral_note_signal), so "last call"
    // no longer means the limiter. Same intent: the limiter key and the noted IP both use the trusted Vercel IP, never X-Forwarded-For.
    const limiter = m.rateHit.mock.calls.filter((c) => c[0] === "pp_rate_hit");
    expect(limiter).toHaveLength(1);
    expect(limiter[0][1]).toEqual(expect.objectContaining({ p_key: "ref_invite:ip:203.0.113.7" }));
    expect(JSON.stringify(m.rateHit.mock.calls)).not.toContain("198.51.100.9");
  });
  it("the service-role client only ever touches the limiter, the attempt log and the review-signal writer (0251)", async () => {
    await POST(req(GOOD));
    m.rateHit.mockResolvedValue({ data: false, error: null });
    await POST(req(GOOD));
    expect(m.rateHit.mock.calls.every((c) => c[0] === "pp_rate_hit" || c[0] === "referral_note_signal")).toBe(true);
    expect(m.rateHit.mock.calls.map((c) => c[0])).toContain("pp_rate_hit");
    expect(m.svcTables.every((t) => t === "referral_invite_attempts")).toBe(true);
  });
  it("a database error → 500 SERVER with no database text in the answer or the log line", async () => {
    m.rpc.mockResolvedValue({ data: null, error: { code: "XX000", message: 'relation "public.secret_table" does not exist', details: "secret detail" } });
    const res = await POST(req(GOOD));
    expect(res.status).toBe(500);
    const text = JSON.stringify(await res.json());
    expect(text).toBe('{"ok":false,"code":"SERVER"}');
    const logged = (console.error as unknown as { mock: { calls: unknown[][] } }).mock.calls.flat().join(" ");
    expect(logged).toContain("XX000");
    expect(logged).not.toMatch(/secret_table|secret detail/);
  });
  it("permission denied from the database → 403", async () => {
    m.rpc.mockResolvedValue({ data: null, error: { code: "42501", message: "permission denied" } });
    expect((await POST(req(GOOD))).status).toBe(403);
  });
  it("an unexpected answer shape from the database → 500 SERVER, nothing leaks", async () => {
    for (const data of [null, "OK", { ok: true }, { ok: true, code: "OK", invite_id: "x" }, { ok: false, code: "DROP TABLE" }, { ok: false, code: "<script>" }]) {
      m.rpc.mockResolvedValue({ data, error: null });
      const res = await POST(req(GOOD));
      expect(res.status).toBe(500);
      expect(await res.json()).toEqual({ ok: false, code: "SERVER" });
    }
  });
  it("missing Supabase config → 503", async () => {
    delete process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
    expect((await POST(req(GOOD))).status).toBe(503);
  });
});

describe("review signal (0251): which device and network made the invite", () => {
  const DEV = "0123456789abcdef0123456789abcdef";
  const signals = () => m.rateHit.mock.calls.filter((c) => c[0] === "referral_note_signal").map((c) => (c[1] as { p: Record<string, string> }).p);

  it("an invite that is made: the signal has the invite id, the trusted IP and a new device id, and the device cookie is set", async () => {
    const res = await POST(req(GOOD));
    expect(res.status).toBe(200);
    const [sig] = signals();
    expect(signals()).toHaveLength(1);
    expect(sig).toEqual({ side: "referrer", invite_id: ID, ip: "203.0.113.7", device: expect.stringMatching(/^[0-9a-f]{32}$/) });
    expect(res.headers.get("set-cookie")).toBe(`vedam_dev=${sig.device}; Path=/; Max-Age=31536000; HttpOnly; Secure; SameSite=Lax`);
    // the answer itself is unchanged and carries no device id
    const body = await res.json();
    expect(body).toEqual({ ok: true, code: "OK", inviteId: ID, expiresAt: "2026-12-14T18:00:00.000Z", discount: 900 });
    expect(JSON.stringify(body)).not.toContain(sig.device);
  });
  it("a browser that already has the device cookie keeps it: same id in the signal, no new cookie", async () => {
    const res = await POST(req(GOOD, { cookie: `sb-x=1; vedam_dev=${DEV}` }));
    expect(signals()).toEqual([{ side: "referrer", invite_id: ID, ip: "203.0.113.7", device: DEV }]);
    expect(res.headers.get("set-cookie")).toBeNull();
  });
  it("a device cookie that is not ours is ignored and replaced", async () => {
    const res = await POST(req(GOOD, { cookie: "vedam_dev=<script>" }));
    expect(signals()[0].device).toMatch(/^[0-9a-f]{32}$/);
    expect(res.headers.get("set-cookie")).toContain("vedam_dev=");
  });
  it("a Bearer caller (no cookies) is noted by IP only and gets no cookie", async () => {
    const res = await POST(req(GOOD, { origin: null, authorization: "Bearer user-token" }));
    expect(res.status).toBe(200);
    expect(signals()).toEqual([{ side: "referrer", invite_id: ID, ip: "203.0.113.7" }]);
    expect(res.headers.get("set-cookie")).toBeNull();
  });
  it("no invite, no signal and no cookie: a business refusal, a bad request, no login, a database error", async () => {
    m.rpc.mockResolvedValue({ data: { ok: false, code: "FRIEND_NOT_NEW" }, error: null });
    const refused = await POST(req(GOOD));
    const invalid = await POST(req({ friend_name: 123 }));
    m.getUser.mockResolvedValue({ data: { user: null }, error: null });
    const noLogin = await POST(req(GOOD));
    m.getUser.mockResolvedValue({ data: { user: { id: "user-1" } }, error: null });
    m.rpc.mockResolvedValue({ data: null, error: { code: "XX000", message: "boom" } });
    const broken = await POST(req(GOOD));
    expect([refused.status, invalid.status, noLogin.status, broken.status]).toEqual([200, 400, 401, 500]);
    expect(signals()).toEqual([]);
    for (const r of [refused, invalid, noLogin, broken]) expect(r.headers.get("set-cookie")).toBeNull();
  });
  it("a failing signal never changes the answer: the invite is still reported as made", async () => {
    m.rateHit.mockImplementation(async (fn: string) => {
      if (fn === "referral_note_signal") throw new Error("signal store down");
      return { data: true, error: null };
    });
    const res = await POST(req(GOOD));
    expect(res.status).toBe(200);
    expect((await res.json()).code).toBe("OK");
  });
});
