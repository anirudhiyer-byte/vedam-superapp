/**
 * Referral page · one-time celebrations in plain CSS (celebrate.tsx + globals.css). Server render, no browser.
 * Checks: the plain icon is always in the markup (so nothing depends on the animation), nothing animated is sent from
 * the server, the CSS ends every animation on the static look, and reduce-motion switches every animation off.
 */
import * as React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { parseRewardMenu } from "@/lib/referral/reward-menu";

(globalThis as unknown as { React: typeof React }).React = React;
const { SentTick, EarnedTick, DOTS, reducedMotion } = await import("./celebrate");
const { RewardList } = await import("./reward-list");
const { createElement } = React;
// children go in as the third argument (lint rule); the props type alone would ask for them inside the props object
const el = createElement as (type: unknown, props: Record<string, unknown> | null, ...children: React.ReactNode[]) => React.ReactElement;

const CSS = readFileSync(join(__dirname, "../../app/globals.css"), "utf8");
/** the body of one @keyframes rule: a one-line rule, or lines up to the "}" that stands alone on its line */
const block = (name: string) => {
  const lines = CSS.split("\n");
  const i = lines.findIndex((l) => l.startsWith(`@keyframes ${name} {`));
  if (i < 0) return "";
  const head = lines[i].slice(`@keyframes ${name} {`.length);
  if (head.trim()) return head.replace(/\}\s*$/, "");
  const j = lines.findIndex((l, k) => k > i && l === "}");
  return lines.slice(i + 1, j).join("\n");
};
/** the declarations at the last keyframe ("100%" or "to") */
const lastStop = (name: string) => block(name).match(/(?:100%|to) \{([^}]*)\}/)?.[1] ?? "";

describe("SentTick", () => {
  it("wraps the page's own icon; the icon is in the markup, nothing else", () => {
    const h = renderToStaticMarkup(el(SentTick, { className: "mt-0.5" }, createElement("svg", { "data-icon": "check" })));
    expect(h).toBe('<span class="ref-sent inline-grid shrink-0 mt-0.5"><svg data-icon="check"></svg></span>');
  });
});

describe("EarnedTick (server render)", () => {
  const badge = createElement("b", null, "badge");
  it.each([true, false])("fresh=%s: the plain badge only; the burst and the play class come later, in the browser", (fresh) => {
    const h = renderToStaticMarkup(el(EarnedTick, { fresh }, badge));
    expect(h).toBe('<span class="relative grid"><span class="ref-earn-badge relative grid"><b>badge</b></span></span>');
  });
  it("on the server there is no window: reduced motion reads false and nothing throws", () => {
    expect(reducedMotion()).toBe(false);
  });
});

describe("the burst dots", () => {
  it("8 dots, every 45° from 22.5°, two sizes, the four brand colours", () => {
    expect(DOTS.map((d) => d.angle)).toEqual(["22.5deg", "67.5deg", "112.5deg", "157.5deg", "202.5deg", "247.5deg", "292.5deg", "337.5deg"]);
    expect(new Set(DOTS.map((d) => d.size))).toEqual(new Set(["4px", "3px"]));
    expect(new Set(DOTS.map((d) => d.color))).toEqual(new Set(["#f97d03", "#8a18ff", "#00b8cc", "#1f9d57"]));
  });
});

describe("globals.css · the celebrations", () => {
  it("every animation ends on the static look", () => {
    expect(block("ref-draw")).toMatch(/to \{ stroke-dashoffset: 0; \}/);
    expect(block("ref-pop")).toMatch(/100% \{ transform: scale\(1\); \}/);
    expect(lastStop("ref-ring")).toMatch(/opacity: 0;/);
    expect(lastStop("ref-dot-fade")).toMatch(/opacity: 0;/);
  });
  it("the burst pieces rest invisible, so without animation only the badge shows", () => {
    expect(CSS).toMatch(/\.ref-earn-ring \{[^}]*opacity: 0;/);
    expect(CSS).toMatch(/\.ref-earn-dot > span \{[^}]*opacity: 0;/);
  });
  it("no keyframe stop is written twice (browsers differ on merging those)", () => {
    for (const name of ["ref-draw", "ref-pop", "ref-ring", "ref-dot-move", "ref-dot-fade"]) {
      const stops = [...block(name).matchAll(/([0-9.%a-z, ]+)\{/g)].flatMap((m) => m[1].split(",").map((x) => x.trim()).filter(Boolean));
      expect(stops.length, name).toBeGreaterThan(1);
      expect(new Set(stops).size, `${name}: ${stops.join(" ")}`).toBe(stops.length);
    }
  });
  it("reduce motion switches off every animated piece", () => {
    const rm = CSS.match(/@media \(prefers-reduced-motion: reduce\) \{\s*(\.ref-sent[^{]*)\{ animation: none; \}/)?.[1] ?? "";
    for (const sel of [".ref-sent circle", ".ref-sent path", ".ref-earn-badge", ".ref-earn-badge path", ".ref-earn-ring", ".ref-earn-dot", ".ref-earn-dot > span"]) {
      expect(rm, sel).toContain(sel);
    }
  });
  it("is plain CSS: no url(), no @import, nothing loaded from anywhere", () => {
    const ours = CSS.slice(CSS.indexOf("Referral page · one-time celebrations"));
    expect(ours).not.toMatch(/url\(|@import|https?:/);
  });
});

describe("RewardList · the earned badge", () => {
  // photos only render with a real https Supabase URL (rewardImageUrl); set it for this render only
  const withUrl = <T,>(f: () => T): T => {
    const old = process.env.NEXT_PUBLIC_SUPABASE_URL;
    process.env.NEXT_PUBLIC_SUPABASE_URL = "https://staging-project.supabase.co";
    try { return f(); } finally { if (old === undefined) delete process.env.NEXT_PUBLIC_SUPABASE_URL; else process.env.NEXT_PUBLIC_SUPABASE_URL = old; }
  };
  const photo = "slabs/0b1c2d3e-4f50-4617-8899-aabbccddeeff.png";
  const html = (unseen?: number) => withUrl(() => renderToStaticMarkup(createElement(RewardList, {
    menu: parseRewardMenu({ ok: true, counted_paid: 1, slabs: [{ kind: "each_paid", threshold: null, label: "Voucher", value: 500, earned: 1, image: photo, ...(unseen ? { unseen } : {}) }] }),
    onSeen: () => { throw new Error("onSeen must not run during a server render"); },
  })));
  it("a fresh and an already-shown earned reward look the same in the server markup (the plain badge)", () => {
    expect(html(1)).toBe(html());
    expect(html(1)).toContain("ref-earn-badge");
    expect(html(1)).not.toMatch(/ref-earn-play|ref-earn-burst/);
  });
});
