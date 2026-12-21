/**
 * Referral · reward photo rules. Break-it focus: the type comes from the bytes only, names are server-made only,
 * and a strange value never becomes an image URL.
 */
import { describe, expect, it } from "vitest";
import {
  REWARD_IMAGE_MAX_BYTES, checkImageFile, isRewardImagePath, parseUploadResult, rewardImagePath, rewardImageUrl, sniffImage, uploadMessage,
} from "./reward-image";

const bytes = (...xs: Array<number | string>) => new Uint8Array(xs.flatMap((x) => (typeof x === "string" ? [...x].map((c) => c.charCodeAt(0)) : [x])));
const PNG = bytes(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13);
const JPG = bytes(0xff, 0xd8, 0xff, 0xe0, 0, 16, "JFIF");
const WEBP = bytes("RIFF", 0x24, 0, 0, 0, "WEBPVP8 ");
const UUID = "63116b7a-bc8c-4f8c-9a97-51801d4746aa";
const SB = "https://kyhakenhbgcissmaacws.supabase.co";

describe("sniffImage", () => {
  it("knows PNG, JPEG and WebP by their first bytes", () => {
    expect(sniffImage(PNG)).toEqual({ ext: "png", mime: "image/png" });
    expect(sniffImage(JPG)).toEqual({ ext: "jpg", mime: "image/jpeg" });
    expect(sniffImage(WEBP)).toEqual({ ext: "webp", mime: "image/webp" });
  });
  it("refuses everything else, however it is named", () => {
    for (const b of [
      bytes("<svg xmlns='http://www.w3.org/2000/svg' onload='alert(1)'>"), bytes("<html><script>alert(1)</script>"), bytes("GIF89a", 0, 0),
      bytes("%PDF-1.7"), bytes("RIFF", 0, 0, 0, 0, "WAVEfmt "), bytes(0x89, 0x50, 0x4e, 0x47), bytes(0xff, 0xd8), bytes("RIFF"), new Uint8Array(0),
      bytes("PK", 3, 4), bytes(0x4d, 0x5a),
    ]) expect(sniffImage(b)).toBeNull();
  });
});

describe("rewardImagePath / isRewardImagePath", () => {
  it("makes slabs/<uuid>.<ext> and only accepts that shape", () => {
    expect(rewardImagePath(UUID, "png")).toBe(`slabs/${UUID}.png`);
    expect(rewardImagePath(UUID.toUpperCase(), "webp")).toBe(`slabs/${UUID}.webp`);
    expect(isRewardImagePath(`slabs/${UUID}.jpg`)).toBe(true);
    for (const bad of [`slabs/${UUID}.gif`, `slabs/${UUID}.PNG`, `../slabs/${UUID}.png`, `slabs/${UUID}.png `, `slabs/x.png`, `event-banners/${UUID}.png`,
      `slabs/${UUID}.png?x=1`, `slabs/${UUID}.png/../../x`, `https://evil.example/slabs/${UUID}.png`, "", null, 5, {}]) {
      expect(isRewardImagePath(bad)).toBe(false);
    }
  });
  it("throws on a bad uuid (a bug, never user input)", () => {
    expect(() => rewardImagePath("../../etc", "png")).toThrow();
  });
});

describe("rewardImageUrl", () => {
  it("builds the public URL on the project's own origin", () => {
    expect(rewardImageUrl(`slabs/${UUID}.png`, SB)).toBe(`${SB}/storage/v1/object/public/referral-rewards/slabs/${UUID}.png`);
    expect(rewardImageUrl(`slabs/${UUID}.png`, `${SB}/some/path/`)).toBe(`${SB}/storage/v1/object/public/referral-rewards/slabs/${UUID}.png`);
  });
  it("is null for a bad path, a missing or non-https base, or a base with credentials", () => {
    expect(rewardImageUrl("javascript:alert(1)", SB)).toBeNull();
    expect(rewardImageUrl(`slabs/${UUID}.svg`, SB)).toBeNull();
    expect(rewardImageUrl(`slabs/${UUID}.png`, undefined)).toBeNull();
    expect(rewardImageUrl(`slabs/${UUID}.png`, "not a url")).toBeNull();
    expect(rewardImageUrl(`slabs/${UUID}.png`, "http://kyhakenhbgcissmaacws.supabase.co")).toBeNull();
    expect(rewardImageUrl(`slabs/${UUID}.png`, "https://user:pass@x.supabase.co")).toBeNull();
  });
});

describe("checkImageFile", () => {
  it("accepts PNG / JPEG / WebP up to 2 MB", () => {
    expect(checkImageFile({ type: "image/png", size: 1000 })).toBeNull();
    expect(checkImageFile({ type: "image/jpeg", size: REWARD_IMAGE_MAX_BYTES })).toBeNull();
    expect(checkImageFile({ type: "image/webp", size: 1 })).toBeNull();
  });
  it("refuses other types, empty files and files over 2 MB", () => {
    expect(checkImageFile({ type: "image/svg+xml", size: 100 })).toMatch(/PNG, JPG or WebP/);
    expect(checkImageFile({ type: "image/gif", size: 100 })).toMatch(/PNG, JPG or WebP/);
    expect(checkImageFile({ type: "", size: 100 })).toMatch(/PNG, JPG or WebP/);
    expect(checkImageFile({ type: "image/png", size: 0 })).toMatch(/empty/);
    expect(checkImageFile({ type: "image/png", size: REWARD_IMAGE_MAX_BYTES + 1 })).toMatch(/2 MB/);
  });
});

describe("parseUploadResult / uploadMessage", () => {
  it("reads a good answer and refuses a path that is not server-made", () => {
    expect(parseUploadResult({ ok: true, path: `slabs/${UUID}.png` })).toEqual({ ok: true, path: `slabs/${UUID}.png` });
    expect(parseUploadResult({ ok: true, path: "../x.png" })).toEqual({ ok: false, code: "SERVER" });
  });
  it("keeps known codes and turns anything else into SERVER", () => {
    expect(parseUploadResult({ ok: false, code: "TOO_LARGE" })).toEqual({ ok: false, code: "TOO_LARGE" });
    expect(parseUploadResult({ ok: false, code: "<b>x</b>" })).toEqual({ ok: false, code: "SERVER" });
    expect(parseUploadResult(null)).toEqual({ ok: false, code: "SERVER" });
    expect(parseUploadResult("x")).toEqual({ ok: false, code: "SERVER" });
  });
  it("has a plain sentence for every code and never echoes input", () => {
    for (const c of ["FORBIDDEN", "NOT_LOGGED_IN", "RATE_LIMITED", "TOO_LARGE", "BAD_TYPE", "INVALID", "SERVER", "UNAVAILABLE", "<script>"]) {
      const s = uploadMessage(c);
      expect(s.length).toBeGreaterThan(10);
      expect(s).not.toContain("<");
    }
  });
});
