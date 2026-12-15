import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({ send: vi.fn(), db: {} as unknown }));
vi.mock("@/lib/referral/server", () => ({ serviceDb: () => m.db }));
vi.mock("@/lib/referral/notify", () => ({ sendReferralNotices: m.send }));

import { GET } from "./route";

const req = (auth?: string) => new Request("https://x/api/cron/referral-notify", { headers: auth ? { authorization: auth } : {} });

beforeEach(() => {
  vi.clearAllMocks();
  process.env.CRON_SECRET = "cron-secret";
  process.env.NEXT_PUBLIC_SITE_URL = "https://one.vedam.org/";
  delete process.env.VERCEL_ENV;
  m.db = {};
  m.send.mockResolvedValue({ mode: "test", jobs: 1, sent: 1, failed: 0, bad: 0 });
});

describe("GET /api/cron/referral-notify", () => {
  it("refuses without the cron secret, or with a wrong one", async () => {
    expect((await GET(req())).status).toBe(401);
    expect((await GET(req("Bearer nope"))).status).toBe(401);
    delete process.env.CRON_SECRET;
    expect((await GET(req("Bearer undefined"))).status).toBe(401);
    expect(m.send).not.toHaveBeenCalled();
  });
  it("runs one batch of 50 with the site link", async () => {
    const res = await GET(req("Bearer cron-secret"));
    expect(await res.json()).toEqual({ ok: true, mode: "test", jobs: 1, sent: 1, failed: 0, bad: 0 });
    expect(m.send).toHaveBeenCalledWith(m.db, { site: "https://one.vedam.org", limit: 50 });
  });
  it("500 when not configured or the claim fails", async () => {
    m.db = null;
    expect((await GET(req("Bearer cron-secret"))).status).toBe(500);
    m.db = {};
    m.send.mockRejectedValue(new Error("referral_notify_claim: 42501"));
    const res = await GET(req("Bearer cron-secret"));
    expect(res.status).toBe(500);
    expect((await res.json()).error).toContain("42501");
  });
});
