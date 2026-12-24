import * as React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { ThankYou } from "./talk-to-counsellor";

// the components are compiled with the classic JSX runtime in vitest (same as celebrate.test.ts)
(globalThis as unknown as { React: typeof React }).React = React;
const { createElement } = React;

const html = (waiting: boolean) => renderToStaticMarkup(createElement(ThankYou, { waiting }));

describe("Talk to your Counsellor · end screen", () => {
  it("just sent: the brand seal plays once with its tick, sheen, ripples and confetti", () => {
    const h = html(false);
    expect(h).toContain("Thank you! A counsellor will give you a call back.");
    expect(h).toMatch(/class="rs-seal rs-play"/);
    expect(h).toMatch(/class="rs-tick"/);
    expect(h).toMatch(/class="rs-sheen"/);
    expect((h.match(/class="rs-rip"/g) ?? []).length).toBe(2);
    expect((h.match(/class="rs-cf"/g) ?? []).length).toBe(10);
    expect(h).toContain("width:56px;height:56px");
  });
  it("coming back while it waits: same seal at rest, no animation or confetti", () => {
    const h = html(true);
    expect(h).toContain("Your question is with us. A counsellor will give you a call back.");
    expect(h).toMatch(/class="rs-seal"/);
    expect(h).toMatch(/class="rs-tick"/);
    expect(h).not.toContain("rs-play");
    expect(h).not.toContain("rs-cf");
    expect(h).not.toContain("rs-rip");
  });
  it("the old plain ✓ circle is gone and the status is announced", () => {
    for (const w of [false, true]) {
      expect(html(w)).not.toContain("✓");
      expect(html(w)).toContain('role="status"');
    }
  });
});
