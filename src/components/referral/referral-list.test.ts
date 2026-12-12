/**
 * Referral · "My referrals" list: render checks (server render, no browser).
 * Break-it focus: text typed by a referrer (a friend's name) and text from the database
 * must come out as text, never as markup.
 */
import * as React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { parseMyInvites, type MyInvites } from "@/lib/referral/view";

// The unit-test runner compiles JSX the classic way (React.createElement), while Next.js
// injects React itself. Give the components a global React here, then load them.
(globalThis as unknown as { React: typeof React }).React = React;
const { Referrals } = await import("./referral-list");
const { createElement } = React;

const NOW = Date.parse("2026-12-12T18:00:00Z");
const ID = (n: number) => `63116b7a-bc8c-4f8c-9a97-51801d4746${String(n).padStart(2, "0")}`;
const html = (list: MyInvites | null) => renderToStaticMarkup(createElement(Referrals, { list, now: NOW }));
/** visible text of the markup: tags out, the five basic entities decoded */
const text = (h: string) =>
  h.replace(/<[^>]+>/g, " ").replace(/&#x27;/g, "'").replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&").replace(/\s+/g, " ");

const LIST = parseMyInvites({
  ok: true,
  totals: { referred: 4, live: 1, signed_up: 0, paid: 1, enrolled: 1, expired: 1 },
  invites: [
    { id: ID(1), friend_name: "Asha Rao", contact: "********10", status: "sent", expires_at: "2026-12-14T17:59:00Z", created_at: "2026-12-12T17:59:00Z" },
    { id: ID(2), friend_name: "Bala K", contact: "b***@***.com", status: "paid", expires_at: "2026-12-13T00:00:00Z", created_at: "2026-12-11T00:00:00Z" },
    { id: ID(3), friend_name: "Chitra", contact: "********12", status: "created", expires_at: "2026-12-12T17:00:00Z", created_at: "2026-12-10T17:00:00Z" },
    { id: ID(4), friend_name: "Dev", contact: "********13", status: "enrolled", expires_at: "2026-12-01T00:00:00Z", created_at: "2026-11-29T00:00:00Z" },
  ],
  rewards: [{ label: "₹500 Amazon voucher", status: "approved", earned_at: "2026-12-12T10:00:00Z" }],
})!;

describe("Referrals list", () => {
  it("shows totals, each friend, the masked contact, the status and the time left", () => {
    const t = text(html(LIST));
    expect(t).toContain("Referred 4");
    expect(t).toContain("Paid 1");
    expect(t).toContain("Enrolled 1");
    expect(t).toMatch(/Asha Rao \*{8}10 · 1d 23h left Sent/);
    expect(t).toMatch(/Bala K b\*\*\*@\*\*\*\.com Paid/);
    expect(t).toMatch(/Dev \*{8}13 Enrolled/);
    expect(t).toContain("₹500 Amazon voucher Approved");
  });
  it("shows an open invite whose time has passed as Expired, with no countdown", () => {
    const t = text(html(LIST));
    expect(t).toMatch(/Chitra \*{8}12 Expired/);
    expect(t).not.toMatch(/Chitra[^A-Z]*left/);
  });
  it("never shows a paid or enrolled invite as expired, however old", () => {
    const t = text(html(LIST));
    expect(t).not.toMatch(/Dev \*{8}13 Expired/);
    expect(t).not.toMatch(/Bala K [^ ]+ Expired/);
  });
  it("renders a friend's name and a reward label as text, never as markup", () => {
    const evil = parseMyInvites({
      ok: true, totals: {},
      invites: [{ id: ID(9), friend_name: '<img src=x onerror="alert(1)"><script>alert(2)</script>', contact: '"><svg onload=alert(3)>', status: "sent", expires_at: "2026-12-14T18:00:00Z", created_at: "2026-12-12T18:00:00Z" }],
      rewards: [{ label: "<b onmouseover=alert(4)>Gift</b>", status: "earned", earned_at: null }],
    })!;
    const h = html(evil);
    // none of the injected elements or handlers exists as real markup (the page's own icons are <svg xmlns=…>)
    expect(h).not.toMatch(/<img|<script|<svg onload|<b[ >]|<[^>]+\son(error|load|mouseover)=/i);
    expect(h).toContain("&quot;&gt;&lt;svg onload=alert(3)&gt;");
    expect(h).toContain("&lt;img src=x onerror=&quot;alert(1)&quot;&gt;");
    expect(h).toContain("&lt;b onmouseover=alert(4)&gt;Gift&lt;/b&gt;");
  });
  it("has an empty state and hides the rewards block when there are none", () => {
    const t = text(html(parseMyInvites({ ok: true, totals: {}, invites: [], rewards: [] })!));
    expect(t).toContain("No referrals yet");
    expect(t).not.toContain("My rewards");
  });
  it("says so when the list could not be loaded", () => {
    expect(text(html(null))).toContain("couldn't load your referrals");
  });
});
