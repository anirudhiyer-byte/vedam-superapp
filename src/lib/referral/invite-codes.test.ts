import { describe, expect, it } from "vitest";
import { INVITE_CODES, inviteField, inviteMessage, inviteStatus, parseInviteResult, type InviteFailCode } from "./invite-codes";

const ID = "63116b7a-bc8c-4f8c-9a97-51801d4746aa";
const EXP = "2026-12-14T18:00:39.715826+00:00";

describe("parseInviteResult", () => {
  it("reads the database's OK answer", () => {
    expect(parseInviteResult({ ok: true, code: "OK", invite_id: ID, expires_at: EXP, discount: 900 })).toEqual({
      ok: true, code: "OK", inviteId: ID, expiresAt: "2026-12-14T18:00:39.715Z", discount: 900,
    });
  });
  it("reads our route's OK answer (camelCase) the same way", () => {
    const r = parseInviteResult({ ok: true, code: "OK", inviteId: ID, expiresAt: "2026-12-14T18:00:39.715Z", discount: "900" });
    expect(r).toEqual({ ok: true, code: "OK", inviteId: ID, expiresAt: "2026-12-14T18:00:39.715Z", discount: 900 });
  });
  it("never passes a link token or coupon code through", () => {
    const r = parseInviteResult({ ok: true, code: "OK", invite_id: ID, expires_at: EXP, discount: 900, token: "secret", coupon_code: "REFABCDEFG" });
    expect(Object.keys(r).sort()).toEqual(["code", "discount", "expiresAt", "inviteId", "ok"]);
  });
  it("reads every known refusal", () => {
    for (const code of INVITE_CODES.filter((c) => c !== "OK")) {
      expect(parseInviteResult({ ok: false, code })).toEqual({ ok: false, code });
    }
  });
  it("turns anything unexpected into SERVER", () => {
    const bad: unknown[] = [
      null, undefined, "OK", 1, [], {},
      { ok: true }, { ok: true, code: "OK" },
      { ok: true, code: "OK", invite_id: "not-a-uuid", expires_at: EXP, discount: 900 },
      { ok: true, code: "OK", invite_id: ID, expires_at: "soon", discount: 900 },
      { ok: true, code: "OK", invite_id: ID, expires_at: EXP, discount: 0 },
      { ok: true, code: "OK", invite_id: ID, expires_at: EXP, discount: "lots" },
      { ok: true, code: "FRIEND_NOT_NEW" },
      { ok: false, code: "OK" },
      { ok: false, code: "MADE_UP" },
      { ok: false, code: "<script>alert(1)</script>" },
      { ok: "false", code: "BAD_NAME" },
      { ok: false },
    ];
    for (const b of bad) expect(parseInviteResult(b)).toEqual({ ok: false, code: "SERVER" });
  });
});

describe("inviteStatus", () => {
  it("maps transport problems to their HTTP status and business answers to 200", () => {
    const s = (code: InviteFailCode) => inviteStatus({ ok: false, code });
    expect(inviteStatus({ ok: true, code: "OK", inviteId: ID, expiresAt: EXP, discount: 900 })).toBe(200);
    expect(s("NOT_LOGGED_IN")).toBe(401);
    expect(s("FORBIDDEN")).toBe(403);
    expect(s("RATE_LIMITED")).toBe(429);
    expect(s("INVALID")).toBe(400);
    expect(s("UNAVAILABLE")).toBe(503);
    expect(s("SERVER")).toBe(500);
    for (const c of ["FRIEND_NOT_NEW", "DAILY_LIMIT", "LIVE_LIMIT", "RESEND_LIMIT", "BAD_NAME", "BAD_PHONE", "BAD_EMAIL", "SELF_REFERRAL", "BLOCKED", "NOT_ELIGIBLE", "REFERRAL_OFF", "BAD_REQUEST", "CONTACT_REQUIRED"] as const) {
      expect(s(c)).toBe(200);
    }
  });
});

describe("inviteMessage / inviteField", () => {
  it("has a plain line for every refusal, with no code names or markup in it", () => {
    for (const code of INVITE_CODES.filter((c): c is InviteFailCode => c !== "OK")) {
      const m = inviteMessage(code);
      expect(m.length).toBeGreaterThan(10);
      expect(m).not.toMatch(/[<>{}_]/);
      expect(m).not.toContain(code);
    }
  });
  it("does not tell a refused account why (off / not eligible / blocked read the same)", () => {
    expect(inviteMessage("BLOCKED")).toBe(inviteMessage("NOT_ELIGIBLE"));
    expect(inviteMessage("BLOCKED")).toBe(inviteMessage("REFERRAL_OFF"));
  });
  it("explains a refused friend by the 0234 rule (already paid, or already invited), not 'already registered'", () => {
    const m = inviteMessage("FRIEND_NOT_NEW");
    expect(m).toMatch(/paid for the VSAT/);
    expect(m).toMatch(/already have an invite/);
    expect(m).not.toMatch(/registered/i);
  });
  it("puts each refusal under the right field", () => {
    expect(inviteField("BAD_NAME")).toBe("name");
    for (const c of ["BAD_PHONE", "BAD_EMAIL", "CONTACT_REQUIRED", "SELF_REFERRAL", "FRIEND_NOT_NEW", "RESEND_LIMIT"] as const) expect(inviteField(c)).toBe("contact");
    for (const c of ["DAILY_LIMIT", "LIVE_LIMIT", "RATE_LIMITED", "SERVER", "NOT_LOGGED_IN"] as const) expect(inviteField(c)).toBeNull();
  });
});
