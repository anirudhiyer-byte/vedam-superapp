/**
 * Talk to your Counsellor · POST /api/counsellor/reminder (0261): integration + break-it.
 * Same fakes as ../request/route.test.ts.
 */
import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({ rpc: vi.fn(), getUser: vi.fn(), rateHit: vi.fn() }));

vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ auth: { getUser: m.getUser }, rpc: m.rpc }) }));
vi.mock("@supabase/supabase-js", () => ({
  createClient: (_u: string, key: string) =>
    key === "service-key" ? { rpc: (fn: string, args: unknown) => m.rateHit(fn, args) } : { auth: { getUser: m.getUser }, rpc: m.rpc },
}));

import { POST } from "./route";

const ORIGIN = "https://staging.example";
const GOOD = { message: "Nobody has called me yet, please call" };

function req(body: unknown, headers: Record<string, string | null> = {}) {
  const h: Record<string, string> = { host: "staging.example", origin: ORIGIN, "content-type": "application/json", "x-vercel-forwarded-for": "203.0.113.9" };
  for (const [k, v] of Object.entries(headers)) { if (v === null) delete h[k]; else h[k] = v; }
  return new Request(`${ORIGIN}/api/counsellor/reminder`, { method: "POST", body: typeof body === "string" ? body : JSON.stringify(body), headers: h });
}

beforeEach(() => {
  vi.clearAllMocks();
  process.env.NEXT_PUBLIC_SUPABASE_URL = "https://staging-project.supabase.co";
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = "anon-key";
  process.env.SUPABASE_SERVICE_ROLE_KEY = "service-key";
  process.env.VERCEL = "1";
  m.getUser.mockResolvedValue({ data: { user: { id: "user-1" } }, error: null });
  m.rateHit.mockResolvedValue({ data: true, error: null });
  m.rpc.mockResolvedValue({ data: { ok: true, code: "OK", reminders: 1, reminder_at: "2026-12-19T12:00:00+00:00" }, error: null });
  vi.spyOn(console, "error").mockImplementation(() => undefined);
});

describe("reminder (cookie session)", () => {
  it("sends only the message to ctc_send_reminder and answers with the next window", async () => {
    const res = await POST(req({ ...GOOD, reminders: 99, request_id: "someone-else", user_id: "x" }));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true, code: "OK", reminder_at: "2026-12-19T12:00:00+00:00" });
    expect(m.rpc).toHaveBeenCalledWith("ctc_send_reminder", { p: GOOD });
  });
  it("uses its own per-IP bucket", async () => {
    await POST(req(GOOD));
    expect(m.rateHit).toHaveBeenCalledWith("pp_rate_hit", { p_key: "ctc_reminder:ip:203.0.113.9", p_max: 60, p_window: 3600 });
  });
  it("too soon → 200 with the time the next reminder opens", async () => {
    m.rpc.mockResolvedValue({ data: { ok: false, code: "TOO_SOON", reminder_at: "2026-12-19T11:42:39+00:00" }, error: null });
    const res = await POST(req(GOOD));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: false, code: "TOO_SOON", reminder_at: "2026-12-19T11:42:39+00:00" });
  });
});

describe("break it", () => {
  it("other site / no login / not JSON / IP limit", async () => {
    expect((await POST(req(GOOD, { origin: "https://evil.example" }))).status).toBe(403);
    m.getUser.mockResolvedValueOnce({ data: { user: null }, error: null });
    expect((await POST(req(GOOD))).status).toBe(401);
    expect((await POST(req("nope"))).status).toBe(400);
    m.rateHit.mockResolvedValueOnce({ data: false, error: null });
    expect((await POST(req(GOOD))).status).toBe(429);
    expect(m.rpc).not.toHaveBeenCalled();
  });
  it("database error is hidden; unknown answer → 500", async () => {
    m.rpc.mockResolvedValue({ data: null, error: { code: "XX000", message: "secret detail" } });
    const res = await POST(req(GOOD));
    expect(res.status).toBe(500);
    expect(JSON.stringify(await res.json())).not.toContain("secret");
    m.rpc.mockResolvedValue({ data: { what: 1 }, error: null });
    expect((await POST(req(GOOD))).status).toBe(500);
  });
});
