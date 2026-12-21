import { beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/lib/referral/server", () => ({ rateHit: vi.fn(async () => "ok") }));
import { resolveCheckoutCoupon } from "./checkout";

const svc = {} as never;
const TOKEN = "0123456789abcdef0123456789abcdef";
const VSAT = { code: "SUMMER500", amount: 500, discount_type: "flat" as const };
const REFC = { code: "REFABCD234", amount: 800, discount_type: "flat" as const, source: "referral_invite" };
const REFI = { code: "REFABCD234", amount: 800, expiresAt: "2026-12-17T07:00:00Z", referrerName: "Riya Sharma" };

const fetchValid = vi.fn();
const fetchReferral = vi.fn();
const limit = vi.fn(async () => "ok" as const);
const deps = () => ({ fetchValid, fetchReferral, limit }) as never;

beforeEach(() => {
  vi.clearAllMocks();
  fetchValid.mockResolvedValue({ ok: false, reason: "not_found" });
  fetchReferral.mockResolvedValue({ ok: true, coupon: REFC, referral: REFI });
});

describe("resolveCheckoutCoupon", () => {
  it("nothing typed, no cookie → no coupon, nothing looked up", async () => {
    expect(await resolveCheckoutCoupon(svc, "u1", "", null, deps())).toEqual({ coupon: null, error: null, referral: null, clearCookie: false });
    expect(fetchValid).not.toHaveBeenCalled();
    expect(fetchReferral).not.toHaveBeenCalled();
  });

  it("a catalog code works exactly as before (no referral lookup)", async () => {
    fetchValid.mockResolvedValue({ ok: true, coupon: VSAT });
    expect(await resolveCheckoutCoupon(svc, "u1", "summer500", `vedam_ref=${TOKEN}`, deps())).toEqual({ coupon: VSAT, error: null, referral: null, clearCookie: false });
    expect(fetchReferral).not.toHaveBeenCalled();
  });

  it("a catalog code that is expired keeps its reason (not tried as referral)", async () => {
    fetchValid.mockResolvedValue({ ok: false, reason: "expired" });
    expect(await resolveCheckoutCoupon(svc, "u1", "REFABCD234", null, deps())).toMatchObject({ coupon: null, error: "expired" });
    expect(fetchReferral).not.toHaveBeenCalled();
  });

  it("a typed referral code → rate-limited per user, then the referral lookup by code", async () => {
    const r = await resolveCheckoutCoupon(svc, "u1", " refabcd234 ", null, deps());
    expect(limit).toHaveBeenCalledWith("ref_code:u1");
    expect(fetchReferral).toHaveBeenCalledWith(svc, "u1", { code: "refabcd234" });
    expect(r).toEqual({ coupon: REFC, error: null, referral: REFI, clearCookie: false });
  });

  it("a typed non-referral unknown code is not looked up as referral", async () => {
    expect(await resolveCheckoutCoupon(svc, "u1", "HELLO", null, deps())).toMatchObject({ coupon: null, error: "not_found" });
    expect(limit).not.toHaveBeenCalled();
    expect(fetchReferral).not.toHaveBeenCalled();
  });

  it("typed referral code refused → its reason; limited / limiter error → no lookup", async () => {
    fetchReferral.mockResolvedValue({ ok: false, reason: "not_yours" });
    expect(await resolveCheckoutCoupon(svc, "u1", "REFABCD234", null, deps())).toMatchObject({ coupon: null, error: "not_yours" });
    vi.clearAllMocks();
    limit.mockResolvedValueOnce("limited" as never);
    expect(await resolveCheckoutCoupon(svc, "u1", "REFABCD234", null, deps())).toMatchObject({ coupon: null, error: "rate_limited" });
    limit.mockResolvedValueOnce("error" as never);
    expect(await resolveCheckoutCoupon(svc, "u1", "REFABCD234", null, deps())).toMatchObject({ coupon: null, error: "error" });
    expect(fetchReferral).not.toHaveBeenCalled();
  });

  it("an oversized typed code is refused without any lookup", async () => {
    expect(await resolveCheckoutCoupon(svc, "u1", "X".repeat(65), null, deps())).toMatchObject({ coupon: null, error: "not_found" });
    expect(fetchValid).not.toHaveBeenCalled();
  });

  it("nothing typed + the link cookie → referral by token; a typed code always wins over the cookie", async () => {
    const r = await resolveCheckoutCoupon(svc, "u1", "", `x=1; vedam_ref=${TOKEN}`, deps());
    expect(fetchReferral).toHaveBeenCalledWith(svc, "u1", { token: TOKEN });
    expect(r).toEqual({ coupon: REFC, error: null, referral: REFI, clearCookie: false });
  });

  it("cookie for a dead / someone else's invite → silently no coupon, cookie cleared; a lookup error keeps it", async () => {
    for (const reason of ["expired", "inactive", "exhausted", "closed", "not_yours", "self", "already_paid", "not_found"]) {
      fetchReferral.mockResolvedValueOnce({ ok: false, reason });
      expect(await resolveCheckoutCoupon(svc, "u1", "", `vedam_ref=${TOKEN}`, deps())).toEqual({ coupon: null, error: null, referral: null, clearCookie: true });
    }
    fetchReferral.mockResolvedValueOnce({ ok: false, reason: "error" });
    expect(await resolveCheckoutCoupon(svc, "u1", "", `vedam_ref=${TOKEN}`, deps())).toEqual({ coupon: null, error: null, referral: null, clearCookie: false });
  });

  it("a cookie that isn't a token is ignored (no lookup)", async () => {
    await resolveCheckoutCoupon(svc, "u1", null, "vedam_ref=REFABCD234", deps());
    expect(fetchReferral).not.toHaveBeenCalled();
  });
});
