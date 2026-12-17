/**
 * Referral page · the brand seal celebrations (celebrate.tsx + globals.css). Server render, no browser.
 * Checks: the resting seal has nothing animated in it, a playing seal has every piece, a fresh reward waits hidden,
 * ids never clash between two seals, the CSS ends every animation on the resting look, and reduce-motion turns it off.
 */
import * as React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { parseRewardMenu } from "@/lib/referral/reward-menu";
import { SEAL_MORPH, SEAL_REST } from "@/lib/referral/seal-path";

(globalThis as unknown as { React: typeof React }).React = React;
const { Seal, SentTick, EarnedTick, CONFETTI, reducedMotion } = await import("./celebrate");
const { RewardList } = await import("./reward-list");
const { createElement } = React;
const html = (el: React.ReactElement) => renderToStaticMarkup(el);

describe("Seal", () => {
  it("at rest: the wavy violet seal and the orange tick, nothing animated, hidden from screen readers", () => {
    const h = html(createElement(Seal, { size: 22, play: false }));
    expect(h).toMatch(/^<span class="rs-seal" style="width:22px;height:22px"><svg viewBox="0 0 100 100" aria-hidden="true" focusable="false">/);
    expect(h).toContain(`d="${SEAL_REST}"`);
    expect(h).toContain('class="rs-tick"');
    expect(h).toMatch(/stop-color="#8A18FF"/);
    expect(h).not.toMatch(/rs-play|rs-fx|<animate|rs-sheen|rs-rip|rs-cf/);
  });
  it("playing: spring class, edge morph (started by script), sheen and ripples; confetti only with burst", () => {
    const h = html(createElement(Seal, { size: 22, play: true, ripples: 2 }));
    expect(h).toContain('class="rs-seal rs-play"');
    expect(h).toContain(`values="${SEAL_MORPH}"`);
    expect(h).toContain('begin="indefinite"');
    expect(h).toContain('class="rs-sheen"');
    expect(h.match(/class="rs-rip"/g)).toHaveLength(2);
    expect(h).not.toContain("rs-cf");
    const b = html(createElement(Seal, { size: 22, play: true, burst: true }));
    expect(b.match(/class="rs-cf"/g)).toHaveLength(10);
    expect(b.match(/<rect x="-6"[^>]*fill="#F97D03"/g)).toHaveLength(5);
    expect(b.match(/<circle r="[\d.]+" fill="#8A18FF"/g)).toHaveLength(5);
  });
  it("wait: a fresh badge not on screen yet is hidden (class only; the CSS keeps it at scale 0)", () => {
    expect(html(createElement(Seal, { size: 22, play: false, wait: true }))).toMatch(/^<span class="rs-seal rs-wait"/);
    expect(html(createElement(Seal, { size: 22, play: true, wait: true }))).toMatch(/^<span class="rs-seal rs-play"/);
  });
  it("ringed: a white ring round the edge (it sits on the photo)", () => {
    expect(html(createElement(Seal, { size: 22, play: false, ringed: true }))).toMatch(/stroke="#fff" stroke-width="8" paint-order="stroke"/);
  });
  it("two seals on one page never share an id (gradient, blur, clip)", () => {
    const h = html(createElement("div", null, createElement(Seal, { size: 22, play: true }), createElement(Seal, { size: 22, play: true })));
    const ids = [...h.matchAll(/ id="([^"]+)"/g)].map((m) => m[1]);
    expect(ids.length).toBe(8);
    expect(new Set(ids).size).toBe(ids.length);
    for (const id of ids) expect(h).toContain(`url(#${id})`);
  });
});

describe("SentTick / EarnedTick (server render)", () => {
  it("SentTick plays as soon as it appears (no window on the server = no reduce-motion)", () => {
    expect(reducedMotion()).toBe(false);
    expect(html(createElement(SentTick, { className: "mt-px" }))).toMatch(/^<span class="rs-seal rs-play mt-px" style="width:18px;height:18px">/);
  });
  it("EarnedTick: a fresh reward waits hidden until it is on screen; an old one is the plain seal", () => {
    expect(html(createElement(EarnedTick, { fresh: true }))).toMatch(/^<span class="grid"><span class="rs-seal rs-wait"/);
    expect(html(createElement(EarnedTick, { fresh: false }))).toMatch(/^<span class="grid"><span class="rs-seal" /);
  });
  it("confetti: 10 pieces round the seal, 5 orange rhomboids and 5 violet dots", () => {
    expect(new Set(CONFETTI.map((c) => c.angle)).size).toBe(10);
    expect(CONFETTI.filter((c) => c.kind === "rhombus")).toHaveLength(5);
  });
});

