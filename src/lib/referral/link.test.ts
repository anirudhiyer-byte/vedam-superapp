import { describe, expect, it, vi } from "vitest";
import {
  REF_COOKIE, REFERRAL_SOURCE, REF_LANDING, clearRefCookie, fetchReferralCoupon, isBot, isRefCode, isRefToken,
  openLink, refCookie, refTokenFromCookie,
} from "./link";

const TOKEN = "0123456789abcdef0123456789abcdef";
const db = (rpc: (fn: string, args: unknown) => unknown) => ({ rpc: vi.fn(async (fn: string, args: unknown) => rpc(fn, args)) }) as never;

describe("shapes", () => {
  it("token: 32 hex only", () => {
    expect(isRefToken(TOKEN)).toBe(true);
    expect(isRefToken(TOKEN.toUpperCase())).toBe(true);
    for (const bad of ["", "../../etc", TOKEN + "0", TOKEN.slice(1), "g".repeat(32), null, 5, undefined]) expect(isRefToken(bad)).toBe(false);
  });
  it("code: REF + 7 of the referral alphabet (case-insensitive input)", () => {
    expect(isRefCode("REFABCD234")).toBe(true);
    expect(isRefCode(" refabcd234 ")).toBe(true);
    for (const bad of ["REFABCD23", "REFABCD2345", "REFABCD01O", "SUMMER500", "", null, 7]) expect(isRefCode(bad)).toBe(false);
  });
});

describe("isBot", () => {
  it("link previews and scripts are bots; a phone browser is not", () => {
    for (const ua of ["WhatsApp/2.23.20.0 A", "facebookexternalhit/1.1", "TelegramBot (like TwitterBot)", "Slackbot-LinkExpanding 1.0", "Googlebot/2.1", "curl/8.4.0", "", null]) {
      expect(isBot(ua)).toBe(true);
    }
    expect(isBot("Mozilla/5.0 (Linux; Android 14; SM-A146B) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36")).toBe(false);
    expect(isBot("Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1")).toBe(false);
  });
});

describe("cookie", () => {
  it("reads only our cookie, only in token shape, lower-cased", () => {
    expect(refTokenFromCookie(`a=1; ${REF_COOKIE}=${TOKEN.toUpperCase()}; b=2`)).toBe(TOKEN);
    expect(refTokenFromCookie(`${REF_COOKIE}x=${TOKEN}`)).toBeNull();
    expect(refTokenFromCookie(`${REF_COOKIE}=nope`)).toBeNull();
    expect(refTokenFromCookie(`${REF_COOKIE}=%ZZ`)).toBeNull();
    expect(refTokenFromCookie("")).toBeNull();
    expect(refTokenFromCookie(null)).toBeNull();
  });
  it("is httpOnly, secure, lax, and ends with the invite (capped at 30 days)", () => {
    const now = Date.parse("2026-12-15T07:00:00Z");
    const c = refCookie(TOKEN, "2026-12-17T07:00:00Z", now);
    expect(c).toBe(`${REF_COOKIE}=${TOKEN}; Path=/; Max-Age=172800; HttpOnly; Secure; SameSite=Lax`);
    expect(refCookie(TOKEN, "2027-12-17T07:00:00Z", now)).toContain("Max-Age=2592000;");
    expect(refCookie(TOKEN, "2026-12-14T07:00:00Z", now)).toContain("Max-Age=0;");
    expect(refCookie(TOKEN, null, now)).toContain("Max-Age=0;");
    expect(clearRefCookie).toContain("Max-Age=0;");
  });
  it("the landing page carries the referral UTM and no token", () => {
    expect(REF_LANDING).toBe("/apply?utm_source=referral&utm_medium=friend_invite&utm_campaign=vsat_referral");
  });
});

