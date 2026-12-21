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


describe("review signal (0251): which device and network opened the link", () => {
  const DEV = "fedcba9876543210fedcba9876543210";
  const withCookie = (cookie: string) =>
    GET(new Request(`https://one.vedam.org/r/${TOKEN}`, { headers: { "user-agent": PHONE, cookie } }), { params: Promise.resolve({ token: TOKEN }) });
  const signals = () => m.db!.rpc.mock.calls.filter((c) => c[0] === "referral_note_signal").map((c) => (c[1] as { p: Record<string, string> }).p);

  it("a live link opened on a browser that carries the device cookie: friend signal with token, IP and that device", async () => {
    const res = await withCookie(`vedam_dev=${DEV}`);
    expect(signals()).toEqual([{ side: "friend", token: TOKEN, ip: "203.0.113.7", device: DEV }]);
    // the response is exactly as before: one cookie (the link token), the device cookie is never set here
    expect(res.headers.get("set-cookie")).toMatch(new RegExp(`^vedam_ref=${TOKEN}; `));
    expect(res.headers.get("set-cookie")).not.toContain("vedam_dev");
  });
  it("a browser without the device cookie: noted by IP only, and still gets no device cookie", async () => {
    const res = await call(TOKEN);
    expect(signals()).toEqual([{ side: "friend", token: TOKEN, ip: "203.0.113.7" }]);
    expect(res.headers.get("set-cookie")).not.toContain("vedam_dev");
  });
  it("a link preview (bot) and a dead link leave no signal", async () => {
    await call(TOKEN, "WhatsApp/2.23.20.0 A");
    m.db = { rpc: vi.fn(async () => ({ data: { ok: false, code: "EXPIRED" }, error: null })) };
    await call(TOKEN);
    expect(signals()).toEqual([]);
  });
  it("a failing signal never stops the redirect or the link cookie", async () => {
    m.db = { rpc: vi.fn(async (fn: string) => {
      if (fn === "referral_note_signal") throw new Error("signal store down");
      return { data: { ok: true, code: "OK", expires_at: new Date(Date.now() + 3600_000).toISOString() }, error: null };
    }) };
    const res = await call(TOKEN);
    expect(res.status).toBe(303);
    expect(res.headers.get("location")).toBe(LANDING);
    expect(res.headers.get("set-cookie")).toMatch(new RegExp(`^vedam_ref=${TOKEN}; `));
  });
});
