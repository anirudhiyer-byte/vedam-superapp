import { describe, expect, it } from "vitest";
import { INVITE_FIELDS, MAX_INVITE_BODY_BYTES, checkInviteForm, cleanName, normaliseEmail, normalisePhone, pickInviteFields, validName } from "./invite-request";

describe("pickInviteFields", () => {
  it("keeps only the three invite fields", () => {
    expect(pickInviteFields({ friend_name: "Rahul", friend_phone: "9876543210", discount: "1000", referrer_id: "x", status: "paid" })).toEqual({ friend_name: "Rahul", friend_phone: "9876543210" });
    expect(INVITE_FIELDS).toEqual(["friend_name", "friend_phone", "friend_email"]);
  });
  it("treats null and empty as absent", () => {
    expect(pickInviteFields({ friend_name: "Rahul", friend_phone: null, friend_email: "" })).toEqual({ friend_name: "Rahul" });
  });
  it("refuses a present field that is not a string", () => {
    expect(pickInviteFields({ friend_name: 5 })).toBeNull();
    expect(pickInviteFields({ friend_name: "Rahul", friend_phone: 9876543210 })).toBeNull();
    expect(pickInviteFields({ friend_name: ["Rahul"] })).toBeNull();
    expect(pickInviteFields({ friend_name: { toString: () => "Rahul" } })).toBeNull();
    expect(pickInviteFields({ friend_name: true })).toBeNull();
  });
  it("refuses oversized values", () => {
    expect(pickInviteFields({ friend_name: "a".repeat(201) })).toBeNull();
    expect(pickInviteFields({ friend_name: "Rahul", friend_phone: "9".repeat(41) })).toBeNull();
    expect(pickInviteFields({ friend_name: "Rahul", friend_email: "a".repeat(321) })).toBeNull();
  });
  it("ignores inherited properties (no prototype tricks)", () => {
    const o = Object.create({ friend_name: "Inherited" }) as Record<string, unknown>;
    o.friend_phone = "9876543210";
    expect(pickInviteFields(o)).toEqual({ friend_phone: "9876543210" });
    expect(pickInviteFields(JSON.parse('{"__proto__":{"friend_name":"x"},"friend_phone":"9876543210"}') as Record<string, unknown>)).toEqual({ friend_phone: "9876543210" });
  });
  it("has a small body limit", () => {
    expect(MAX_INVITE_BODY_BYTES).toBeLessThanOrEqual(4096);
  });
});

describe("validName (same rules as the database)", () => {
  it("accepts real names in any language", () => {
    for (const n of ["Rahul", "Rahul Sharma", "A. Kumar", "Mary-Ann O'Brien", "राहुल शर्मा", "  Rahul   Sharma  ", "S. P. Balasubrahmanyam", "a".repeat(60)]) expect(validName(n), n).toBe(true);
  });
  it("refuses links, digits, symbols and markup", () => {
    for (const n of ["", "   ", "evil.com", "Claim prize at evil.com", "Dr.Rahul", "Rahul 99", "<b>Rahul</b>", "Rahul@home", "http://x", "a/b", "Rahul_S", "50% off", "Rahul & Co", "{name}", "a".repeat(61), "Rahul\nSharma" + "\u0007"]) expect(validName(n), n).toBe(false);
  });
  it("refuses hidden and direction-changing characters", () => {
    for (const cp of [0x200b, 0x200d, 0x200f, 0x202a, 0x202e, 0x2060, 0x2066, 0x2069, 0xfeff, 0x0085]) {
      expect(validName("Ra" + String.fromCharCode(cp) + "hul"), cp.toString(16)).toBe(false);
    }
  });
  it("cleanName trims like the database", () => {
    expect(cleanName("  Rahul \t  Sharma \n")).toBe("Rahul Sharma");
  });
});

describe("normalisePhone", () => {
  it("accepts Indian mobiles in the usual shapes", () => {
    for (const p of ["9876543210", "+91 98765 43210", "919876543210", "09876543210", "98765-43210", "(+91) 9876543210"]) expect(normalisePhone(p), p).toBe("919876543210");
  });
  it("refuses everything else", () => {
    for (const p of ["", "12345", "1234567890", "5876543210", "98765432101", "+1 415 555 2671", "9876543210 ext 1234567890", "abcdefghij"]) expect(normalisePhone(p), p).toBeNull();
  });
});

describe("normaliseEmail", () => {
  it("lower-cases and trims", () => {
    expect(normaliseEmail("  Friend.One+x@Example.CO.in ")).toBe("friend.one+x@example.co.in");
  });
  it("refuses bad addresses", () => {
    for (const e of ["", "x@y", "x@@y.com", "x y@z.com", "x@y.c", "@y.com", "x@.com", "a".repeat(250) + "@y.com", "x@y.com<script>"]) expect(normaliseEmail(e), e).toBeNull();
  });
});

describe("checkInviteForm", () => {
  it("builds the body for a phone invite", () => {
    expect(checkInviteForm(" Rahul  Sharma ", "phone", "+91 98765 43210")).toEqual({ ok: true, body: { friend_name: "Rahul Sharma", friend_phone: "919876543210" } });
  });
  it("builds the body for an e-mail invite", () => {
    expect(checkInviteForm("Rahul", "email", "R@Example.com")).toEqual({ ok: true, body: { friend_name: "Rahul", friend_email: "r@example.com" } });
  });
  it("sends one contact only", () => {
    const r = checkInviteForm("Rahul", "phone", "9876543210");
    expect(r.ok && Object.keys(r.body)).toEqual(["friend_name", "friend_phone"]);
  });
  it("answers with the field and the code", () => {
    expect(checkInviteForm("Rahul 2", "phone", "9876543210")).toEqual({ ok: false, field: "name", code: "BAD_NAME" });
    expect(checkInviteForm("Rahul", "phone", "  ")).toEqual({ ok: false, field: "contact", code: "CONTACT_REQUIRED" });
    expect(checkInviteForm("Rahul", "phone", "12345")).toEqual({ ok: false, field: "contact", code: "BAD_PHONE" });
    expect(checkInviteForm("Rahul", "email", "nope")).toEqual({ ok: false, field: "contact", code: "BAD_EMAIL" });
  });
});