describe("openLink", () => {
  it("passes token + bot, returns only ok + end time", async () => {
    const d = db(() => ({ data: { ok: true, code: "OK", expires_at: "2026-12-17T07:00:00Z" }, error: null }));
    expect(await openLink(d, TOKEN, true)).toEqual({ ok: true, expiresAt: "2026-12-17T07:00:00Z" });
    expect((d as unknown as { rpc: { mock: { calls: unknown[][] } } }).rpc.mock.calls[0]).toEqual(["referral_link_open", { p: { token: TOKEN, bot: true } }]);
  });
  it("a refusal, an error or a throw → not usable", async () => {
    expect(await openLink(db(() => ({ data: { ok: false, code: "EXPIRED" }, error: null })), TOKEN, false)).toEqual({ ok: false, code: "EXPIRED" });
    expect(await openLink(db(() => ({ data: null, error: { code: "42501" } })), TOKEN, false)).toEqual({ ok: false, code: "ERROR" });
    expect(await openLink(db(() => { throw new Error("down"); }), TOKEN, false)).toEqual({ ok: false, code: "ERROR" });
  });
});

describe("fetchReferralCoupon", () => {
  const OK = { ok: true, code: "OK", invite_id: "x", coupon_code: "REFABCD234", amount: 800, discount_type: "flat", expires_at: "2026-12-17T07:00:00Z", referrer_name: "Riya Sharma" };

  it("by code: upper-cased, user id passed, coupon tagged as referral", async () => {
    const d = db(() => ({ data: OK, error: null }));
    const r = await fetchReferralCoupon(d, "u1", { code: " refabcd234 " });
    expect((d as unknown as { rpc: { mock: { calls: unknown[][] } } }).rpc.mock.calls[0]).toEqual(["referral_coupon_for", { p: { user_id: "u1", code: "REFABCD234" } }]);
    expect(r).toEqual({
      ok: true,
      coupon: { code: "REFABCD234", amount: 800, discount_type: "flat", source: REFERRAL_SOURCE },
      referral: { code: "REFABCD234", amount: 800, expiresAt: "2026-12-17T07:00:00Z", referrerName: "Riya Sharma" },
    });
  });

  it("by token", async () => {
    const d = db(() => ({ data: OK, error: null }));
    await fetchReferralCoupon(d, "u1", { token: TOKEN });
    expect((d as unknown as { rpc: { mock: { calls: unknown[][] } } }).rpc.mock.calls[0]).toEqual(["referral_coupon_for", { p: { user_id: "u1", token: TOKEN } }]);
  });

  it("database refusals map to checkout reasons", async () => {
    const cases: [string, string][] = [["NOT_FOUND", "not_found"], ["BAD_REQUEST", "not_found"], ["EXPIRED", "expired"], ["CANCELLED", "inactive"],
      ["USED", "exhausted"], ["NOT_YOURS", "not_yours"], ["SELF", "self"], ["ALREADY_PAID", "already_paid"], ["CLOSED", "closed"], ["WHATEVER", "not_found"]];
    for (const [code, reason] of cases) {
      expect(await fetchReferralCoupon(db(() => ({ data: { ok: false, code }, error: null })), "u1", { code: "REFABCD234" })).toEqual({ ok: false, reason });
    }
  });

  it("an odd answer (no code, bad amount, bad type), an error or a throw is never used as a coupon", async () => {
    for (const data of [{ ...OK, coupon_code: null }, { ...OK, amount: 0 }, { ...OK, amount: "x" }, { ...OK, discount_type: "free" }]) {
      expect(await fetchReferralCoupon(db(() => ({ data, error: null })), "u1", { code: "REFABCD234" })).toEqual({ ok: false, reason: "error" });
    }
    expect(await fetchReferralCoupon(db(() => ({ data: null, error: { code: "42501" } })), "u1", { code: "REFABCD234" })).toEqual({ ok: false, reason: "error" });
    expect(await fetchReferralCoupon(db(() => { throw new Error("x"); }), "u1", { code: "REFABCD234" })).toEqual({ ok: false, reason: "error" });
  });

  it("a blank referrer name becomes null", async () => {
    const r = await fetchReferralCoupon(db(() => ({ data: { ...OK, referrer_name: "" }, error: null })), "u1", { code: "REFABCD234" });
    expect(r.ok && r.referral.referrerName).toBeNull();
  });
});
