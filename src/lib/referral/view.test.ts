import { describe, expect, it } from "vitest";
import { canRefer, invitesLeft, isLive, parseMyInvites, parseMyStatus, rewardLabel, rupees, statusLabel, timeLeft, validityText, INVITE_STATUSES } from "./view";

const STATUS = { ok: true, live: true, eligible: true, kind: "applicant", blocked: false, my_code: "VE6WVQV4", valid_hours: 48, friend_discount: 900, daily_cap: 10, invites_today: 4, live_cap: 20, live_invites: 3 };
const ID = "63116b7a-bc8c-4f8c-9a97-51801d4746aa";

describe("parseMyStatus", () => {
  it("reads the database answer", () => {
    expect(parseMyStatus(STATUS)).toEqual({ live: true, eligible: true, kind: "applicant", blocked: false, validHours: 48, friendDiscount: 900, dailyCap: 10, invitesToday: 4, liveCap: 20, liveInvites: 3 });
  });
  it("is null for anything that is not an ok answer", () => {
    for (const b of [null, undefined, "x", [], {}, { ok: false, code: "NOT_LOGGED_IN" }, { ok: "true" }]) expect(parseMyStatus(b)).toBeNull();
  });
  it("never trusts odd values: flags must be exactly true, numbers must be whole and sane", () => {
    const s = parseMyStatus({ ok: true, live: "yes", eligible: 1, kind: "admin", blocked: "false", valid_hours: -5, friend_discount: "1e9", daily_cap: 3.5, invites_today: null, live_cap: 99999, live_invites: {} });
    expect(s).toEqual({ live: false, eligible: false, kind: null, blocked: false, validHours: 0, friendDiscount: 0, dailyCap: 0, invitesToday: 0, liveCap: 0, liveInvites: 0 });
  });
});

describe("canRefer / invitesLeft", () => {
  const s = parseMyStatus(STATUS)!;
  it("needs live + eligible + not blocked", () => {
    expect(canRefer(s)).toBe(true);
    expect(canRefer(null)).toBe(false);
    expect(canRefer({ ...s, live: false })).toBe(false);
    expect(canRefer({ ...s, eligible: false })).toBe(false);
    expect(canRefer({ ...s, blocked: true })).toBe(false);
  });
  it("is the smaller of today's cap and the open-invite cap, never below zero", () => {
    expect(invitesLeft(s)).toBe(6);
    expect(invitesLeft({ ...s, liveInvites: 18 })).toBe(2);
    expect(invitesLeft({ ...s, invitesToday: 12 })).toBe(0);
  });
});

describe("parseMyInvites", () => {
  const row = (o: Record<string, unknown> = {}) => ({ id: ID, friend_name: "Friend One", contact: "********01", status: "sent", expires_at: "2026-12-14T18:00:00Z", created_at: "2026-12-12T18:00:00Z", ...o });
  it("reads totals, invites and rewards", () => {
    const v = parseMyInvites({
      ok: true,
      totals: { referred: 3, live: 1, signed_up: 1, paid: 1, enrolled: 0, expired: 1 },
      invites: [row()],
      rewards: [{ label: "₹500 Amazon voucher", status: "earned", earned_at: "2026-12-12T18:00:00Z", sent_at: null }],
    });
    expect(v?.totals).toEqual({ referred: 3, live: 1, signedUp: 1, paid: 1, enrolled: 0, expired: 1 });
    expect(v?.invites).toEqual([{ id: ID, friendName: "Friend One", contact: "********01", status: "sent", expiresAt: "2026-12-14T18:00:00Z", createdAt: "2026-12-12T18:00:00Z" }]);
    expect(v?.rewards).toEqual([{ label: "₹500 Amazon voucher", status: "earned", earnedAt: "2026-12-12T18:00:00Z" }]);
  });
  it("is null when the answer is not ok", () => {
    for (const b of [null, [], {}, { ok: false, code: "NOT_LOGGED_IN" }]) expect(parseMyInvites(b)).toBeNull();
  });
  it("drops rows it does not understand instead of showing them", () => {
    const v = parseMyInvites({ ok: true, totals: null, invites: [row({ id: "nope" }), row({ status: "hacked" }), "x", null, row({ status: "paid" })], rewards: [{ label: "", status: "earned" }, { label: "Gift", status: "cancelled" }, 5] });
    expect(v?.invites.map((i) => i.status)).toEqual(["paid"]);
    expect(v?.rewards).toEqual([]);
    expect(v?.totals).toEqual({ referred: 0, live: 0, signedUp: 0, paid: 0, enrolled: 0, expired: 0 });
  });
  it("keeps text as text (markup is not interpreted here; React escapes it) and caps its length", () => {
    const v = parseMyInvites({ ok: true, totals: {}, invites: [row({ friend_name: "<img src=x onerror=alert(1)>" + "a".repeat(200), contact: 12345, expires_at: "not a date" })], rewards: [] });
    expect(v?.invites[0].friendName.length).toBe(80);
    expect(v?.invites[0].contact).toBe("");
    expect(v?.invites[0].expiresAt).toBeNull();
  });
  it("reads at most 200 invites", () => {
    const many = Array.from({ length: 500 }, () => row());
    expect(parseMyInvites({ ok: true, totals: {}, invites: many, rewards: [] })?.invites.length).toBe(200);
  });
});

