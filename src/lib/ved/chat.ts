/**
 * Ved chatbot · helpers for POST /api/ved/chat (server only). Pure functions, unit-tested in chat.test.ts.
 * The route (src/app/api/ved/chat/route.ts) does the I/O; the database (ved_chat_begin / ved_chat_finish,
 * migration 0268) owns every rule. Nothing here trusts the browser.
 *
 * Chat window identity: a random 256-bit token in an httpOnly cookie. The database only ever gets its SHA-256
 *   (O(log n) lookup on a unique index). Not used: a signed cookie holding the session id (needs its own secret and
 *   cannot be revoked) or an id kept by page script (readable by any script on the page).
 * Visitor IP: never stored. The database gets HMAC-SHA256(server secret, India day + IP), so the value changes every
 *   day and cannot be turned back into an IP by trying all addresses.
 */
import { createHash, createHmac, randomBytes } from "node:crypto";
import { z } from "zod";
import { VED_TEXT_MAX } from "./text";

if (typeof window !== "undefined") throw new Error("ved/chat is server-only");

export const SESSION_COOKIE = "ved_sid";
const COOKIE_MAX_AGE = 60 * 60 * 24 * 30; // 30 days; the database drops a window after 90 idle days anyway
const TOKEN_RE = /^[A-Za-z0-9_-]{43}$/; // 32 random bytes, base64url

/** Largest request body read (a message is at most 500 characters). */
export const CHAT_MAX_BODY = 4096;
/** Requests per visitor IP per hour, checked in the route with the trusted Vercel IP (a school Wi-Fi is many students). */
export const CHAT_PER_IP_PER_HOUR = 60;

export const newToken = (): string => randomBytes(32).toString("base64url");

/** The token from the Cookie header, or null when it is missing or not one of ours. */
export function readToken(cookieHeader: string | null | undefined): string | null {
  if (!cookieHeader) return null;
  for (const part of cookieHeader.split(";")) {
    const i = part.indexOf("=");
    if (i < 0 || part.slice(0, i).trim() !== SESSION_COOKIE) continue;
    const v = part.slice(i + 1).trim();
    return TOKEN_RE.test(v) ? v : null;
  }
  return null;
}

/** Set-Cookie value. httpOnly (page scripts cannot read it), only sent to /api/ved, SameSite=Lax (vedam.org and one.vedam.org are one site). */
export const sessionCookie = (token: string, secure: boolean): string =>
  `${SESSION_COOKIE}=${token}; Path=/api/ved; Max-Age=${COOKIE_MAX_AGE}; HttpOnly; SameSite=Lax${secure ? "; Secure" : ""}`;

export const tokenHash = (token: string): string => createHash("sha256").update(token).digest("hex");

/** India calendar day (YYYY-MM-DD) for a clock time in milliseconds. */
export const istDay = (nowMs: number): string => new Date(nowMs + 5.5 * 3600_000).toISOString().slice(0, 10);

/** 64 hex characters for the database's free-question limit; null when there is no IP or no secret. */
export function ipHash(ip: string | null, secret: string | undefined, nowMs: number): string | null {
  if (!ip || !secret) return null;
  return createHmac("sha256", secret).update(`ved-ip:${istDay(nowMs)}:${ip}`).digest("hex");
}

/** The message as the database stores it: control characters out, 3+ blank lines squeezed, trimmed. */
export const cleanText = (raw: string): string =>
  raw.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "").replace(/\n{3,}/g, "\n\n").trim();

const source = z.enum(["vedam_org", "vedam_one"]).optional();
const bodySchema = z.union([
  z.object({ text: z.string(), source }).strict(),
  z.object({ resume: z.literal(true), source }).strict(),
]);

export type ChatBody =
  | { ok: true; resume: false; text: string; source: "vedam_org" | "vedam_one" }
  | { ok: true; resume: true; source: "vedam_org" | "vedam_one" }
  | { ok: false; code: "BAD_REQUEST" | "TEXT_LENGTH" };

/**
 * The only shapes a browser may send: { text, source? } or { resume: true, source? }.
 * Any other key (user_id, kind, free_used, token_hash, …) → BAD_REQUEST, so nothing protected can be smuggled in.
 */