const CSS = readFileSync(join(__dirname, "../../app/globals.css"), "utf8");
const OURS = CSS.slice(CSS.indexOf("Referral page · brand seal"));
const kf = (name: string) => OURS.match(new RegExp(`@keyframes ${name} \\{([^\\n]*)\\}\\s*$`, "m"))?.[1]
  ?? OURS.match(new RegExp(`@keyframes ${name} \\{\\n([\\s\\S]*?)\\n\\}`))?.[1] ?? "";

describe("globals.css · brand seal", () => {
  it("every animation ends on the resting look", () => {
    expect(kf("rs-pop")).toMatch(/to \{ scale: 1; \}/);
    expect(kf("rs-turn")).toMatch(/to \{ rotate: 0deg; \}/);
    expect(kf("rs-glow")).toMatch(/100% \{ opacity: \.22; \}/);
    expect(OURS).toMatch(/\.rs-glow \{ opacity: \.22; \}/);
    expect(kf("rs-draw")).toMatch(/to \{ stroke-dashoffset: 0; \}/);
    expect(kf("rs-rip")).toMatch(/100% \{ opacity: 0;/);
    expect(kf("rs-cf-fade")).toMatch(/100% \{ opacity: 0;/);
  });
  it("no keyframe stop is written twice", () => {
    for (const name of ["rs-pop", "rs-turn", "rs-glow", "rs-draw", "rs-tick-pop", "rs-sheen", "rs-rip", "rs-cf-move", "rs-cf-fade"]) {
      const body = kf(name);
      const stops = [...body.matchAll(/(?:^|\})\s*([0-9.%a-z, ]+)\{/g)].flatMap((m) => m[1].split(",").map((x) => x.trim()).filter(Boolean));
      expect(stops.length, name).toBeGreaterThan(1);
      expect(new Set(stops).size, `${name}: ${stops.join(" ")}`).toBe(stops.length);
    }
  });
  it("a waiting badge is hidden, and reduce motion turns every animation off and shows it", () => {
    expect(OURS).toMatch(/\.rs-wait \.rs-body, \.rs-wait \.rs-tick \{ scale: 0; \}/);
    expect(OURS).toMatch(/@media \(prefers-reduced-motion: reduce\) \{\s*\.rs-seal \*, \.rs-seal \*::before, \.rs-seal \*::after \{ animation: none !important; \}\s*\.rs-wait \.rs-body, \.rs-wait \.rs-tick \{ scale: 1; \}/);
  });
  it("is plain CSS: no url(), no @import, nothing loaded from anywhere", () => {
    expect(OURS).not.toMatch(/url\(|@import|https?:/);
  });
});

describe("RewardList · the earned badge", () => {
  const photo = "slabs/0b1c2d3e-4f50-4617-8899-aabbccddeeff.png";
  const withUrl = <T,>(f: () => T): T => {
    const old = process.env.NEXT_PUBLIC_SUPABASE_URL;
    process.env.NEXT_PUBLIC_SUPABASE_URL = "https://staging-project.supabase.co";
    try { return f(); } finally { if (old === undefined) delete process.env.NEXT_PUBLIC_SUPABASE_URL; else process.env.NEXT_PUBLIC_SUPABASE_URL = old; }
  };
  const list = (unseen?: number) => withUrl(() => html(createElement(RewardList, {
    menu: parseRewardMenu({ ok: true, counted_paid: 1, slabs: [{ kind: "each_paid", threshold: null, label: "Voucher", value: 500, earned: 1, image: photo, ...(unseen ? { unseen } : {}) }] }),
    onSeen: () => { throw new Error("onSeen must not run during a server render"); },
  })));
  it("an earned photo carries the seal; a fresh one waits hidden for its moment, an old one is shown plain", () => {
    expect(list()).toMatch(/class="rs-seal"[\s\S]*class="rs-tick"/);
    expect(list()).not.toContain("rs-wait");
    expect(list(1)).toContain("rs-seal rs-wait");
    expect(list(1)).not.toMatch(/rs-play|rs-cf/);
  });
});
