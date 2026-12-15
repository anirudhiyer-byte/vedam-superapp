import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({
  db: { rpc: vi.fn() } as { rpc: ReturnType<typeof vi.fn> } | null,
  hit: vi.fn(async () => "ok"),
}));
vi.mock("@/lib/referral/server", () => ({
  serviceDb: () => m.db,
  rateHit: m.hit,
  trustedIp: () => "203.0.113.7",
}));
import { GET } from "./route";

const TOKEN = "0123456789abcdef0123456789abcdef";
const PHONE = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36";
const LANDING = "https://one.vedam.org/apply?utm_source=referral&utm_medium=friend_invite&utm_campaign=vsat_referral";
const call = (token: string, ua = PHONE) =>
  GET(new Request(`https://one.vedam.org/r/${token}`, { headers: { "user-agent": ua } }), { params: Promise.resolve({ token }) });

beforeEach(() => {
  vi.clearAllMocks();
  m.db = { rpc: vi.fn(async () => ({ data: { ok: true, code: "OK", expires_at: new Date(Date.now() + 3600_000).toISOString() }, error: null })) };
  m.hit.mockResolvedValue("ok");
});

describe("GET /r/<token>", () => {
  it("a live link: opens the invite, sets the httpOnly token cookie, 303 to the tagged VSAT page", async () => {
    const res = await call(TOKEN.toUpperCase());
    expect(res.status).toBe(303);
    expect(res.headers.get("location")).toBe(LANDING);
    expect(m.db!.rpc).toHaveBeenCalledWith("referral_link_open", { p: { token: TOKEN, bot: false } });
    const c = res.headers.get("set-cookie") ?? "";
    expect(c).toMatch(new RegExp(`^vedam_ref=${TOKEN}; Path=/; Max-Age=\\d+; HttpOnly; Secure; SameSite=Lax$`));
    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(res.headers.get("referrer-policy")).toBe("no-referrer");
    expect(res.headers.get("location")).not.toContain(TOKEN);
  });

  it("a link preview (WhatsApp) is checked as a bot and gets no cookie", async () => {
    const res = await call(TOKEN, "WhatsApp/2.23.20.0 A");
    expect(m.db!.rpc).toHaveBeenCalledWith("referral_link_open", { p: { token: TOKEN, bot: true } });
    expect(res.headers.get("set-cookie")).toBeNull();
    expect(res.headers.get("location")).toBe(LANDING);
  });

  it("dead or unknown link → same page, no cookie (nothing revealed, earlier cookie kept)", async () => {
    for (const code of ["EXPIRED", "CANCELLED", "USED", "NOT_FOUND", "CLOSED"]) {
      m.db!.rpc.mockResolvedValueOnce({ data: { ok: false, code }, error: null });
      const res = await call(TOKEN);
      expect(res.status).toBe(303);
      expect(res.headers.get("location")).toBe(LANDING);
      expect(res.headers.get("set-cookie")).toBeNull();
    }
  });

  it("a malformed token never reaches the database or the limiter", async () => {
    for (const t of ["..%2F..%2Fetc", "REFABCD234", TOKEN + "00", "<script>"]) {
      const res = await call(t);
      expect(res.headers.get("location")).toBe(LANDING);
      expect(res.headers.get("set-cookie")).toBeNull();
    }
    expect(m.hit).not.toHaveBeenCalled();
    expect(m.db!.rpc).not.toHaveBeenCalled();
  });

  it("per-IP limit: limited or limiter error → no lookup, no cookie", async () => {
    for (const h of ["limited", "error"]) {
      m.hit.mockResolvedValueOnce(h);
      const res = await call(TOKEN);
      expect(res.headers.get("set-cookie")).toBeNull();
    }
    expect(m.hit).toHaveBeenCalledWith(m.db, "ref_open:203.0.113.7", 30, 600);
    expect(m.db!.rpc).not.toHaveBeenCalled();
  });

  it("server not configured → plain redirect", async () => {
    m.db = null;
    const res = await call(TOKEN);
    expect(res.status).toBe(303);
    expect(res.headers.get("set-cookie")).toBeNull();
  });
});