describe("labels", () => {
  it("has a label for every status; only open invites are live", () => {
    for (const s of INVITE_STATUSES) expect(statusLabel(s).text.length).toBeGreaterThan(2);
    expect(INVITE_STATUSES.filter(isLive)).toEqual(["created", "sent", "opened", "signed_up"]);
    expect(statusLabel("created").text).toBe("Sending");
    expect(statusLabel("paid").tone).toBe("good");
    expect(statusLabel("expired").tone).toBe("muted");
  });
  it("names reward steps in plain words", () => {
    expect([rewardLabel("earned"), rewardLabel("approved"), rewardLabel("sent")]).toEqual(["Being checked", "Approved", "Sent to you"]);
  });
});

describe("timeLeft", () => {
  const now = Date.parse("2026-12-12T18:00:00Z");
  it("counts down in days, hours and minutes", () => {
    expect(timeLeft("2026-12-14T18:00:00Z", now)).toBe("2d 0h left");
    expect(timeLeft("2026-12-14T17:59:00Z", now)).toBe("1d 23h left");
    expect(timeLeft("2026-12-12T23:12:00Z", now)).toBe("5h 12m left");
    expect(timeLeft("2026-12-12T18:12:30Z", now)).toBe("12m left");
    expect(timeLeft("2026-12-12T18:00:30Z", now)).toBe("less than a minute left");
  });
  it("is null once it has ended, or for a bad date", () => {
    expect(timeLeft("2026-12-12T18:00:00Z", now)).toBeNull();
    expect(timeLeft("2026-12-12T17:00:00Z", now)).toBeNull();
    expect(timeLeft(null, now)).toBeNull();
    expect(timeLeft("soon", now)).toBeNull();
  });
});

describe("validityText / rupees", () => {
  it("words the validity", () => {
    expect([validityText(1), validityText(24), validityText(48), validityText(72), validityText(100)]).toEqual(["1 hour", "24 hours", "48 hours", "3 days", "100 hours"]);
  });
  it("formats rupees in Indian grouping", () => {
    expect([rupees(900), rupees(30000), rupees(100000)]).toEqual(["₹900", "₹30,000", "₹1,00,000"]);
  });
});

describe("not_sent (0235)", () => {
  it("reads a never-delivered invite as 'Not sent', not live", () => {
    const v = parseMyInvites({ ok: true, totals: {}, invites: [{ id: "63116b7a-bc8c-4f8c-9a97-51801d4746aa", friend_name: "Rahul", contact: "98******10", status: "not_sent", expires_at: null, created_at: null }], rewards: [] });
    expect(v?.invites[0].status).toBe("not_sent");
    expect(statusLabel("not_sent")).toEqual({ text: "Not sent", tone: "muted" });
    expect(isLive("not_sent")).toBe(false);
  });
});
