import { describe, expect, it } from "vitest";
import { SESSION_COOKIE, cleanText, ipHash, istDay, newToken, parseBegin, parseChatBody, readToken, sessionCookie, statusFor, tokenHash } from "./chat";

describe("session token", () => {
  it("a new token is 43 URL-safe characters (256 random bits) and different every time", () => {
    const a = newToken();
    const b = newToken();
    expect(a).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(a).not.toBe(b);
  });
  it("readToken finds our cookie among others and refuses anything that is not a token", () => {
    const t = newToken();
    expect(readToken(`sb-access=abc; ${SESSION_COOKIE}=${t}; theme=dark`)).toBe(t);
    expect(readToken(`${SESSION_COOKIE}=${t}`)).toBe(t);
    expect(readToken(`${SESSION_COOKIE}=short`)).toBeNull();
    expect(readToken(`${SESSION_COOKIE}=${t}x`)).toBeNull();
    expect(readToken(`${SESSION_COOKIE}=${"a".repeat(42)}'`)).toBeNull();
    expect(readToken(`x${SESSION_COOKIE}=${t}`)).toBeNull();
    expect(readToken("theme=dark")).toBeNull();
    expect(readToken("")).toBeNull();
    expect(readToken(null)).toBeNull();
  });
  it("the cookie is httpOnly, only for /api/ved, SameSite=Lax, Secure on Vercel", () => {
    expect(sessionCookie("tok", true)).toBe("ved_sid=tok; Path=/api/ved; Max-Age=2592000; HttpOnly; SameSite=Lax; Secure");
    expect(sessionCookie("tok", false)).not.toContain("Secure");
  });
  it("the database gets a SHA-256, not the token", () => {
    const t = newToken();
    expect(tokenHash(t)).toMatch(/^[0-9a-f]{64}$/);
    expect(tokenHash(t)).toBe(tokenHash(t));
    expect(tokenHash(t)).not.toContain(t);
    expect(tokenHash("abc")).toBe("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
  });
});

describe("ipHash", () => {
  const noon = Date.UTC(2026, 11, 22, 6, 30); // 12:00 India time
  it("64 hex characters; same IP + day → same value; another IP, day or secret → another value", () => {
    const h = ipHash("203.0.113.7", "secret", noon);
    expect(h).toMatch(/^[0-9a-f]{64}$/);
    expect(ipHash("203.0.113.7", "secret", noon + 3600_000)).toBe(h);
    expect(ipHash("203.0.113.8", "secret", noon)).not.toBe(h);
    expect(ipHash("203.0.113.7", "secret", noon + 24 * 3600_000)).not.toBe(h);
    expect(ipHash("203.0.113.7", "other", noon)).not.toBe(h);
    expect(h).not.toContain("203");
  });
  it("no IP or no secret → null (the database then skips the per-IP free limit)", () => {
    expect(ipHash(null, "secret", noon)).toBeNull();
    expect(ipHash("203.0.113.7", undefined, noon)).toBeNull();
    expect(ipHash("203.0.113.7", "", noon)).toBeNull();
  });
  it("the day is the India day", () => {
    expect(istDay(Date.UTC(2026, 11, 22, 18, 29))).toBe("2026-12-22"); // 23:59 IST
    expect(istDay(Date.UTC(2026, 11, 22, 18, 30))).toBe("2026-12-23"); // 00:00 IST
  });
});

describe("parseChatBody", () => {
  it("a message: text cleaned, source defaults to vedam_org", () => {
    expect(parseChatBody({ text: "  What is VSAT?\u0007 " })).toEqual({ ok: true, resume: false, text: "What is VSAT?", source: "vedam_org" });
    expect(parseChatBody({ text: "hi", source: "vedam_one" })).toEqual({ ok: true, resume: false, text: "hi", source: "vedam_one" });
  });
  it("resume", () => {
    expect(parseChatBody({ resume: true })).toEqual({ ok: true, resume: true, source: "vedam_org" });
    expect(parseChatBody({ resume: true, source: "vedam_one" })).toEqual({ ok: true, resume: true, source: "vedam_one" });
  });
  it("protected or unknown keys are refused, not ignored", () => {
    for (const extra of [{ user_id: "x" }, { kind: "greeting" }, { free_used: false }, { token_hash: "a" }, { ip_hash: "a" }, { message_id: 1 }, { history: [] }, { faq_id: "FAQ-1" }]) {
      expect(parseChatBody({ text: "What is VSAT?", ...extra })).toEqual({ ok: false, code: "BAD_REQUEST" });
    }
    expect(parseChatBody({ resume: true, text: "smuggled" })).toEqual({ ok: false, code: "BAD_REQUEST" });
    // a "__proto__" key in the JSON is just another unknown key: refused, and nothing is polluted
    expect(parseChatBody(JSON.parse('{"text":"hi","__proto__":{"admin":true}}'))).toEqual({ ok: false, code: "BAD_REQUEST" });
    expect(({} as Record<string, unknown>).admin).toBeUndefined();
  });
  it("wrong types and shapes", () => {
    for (const v of [null, undefined, "text", 5, [], {}, { text: 5 }, { text: ["a"] }, { text: null }, { resume: false }, { resume: "true" }, { text: "hi", source: "evil" }, { text: "hi", source: 1 }]) {
      expect(parseChatBody(v)).toEqual({ ok: false, code: "BAD_REQUEST" });
    }
  });
  it("empty, only spaces / control characters, or over 500 characters → TEXT_LENGTH", () => {
    for (const t of ["", "   ", "\u0000\u0007", "x".repeat(501)]) expect(parseChatBody({ text: t })).toEqual({ ok: false, code: "TEXT_LENGTH" });
    expect(parseChatBody({ text: "x".repeat(500) })).toMatchObject({ ok: true });
  });
  it("cleanText matches the database: control characters out, long blank runs squeezed", () => {
    expect(cleanText("a\u0000b\n\n\n\nc\t d ")).toBe("ab\n\nc\t d");
  });
});

describe("parseBegin", () => {
  it("a good answer", () => {
    expect(parseBegin({ ok: true, code: "OK", session_id: "s", message_id: 7, kind: "question", text: "What is VSAT?", history: [], free: true }))
      .toEqual({ code: "OK", messageId: 7, kind: "question", text: "What is VSAT?", history: [], free: true, until: null });
  });
  it("cool-down times from either field", () => {
    expect(parseBegin({ code: "COOL_DOWN", until: "2026-12-22T08:26:53+00:00" }).until).toBe("2026-12-22T08:26:53+00:00");
    expect(parseBegin({ code: "ABUSE", message_id: 3, cooled_until: "2026-12-22T08:26:53+00:00" }).until).toBe("2026-12-22T08:26:53+00:00");
    expect(parseBegin({ code: "ABUSE", message_id: 3, cooled_until: null }).until).toBeNull();
  });
  it("unknown codes and shapes become SERVER; wrong field types are dropped", () => {
    for (const v of [null, undefined, "OK", 5, [], {}, { code: "HACKED" }, { code: 1 }]) expect(parseBegin(v).code).toBe("SERVER");
    expect(parseBegin({ code: "OK", message_id: "7", kind: "answer", text: 5, free: "yes" })).toEqual({ code: "OK", messageId: null, kind: null, text: null, history: undefined, free: false, until: null });
    expect(parseBegin({ code: "OK", message_id: -1 }).messageId).toBeNull();
    expect(parseBegin({ code: "OK", message_id: 1.5 }).messageId).toBeNull();
  });
});

describe("statusFor", () => {
  it("limits 429, login 401, forbidden 403, bad input 400, off 503, AI 502, server 500, business answers 200", () => {
    expect(["RATE_LIMITED", "DAILY_LIMIT", "COOL_DOWN"].map((c) => statusFor(c as never))).toEqual([429, 429, 429]);
    expect(statusFor("NOT_LOGGED_IN")).toBe(401);
    expect(statusFor("FORBIDDEN")).toBe(403);
    expect([statusFor("BAD_REQUEST"), statusFor("TEXT_LENGTH")]).toEqual([400, 400]);
    expect(statusFor("OFF")).toBe(503);
    expect(statusFor("AI_ERROR")).toBe(502);
    expect(statusFor("SERVER")).toBe(500);
    expect(["OK", "ABUSE", "SIGNUP_REQUIRED", "NOTHING_PENDING", "BUDGET"].map((c) => statusFor(c as never))).toEqual([200, 200, 200, 200, 200]);
  });
});
