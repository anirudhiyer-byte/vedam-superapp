/**
 * Referral · WhatsApp / Email toggle icons. Server render + the brand file itself.
 * Break-it focus: the WhatsApp glyph is Meta's official file, byte-for-byte (anyone editing or recolouring it fails
 * here), it holds nothing that runs, it is decorative next to the word, and the toggle still says "WhatsApp" in text.
 */
import * as React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

(globalThis as unknown as { React: typeof React }).React = React;
const { EmailMark, WhatsAppMark, WHATSAPP_GLYPH } = await import("./via-icons");
const { createElement } = React;

const ROOT = join(__dirname, "../../..");
const FILE = join(ROOT, "public", WHATSAPP_GLYPH);
/** SHA-256 of Digital_Glyph_Green_RGB_2026.svg as shipped in Meta's WhatsApp Brand Resource Center logo pack (Dec 2026). */
const OFFICIAL_SHA256 = "f7b1311db718533e671645f57cd94b92f0e006e61d7e6581a80675fc5a478fc4";

describe("the WhatsApp glyph file", () => {
  const bytes = readFileSync(FILE);
  const svg = bytes.toString("utf8");
  it("is Meta's official file, unchanged", () => {
    expect(createHash("sha256").update(bytes).digest("hex")).toBe(OFFICIAL_SHA256);
  });
  it("is the green glyph (Meta's colour, not recoloured)", () => {
    expect(svg).toContain("fill: #25d366;");
    expect(svg.match(/fill:\s*#[0-9a-f]{6}/gi)).toEqual(["fill: #25d366"]);
  });
  it("holds nothing that runs or loads from elsewhere", () => {
    expect(svg).not.toMatch(/<script|on[a-z]+\s*=|href|xlink|foreignObject|url\(|@import|data:/i);
  });
});

describe("WhatsAppMark", () => {
  const h = renderToStaticMarkup(createElement(WhatsAppMark));
  it("shows the file as an image (CSS cannot recolour it), 16px, decorative", () => {
    expect(h).toContain(`src="${WHATSAPP_GLYPH}"`);
    expect(h).toContain('alt=""');
    expect(h).toContain('aria-hidden="true"');
    expect(h).toMatch(/width="16" height="16"/);
    expect(h).not.toMatch(/style=|fill|filter/);
  });
});

describe("EmailMark", () => {
  it("is the page's own envelope icon in the brand violet, decorative", () => {
    const h = renderToStaticMarkup(createElement(EmailMark));
    expect(h).toMatch(/^<svg[^>]*width="16"[^>]*aria-hidden="true"/);
    expect(h).toContain("text-[#8a18ff]");
  });
});

describe("the toggle in my-referrals.tsx", () => {
  const src = readFileSync(join(ROOT, "src/components/referral/my-referrals.tsx"), "utf8");
  it("keeps the words next to the icons (the logo never replaces the word WhatsApp)", () => {
    expect(src).toContain("<WhatsAppMark />WhatsApp</button>");
    expect(src).toContain("<EmailMark />Email</button>");
  });
});
