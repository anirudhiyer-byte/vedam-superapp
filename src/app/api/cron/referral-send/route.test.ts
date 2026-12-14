import { beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({ send: vi.fn(), db: {} as unknown }));
vi.mock("@/lib/referral/server", () => ({ serviceDb: () => m.db }));
vi.mock("@/lib/referral/send", () => ({ sendReferralInvites: m.send }));

import { GET } from "./route";

const req = (auth?: string) => new Request("https://x/api/cron/referral-send", { headers: auth ? { authorization: auth } : {} });

beforeEach(() => {
  vi.clearAllMocks();
  process.env.CRON_SECRET = "cron-secret";
  process.env.NEXT_PUBLIC_SITE_URL = "https://one.vedam.org/";
  m.db = {};
  m.send.mockResolvedValue({ mode: "live", jobs: 2, sent: 2, failed: 0, bad: 0 });
});

describe("GET /api/cron/referral-send", () => {
  it("refuses without the cron secret, or with a wrong one", async () => {
    expect((await GET(req())).status).toBe(401);
    expect((await GET(req("Bearer nope"))).status).toBe(401);
    delete process.env.CRON_SECRET;
    expect((await GET(req("Bearer undefined"))).status).toBe(401);
    expect(m.send).not.toHaveBeenCalled();
  });
  it("runs one batch of 50 with the site link", async () => {
    const res = await GET(req("Bearer cron-secret"));
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true, mode: "live", jobs: 2, sent: 2, failed: 0, bad: 0 });
    expect(m.send).toHaveBeenCalledWith(m.db, { site: "https://one.vedam.org", limit: 50 });
  });
  it("answers 500 when the server is not configured or the claim fails", async () => {
    m.db = null;
    expect((await GET(req("Bearer cron-secret"))).status).toBe(500);
    m.db = {};
    m.send.mockRejectedValue(new Error("referral_send_claim: 42501"));
    const res = await GET(req("Bearer cron-secret"));
    expect(res.status).toBe(500);
    expect((await res.json()).error).toContain("42501");
  });
});
