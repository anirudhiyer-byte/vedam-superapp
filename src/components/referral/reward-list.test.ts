/**
 * Referral · "Your rewards" list and the reward stream: render checks (server render, no browser).
 * Break-it focus: a reward label an admin typed must come out as text, never as markup; the
 * stream is decoration only (hidden from screen readers); no menu means nothing is drawn.
 */
import * as React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { parseRewardMenu, streamItems, type RewardMenu, type StreamItem } from "@/lib/referral/reward-menu";

// The unit-test runner compiles JSX the classic way (React.createElement), while Next.js
// injects React itself. Give the components a global React here, then load them.
(globalThis as unknown as { React: typeof React }).React = React;
const { RewardList } = await import("./reward-list");
const { RewardStream } = await import("./reward-stream");
const { createElement } = React;

const list = (menu: RewardMenu | null) => renderToStaticMarkup(createElement(RewardList, { menu }));
const stream = (items: StreamItem[]) => renderToStaticMarkup(createElement(RewardStream, { items }));
/** visible text of the markup: style blocks and tags out, the five basic entities decoded */
const text = (h: string) =>
  h.replace(/<style>[\s\S]*?<\/style>/g, " ").replace(/<[^>]+>/g, " ").replace(/&#x27;/g, "'").replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&").replace(/\s+/g, " ");

const MENU = parseRewardMenu({
  ok: true, counted_paid: 1,
  slabs: [
    { kind: "each_paid", threshold: null, label: "₹500 Amazon voucher", value: 500, earned: 1 },
    { kind: "paid_milestone", threshold: 3, label: "Claude Pro subscription (1 month)", value: 2000, earned: 0 },
    { kind: "paid_milestone", threshold: 5, label: "OnePlus Nord Buds", value: 5000, earned: 0 },
    { kind: "each_enrolled", threshold: null, label: "Apple iPad A16 or ₹30,000 Amazon gift card", value: 30000, earned: 0 },
  ],
})!;

describe("RewardList", () => {
  it("shows the paid count, the next reward with progress and every reward with its value", () => {
    const t = text(list(MENU));
    expect(t).toContain("Your rewards 1 friend has paid so far");
    expect(t).toMatch(/Next reward Claude Pro subscription \(1 month\) 1 of 3 paid friends 2 to go/);
    expect(t).toMatch(/Every paid friend Amazon voucher 1 earned ₹500/);
    expect(t).toMatch(/3 paid friends Claude Pro subscription \(1 month\) Next · 2 to go ₹2,000/);
    expect(t).toMatch(/5 paid friends OnePlus Nord Buds ₹5,000/);
    expect(t).toMatch(/Every enrolled friend Apple iPad A16 or Amazon gift card Top reward ₹30,000/);
    expect(t).toContain("The Vedam team confirms every reward.");
  });
  it("the progress bar carries its numbers for screen readers", () => {
    const h = list(MENU);
    expect(h).toMatch(/role="progressbar"[^>]*aria-valuemax="3"[^>]*aria-valuenow="1"/);
    expect(h).toContain("width:33%");
  });
  it("no next-reward panel once every milestone is passed", () => {
    const done = parseRewardMenu({ ok: true, counted_paid: 9, slabs: [{ kind: "paid_milestone", threshold: 3, label: "Buds", value: 100, earned: 1 }] })!;
    const t = text(list(done));
    expect(t).not.toContain("Next reward");
    expect(t).toMatch(/3 paid friends Buds Earned ₹100/);
    expect(t).toContain("9 friends have paid so far");
  });
  it("draws nothing without a menu or with an empty one", () => {
    expect(list(null)).toBe("");
    expect(list({ countedPaid: 0, slabs: [] })).toBe("");
  });
  it("renders a reward label as text, never as markup", () => {
    const evil = parseRewardMenu({ ok: true, counted_paid: 0, slabs: [{ kind: "paid_milestone", threshold: 2, label: '<img src=x onerror="alert(1)"><script>alert(2)</script>', value: 10, earned: 0 }] })!;
    const h = list(evil);
    // The label is also inside the progress bar's aria-label, so the words "onerror=" do appear inside a quoted
    // attribute value. That is safe (React writes a typed quote as &quot;, so the value cannot end early). To check
    // for a REAL handler attribute, empty every quoted value first, then look for on…= on a tag.
    const bare = h.replace(/"[^"]*"/g, '""');
    expect(h).not.toMatch(/<img|<script/i);
    expect(bare).not.toMatch(/<[^>]+\son[a-z]+=/i);
    expect(h).toContain("&lt;img src=x onerror=&quot;alert(1)&quot;&gt;");
    expect(h).toContain("aria-label=\"Progress to &lt;img src=x onerror=&quot;alert(1)&quot;&gt;&lt;script&gt;alert(2)&lt;/script&gt;\"");
  });
});

describe("RewardList · product photos (0248)", () => {
  const P = (n: number) => `slabs/63116b7a-bc8c-4f8c-9a97-51801d4746${String(n).padStart(2, "0")}.png`;
  const withPhotos = () => parseRewardMenu({
    ok: true, counted_paid: 1,
    slabs: [
      { kind: "each_paid", threshold: null, label: "₹500 Amazon voucher", value: 500, earned: 1, image: P(1) },
      { kind: "paid_milestone", threshold: 3, label: "Claude Pro subscription (1 month)", value: 2000, earned: 0 },
      { kind: "paid_milestone", threshold: 5, label: "OnePlus Nord Buds", value: 5000, earned: 0, image: P(2) },
      { kind: "paid_milestone", threshold: 10, label: "Bad photo", value: 9000, earned: 0, image: "javascript:alert(1)" },
    ],
  })!;
  it("shows the photo from the project's own bucket URL, decorative (alt=\"\"), and the icon where there is none", () => {
    process.env.NEXT_PUBLIC_SUPABASE_URL = "https://staging-project.supabase.co";
    const h = list(withPhotos());
    const srcs = [...h.matchAll(/<img src="([^"]+)" alt=""/g)].map((x) => x[1]);
    expect(srcs).toEqual([
      `https://staging-project.supabase.co/storage/v1/object/public/referral-rewards/${P(1)}`,
      `https://staging-project.supabase.co/storage/v1/object/public/referral-rewards/${P(2)}`,
    ]);
    expect(h).not.toContain("javascript:");
    expect(text(h)).toMatch(/Every paid friend Amazon voucher 1 earned ₹500/);
  });
  it("keeps the state visible on a photo: tick when earned, lock while locked", () => {
    process.env.NEXT_PUBLIC_SUPABASE_URL = "https://staging-project.supabase.co";
    const h = list(withPhotos());
    const items = h.split("<li").slice(1);
    expect(items[0]).toMatch(/class="rs-seal"[\s\S]*class="rs-tick"/); // earned: the brand seal with its tick on the photo
    expect(items[2]).toMatch(/<img[\s\S]*bg-\[#f1eef6\]/); // locked: lock badge on the photo
    expect(items[1]).not.toContain("<img");         // no photo: the "next" icon tile stays
  });
  it("draws no photo at all without a proper project URL", () => {
    delete process.env.NEXT_PUBLIC_SUPABASE_URL;
    expect(list(withPhotos())).not.toContain("<img");
  });
});

describe("RewardStream", () => {
  const items = streamItems(MENU, 800);
  it("is decoration: hidden from screen readers, no pointer events", () => {
    const h = stream(items);
    expect(h).toMatch(/^<div aria-hidden="true" class="[^"]*pointer-events-none/);
  });
  // One row on every screen keeps the stage about half a laptop screen tall, so the form shows first (owner, 16 Dec 2026).
  it("draws one row, each reward four times so the loop has no seam", () => {
    const h = stream(items);
    expect(h.match(/class="vrs-track"/g)).toHaveLength(1);
    // a row is whole rounds of the rewards (owner, 16 Dec 2026: no reward twice side by side where the copies meet)
    const perRow = items.length * Math.ceil(Math.max(8, items.length) / items.length);
    expect(h.match(/Amazon voucher/g)!.length).toBeGreaterThanOrEqual(4);
    expect(h.match(/rounded-full/g)).toHaveLength(4 * perRow);
    expect(text(h)).toContain("₹800 off for your friend");
  });
  it("the row shows on every screen (none hidden on a phone); motion can be switched off", () => {
    const h = stream(items);
    expect(h).not.toContain("hidden opacity-70 sm:block");
    expect(h).not.toMatch(/sm:h-\[/);
    expect(h).toContain("animation-name:vrs-l");
    expect(h).toContain("prefers-reduced-motion:reduce");
  });
  it("keeps its place but draws no chips (and no styles) without rewards", () => {
    const h = stream([]);
    expect(h).toMatch(/^<div aria-hidden="true"[^>]*><\/div>$/);
  });
  it("renders chip text as text, never as markup", () => {
    const h = stream([{ value: "<b>₹1</b>", name: '<img src=x onerror="alert(1)">' }]);
    expect(h).not.toMatch(/<img|<b>|<[^>]+\sonerror=/i);
    expect(h).toContain("&lt;img src=x onerror=&quot;alert(1)&quot;&gt;");
  });
});
