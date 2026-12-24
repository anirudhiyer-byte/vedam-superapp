/**
 * Talk to your Counsellor · POST /api/counsellor/request: integration + break-it.
 * Supabase is faked: a user client (auth + ctc_request_callback) and the service-role client,
 * which may only hit the private per-IP limiter (pp_rate_hit).
 */
import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({
  rpc: vi.fn(), getUser: vi.fn(), rateHit: vi.fn(),
  tokenClients: [] as Array<{ key: string; authorization?: string }>,
}));

vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ auth: { getUser: m.getUser }, rpc: m.rpc }) }));
vi.mock("@supabase/supabase-js", () => ({
  createClient: (_u: string, key: string, opts?: { global?: { headers?: Record<string, string> } }) => {
    if (key === "service-key") return { rpc: (fn: string, args: unknown) => m.rateHit(fn, args) };
    m.tokenClients.push({ key, authorization: opts?.global?.headers?.Authorization });
    return { auth: { getUser: m.getUser }, rpc: m.rpc };
  },
}));

import { POST } from "./route";

const ORIGIN = "https://staging.example";
const GOOD = { question: "What are the fees for the Pune campus?", source: "vedam_org" };
const OK = { ok: true, code: "OK", id: "63116b7a-bc8c-4f8c-9a97-51801d4746aa", created_at: "2026-12-18T07:00:00+00:00" };

function req(body: unknown, headers: Record<string, string | null> = {}) {
  const h: Record<string, string> = { host: "staging.example", origin: ORIGIN, "content-type": "application/json", "x-vercel-forwarded-for": "203.0.113.7" };
  for (const [k, v] of Object.entries(headers)) { if (v === null) delete h[k]; else h[k] = v; }
  return new Request(`${ORIGIN}/api/counsellor/request`, { method: "POST", body: typeof body === "string" ? body : JSON.stringify(body), headers: h });
}

beforeEach(() => {
  vi.clearAllMocks();
  m.tokenClients.length = 0;
  process.env.NEXT_PUBLIC_SUPABASE_URL = "https://staging-project.supabase.co";
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = "anon-key";
  process.env.SUPABASE_SERVICE_ROLE_KEY = "service-key";
  process.env.VERCEL = "1";
  m.getUser.mockResolvedValue({ data: { user: { id: "user-1" } }, error: null });
  m.rateHit.mockResolvedValue({ data: true, error: null });
  m.rpc.mockResolvedValue({ data: OK, error: null });
  vi.spyOn(console, "error").mockImplementation(() => undefined);
});

describe("full flow (cookie session)", () => {
  it("saves the request as the user and answers with the code only", async () => {
    const res = await POST(req(GOOD));
    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toContain("no-store");
    expect(res.headers.get("x-content-type-options")).toBe("nosniff");
    expect(await res.json()).toEqual({ ok: true, code: "OK", created_at: OK.created_at });
    expect(m.rpc).toHaveBeenCalledTimes(1);
    expect(m.rpc).toHaveBeenCalledWith("ctc_request_callback", { p: GOOD });
  });
  it("hits the per-IP limiter with the trusted IP before the login check", async () => {
    await POST(req(GOOD));
    expect(m.rateHit).toHaveBeenCalledWith("pp_rate_hit", { p_key: "ctc_request:ip:203.0.113.7", p_max: 60, p_window: 3600 });
    expect(m.rateHit.mock.invocationCallOrder[0]).toBeLessThan(m.getUser.mock.invocationCallOrder[0]);
  });
  it("passes business answers through: already waiting / not a lead (200)", async () => {
    m.rpc.mockResolvedValue({ data: { ok: false, code: "ALREADY_WAITING", id: "x", created_at: "2026-12-17T10:00:00+00:00" }, error: null });
    let res = await POST(req(GOOD));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: false, code: "ALREADY_WAITING", created_at: "2026-12-17T10:00:00+00:00" });
    m.rpc.mockResolvedValue({ data: { ok: false, code: "NOT_A_LEAD" }, error: null });
    res = await POST(req(GOOD));
    expect(await res.json()).toEqual({ ok: false, code: "NOT_A_LEAD", created_at: null });
  });
  it("maps the database's own limit to 429", async () => {
    m.rpc.mockResolvedValue({ data: { ok: false, code: "RATE_LIMITED" }, error: null });
    expect((await POST(req(GOOD))).status).toBe(429);
  });
});

describe("break it", () => {
  it("no login → 401, the database is never called", async () => {
    m.getUser.mockResolvedValue({ data: { user: null }, error: null });
    const res = await POST(req(GOOD));
    expect(res.status).toBe(401);
    expect(await res.json()).toEqual({ ok: false, code: "NOT_LOGGED_IN" });
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("cookie request from another site (or no Origin) → 403 before anything else", async () => {
    for (const origin of ["https://evil.example", "null", null]) {
      const res = await POST(req(GOOD, { origin }));
      expect(res.status).toBe(403);
    }
    expect(m.rateHit).not.toHaveBeenCalled();
    expect(m.getUser).not.toHaveBeenCalled();
  });
  it("Bearer token (API client) skips the Origin check and runs as that token", async () => {
    const res = await POST(req(GOOD, { origin: null, authorization: "Bearer tok-123" }));
    expect(res.status).toBe(200);
    expect(m.tokenClients).toEqual([{ key: "anon-key", authorization: "Bearer tok-123" }]);
    expect(m.getUser).toHaveBeenCalledWith("tok-123");
  });
  it("protected and unknown fields are dropped before the database", async () => {
    await POST(req({ ...GOOD, user_id: "someone-else", status: "called", created_at: "2020-01-01" }));
    expect(m.rpc).toHaveBeenCalledWith("ctc_request_callback", { p: GOOD });
  });
  it("not JSON / not an object / too big → 415 / 400, nothing called", async () => {
    expect((await POST(req(GOOD, { "content-type": "text/plain" }))).status).toBe(415);
    expect((await POST(req("not json"))).status).toBe(400);
    expect((await POST(req("[1,2]"))).status).toBe(400);
    expect((await POST(req({ question: "x".repeat(5000) }))).status).toBe(400);
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("per-IP limit reached → 429; limiter error fails closed", async () => {
    m.rateHit.mockResolvedValue({ data: false, error: null });
    expect((await POST(req(GOOD))).status).toBe(429);
    m.rateHit.mockResolvedValue({ data: null, error: { message: "down" } });
    expect((await POST(req(GOOD))).status).toBe(429);
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("database error → 500 without its message; unknown answer → 500", async () => {
    m.rpc.mockResolvedValue({ data: null, error: { code: "XX000", message: "relation secret_table does not exist" } });
    let res = await POST(req(GOOD));
    expect(res.status).toBe(500);
    expect(JSON.stringify(await res.json())).not.toContain("secret_table");
    m.rpc.mockResolvedValue({ data: { weird: true }, error: null });
    res = await POST(req(GOOD));
    expect(res.status).toBe(500);
  });
  it("permission refused by the database → 403", async () => {
    m.rpc.mockResolvedValue({ data: null, error: { code: "42501", message: "permission denied" } });
    expect((await POST(req(GOOD))).status).toBe(403);
  });
  it("never echoes the raw database answer (ids stay server-side)", async () => {
    const body = await (await POST(req(GOOD))).json();
    expect(JSON.stringify(body)).not.toContain(OK.id);
  });
});
