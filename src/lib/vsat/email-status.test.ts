import { describe, expect, it } from "vitest";
import { emailStatus, verifiedLoginEmail } from "./email-status";

const confirmed = "2026-12-10T10:00:00Z";

describe("emailStatus", () => {
  it("phone-OTP sign-up with no login email is not verified; shows the application email", () => {
    expect(emailStatus({ email: null, email_confirmed_at: null }, "a@x.com")).toEqual({ email: "a@x.com", verified: false });
  });
  it("confirmed login email equal to the application email (any case) is verified", () => {
    expect(emailStatus({ email: "A@X.com", email_confirmed_at: confirmed }, " a@x.com ")).toEqual({ email: "a@x.com", verified: true });
  });
  it("a confirmed login email that differs from the application email is not verified", () => {
    expect(emailStatus({ email: "b@x.com", email_confirmed_at: confirmed }, "a@x.com").verified).toBe(false);
  });
  it("an email change still waiting for its code is not verified", () => {
    expect(emailStatus({ email: "a@x.com", email_confirmed_at: confirmed, new_email: "c@x.com" }, "a@x.com").verified).toBe(false);
  });
  it("an unconfirmed login email is not verified", () => {
    expect(emailStatus({ email: "a@x.com", email_confirmed_at: null }, "a@x.com").verified).toBe(false);
  });
  it("no application email falls back to the login email for display", () => {
    expect(emailStatus({ email: "a@x.com", email_confirmed_at: null }, null)).toEqual({ email: "a@x.com", verified: false });
  });
});

describe("verifiedLoginEmail", () => {
  it("returns the confirmed login email", () => {
    expect(verifiedLoginEmail({ email: " a@x.com ", email_confirmed_at: confirmed })).toBe("a@x.com");
  });
  it("returns null without a confirmed email, or while a change waits for its code", () => {
    expect(verifiedLoginEmail({ email: "a@x.com", email_confirmed_at: null })).toBeNull();
    expect(verifiedLoginEmail({ email: null, email_confirmed_at: confirmed })).toBeNull();
    expect(verifiedLoginEmail({ email: "a@x.com", email_confirmed_at: confirmed, new_email: "b@x.com" })).toBeNull();
  });
});
