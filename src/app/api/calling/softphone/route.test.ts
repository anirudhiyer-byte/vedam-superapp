/**
 * Calling · POST /api/calling/softphone: integration + break-it.
 * Supabase is faked: the user's cookie client (auth + calling_telecmi_softphone) and the per-IP limiter.
 */
import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({ rpc: vi.fn(), getUser: vi.fn(), allowIp: vi.fn() }));

vi.mock("@/lib/supabase/server", () => ({ createClient: async () => ({ auth: { getUser: m.getUser }, rpc: m.rpc }) }));
vi.mock("@/lib/peerpath/meet-sync", () => ({
  adminDb: () => ({}),
  trustedIp: (r: Request) => r.headers.get("x-vercel-forwarded-for"),
  allowIp: (...a: unknown[]) => m.allowIp(...a),
}));

import { POST } from "./route";

const ORIGIN = "https://staging.example";
const PW = "pw-from-env-1234";
const OK = { ok: true, telecmi_user_id: "5001_33339518", call_mode: "softphone" };

function req(headers: Record<string, string | null> = {}) {
  const h: Record<string, string> = { host: "staging.example", origin: ORIGIN, "x-vercel-forwarded-for": "203.0.113.7" };
  for (const [k, v] of Object.entries(headers)) { if (v === null) delete h[k]; else h[k] = v; }
  return new Request(`${ORIGIN}/api/calling/softphone`, { method: "POST", headers: h });
}
const body = async (res: Response) => (await res.json()) as Record<string, unknown>;

beforeEach(() => {
  vi.clearAllMocks();
  for (const k of Object.keys(process.env)) if (k.startsWith("TELECMI_PW_")) delete process.env[k];
  delete process.env.TELECMI_SBC;
  process.env.TELECMI_PW_5001_33339518 = PW;
  m.allowIp.mockResolvedValue(true);
  m.getUser.mockResolvedValue({ data: { user: { id: "caller-a" } }, error: null });
  m.rpc.mockResolvedValue({ data: OK, error: null });
  vi.spyOn(console, "error").mockImplementation(() => undefined);
  vi.spyOn(console, "log").mockImplementation(() => undefined);
  vi.spyOn(console, "warn").mockImplementation(() => undefined);
});

describe("happy path", () => {
  it("gives the mapped caller their own softphone login, India SBC by default, never cached", async () => {
    const res = await POST(req());
    expect(res.status).toBe(200);
    expect(await body(res)).toEqual({ ok: true, user_id: "5001_33339518", password: PW, region: "sbcind.telecmi.com" });
    expect(res.headers.get("cache-control")).toContain("no-store");
    expect(m.rpc).toHaveBeenCalledWith("calling_telecmi_softphone");
  });

  it("uses TELECMI_SBC when it is a TeleCMI SBC, and ignores anything else", async () => {
    process.env.TELECMI_SBC = "sbcindncr.telecmi.com";
    expect((await body(await POST(req()))).region).toBe("sbcindncr.telecmi.com");
    process.env.TELECMI_SBC = "attacker.example";
    expect((await body(await POST(req()))).region).toBe("sbcind.telecmi.com");
  });

  it("never writes the password to the logs", async () => {
    await POST(req());
    for (const spy of [console.error, console.log, console.warn] as unknown as ReturnType<typeof vi.fn>[]) {
      expect(JSON.stringify(spy.mock.calls)).not.toContain(PW);
    }
  });
});

describe("refused before anything is looked up", () => {
  it("another site (or no Origin) cannot ask — CSRF", async () => {
    for (const h of [{ origin: "https://evil.example" }, { origin: null }, { origin: "null" }]) {
      const res = await POST(req(h));
      expect(res.status).toBe(403);
      expect(JSON.stringify(await body(res))).not.toContain(PW);
    }
    expect(m.getUser).not.toHaveBeenCalled();
    expect(m.rpc).not.toHaveBeenCalled();
  });

  it("a Bearer token does not replace the same-origin check", async () => {
    const res = await POST(req({ origin: null, authorization: "Bearer some.jwt.token" }));
    expect(res.status).toBe(403);
    expect(m.rpc).not.toHaveBeenCalled();
  });

  it("too many sign-ins from one IP → 429, no lookup", async () => {
    m.allowIp.mockResolvedValue(false);
    const res = await POST(req());
    expect(res.status).toBe(429);
    expect((await body(res)).code).toBe("RATE_LIMITED");
    expect(m.rpc).not.toHaveBeenCalled();
  });

  it("not logged in → 401, no lookup", async () => {
    m.getUser.mockResolvedValue({ data: { user: null }, error: null });
    const res = await POST(req());
    expect(res.status).toBe(401);
    expect(m.rpc).not.toHaveBeenCalled();
  });
});

describe("refused by the database lookup — no password ever", () => {
  const cases: Array<[string, { data: unknown; error: unknown }, number, string]> = [
    ["not a caller or admin (RPC error)", { data: null, error: { code: "42501", message: "forbidden" } }, 403, "FORBIDDEN"],
    ["flag off", { data: { ok: false, error: "disabled" }, error: null }, 503, "disabled"],
    ["no mapping / not active", { data: { ok: false, error: "no_agent" }, error: null }, 400, "no_agent"],
    ["empty answer", { data: null, error: null }, 400, "ERROR"],
    ["mobile mode", { data: { ok: true, telecmi_user_id: "5001_33339518", call_mode: "mobile" }, error: null }, 400, "NOT_SOFTPHONE"],
  ];
  for (const [name, answer, status, code] of cases) {
    it(name, async () => {
      m.rpc.mockResolvedValue(answer);
      const res = await POST(req());
      expect(res.status).toBe(status);
      const b = await body(res);
      expect(b.code).toBe(code);
      expect(JSON.stringify(b)).not.toContain(PW);
    });
  }
});

describe("password configuration", () => {
  it("no password set for this TeleCMI user → 503 NOT_CONFIGURED", async () => {
    delete process.env.TELECMI_PW_5001_33339518;
    const res = await POST(req());
    expect(res.status).toBe(503);
    expect((await body(res)).code).toBe("NOT_CONFIGURED");
  });

  it("gives out only the password of the user the database named, not another user's", async () => {
    process.env.TELECMI_PW_5002_33339518 = "someone-else";
    m.rpc.mockResolvedValue({ data: { ...OK, telecmi_user_id: "5002_33339518" }, error: null });
    expect((await body(await POST(req()))).password).toBe("someone-else");
    m.rpc.mockResolvedValue({ data: OK, error: null });
    expect((await body(await POST(req()))).password).toBe(PW);
  });

  it("an odd user id from the database never reads another env variable", async () => {
    process.env.TELECMI_PW_SUPABASE = "must-not-leak";
    for (const id of ["SUPABASE", "../5001_33339518", "5001_33339518 "]) {
      m.rpc.mockResolvedValue({ data: { ...OK, telecmi_user_id: id }, error: null });
      const res = await POST(req());
      expect(res.status).toBe(503);
      expect(JSON.stringify(await body(res))).not.toContain("must-not-leak");
    }
  });
});