export function parseChatBody(raw: unknown): ChatBody {
  const r = bodySchema.safeParse(raw);
  if (!r.success) return { ok: false, code: "BAD_REQUEST" };
  const src = r.data.source ?? "vedam_org";
  if ("resume" in r.data) return { ok: true, resume: true, source: src };
  const text = cleanText(r.data.text);
  if (text.length < 1 || text.length > VED_TEXT_MAX) return { ok: false, code: "TEXT_LENGTH" };
  return { ok: true, resume: false, text, source: src };
}

/** Every code the route can answer with. */
export type VedCode =
  | "OK" | "ABUSE" | "SIGNUP_REQUIRED" | "NOTHING_PENDING" | "COOL_DOWN" | "RATE_LIMITED" | "DAILY_LIMIT" | "BUDGET" | "OFF"
  | "NOT_LOGGED_IN" | "TEXT_LENGTH" | "BAD_REQUEST" | "FORBIDDEN" | "AI_ERROR" | "SERVER";

/** Codes ved_chat_begin may return (SESSION_MISMATCH is handled inside the route and never reaches the browser). */
const BEGIN_CODES: ReadonlySet<string> = new Set([
  "OK", "ABUSE", "SIGNUP_REQUIRED", "NOTHING_PENDING", "COOL_DOWN", "RATE_LIMITED", "DAILY_LIMIT", "BUDGET", "OFF",
  "SESSION_MISMATCH", "NOT_LOGGED_IN", "TEXT_LENGTH", "BAD_REQUEST",
]);

export type BeginResult = {
  code: VedCode | "SESSION_MISMATCH";
  messageId: number | null;
  kind: "question" | "greeting" | "fees" | null;
  text: string | null;
  history: unknown;
  free: boolean;
  until: string | null;
};

/** Whatever ved_chat_begin returned → known fields only (an unknown shape or code becomes SERVER). */
export function parseBegin(data: unknown): BeginResult {
  const d = (data && typeof data === "object" && !Array.isArray(data) ? data : {}) as Record<string, unknown>;
  const code = typeof d.code === "string" && BEGIN_CODES.has(d.code) ? (d.code as BeginResult["code"]) : "SERVER";
  const kind = d.kind === "question" || d.kind === "greeting" || d.kind === "fees" ? d.kind : null;
  const until = typeof d.until === "string" ? d.until : typeof d.cooled_until === "string" ? d.cooled_until : null;
  return {
    code,
    messageId: typeof d.message_id === "number" && Number.isSafeInteger(d.message_id) && d.message_id > 0 ? d.message_id : null,
    kind,
    text: typeof d.text === "string" ? d.text : null,
    history: d.history,
    free: d.free === true,
    until,
  };
}

/** HTTP status for a code: limits 429, login 401, bad input 400, switched off 503, AI trouble 502, the rest 200. */
export function statusFor(code: VedCode): number {
  switch (code) {
    case "RATE_LIMITED": case "DAILY_LIMIT": case "COOL_DOWN": return 429;
    case "NOT_LOGGED_IN": return 401;
    case "FORBIDDEN": return 403;
    case "BAD_REQUEST": case "TEXT_LENGTH": return 400;
    case "OFF": return 503;
    case "AI_ERROR": return 502;
    case "SERVER": return 500;
    default: return 200;
  }
}

export type VedAction = { type: "link"; label: string; url: string } | { type: "counsellor" };

/** What the browser gets. Never the raw database answer, never another student's data. */
export type VedResponse = {
  ok: boolean;
  code: VedCode;
  /** what Ved says (absent when there is nothing to say, e.g. SIGNUP_REQUIRED: the page shows the account card) */
  reply?: string;
  kind?: "answer" | "fees" | "greeting" | "unanswered" | "abuse" | "error";
  actions?: VedAction[];
  /** true when this answer used the one free question */
  free?: boolean;
  logged_in?: boolean;
  /** COOL_DOWN / third abusive message: when the chat opens again (ISO time) */
  until?: string | null;
};
