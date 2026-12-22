/**
 * Ved chatbot · what the chat page does with an answer from POST /api/ved/chat. Pure functions (no React),
 * unit-tested in ui.test.ts. The page (src/components/ved/ved-chat.tsx) only renders what these return.
 *
 * The page does not trust the response shape either: unknown codes, wrong types and non-https links are dropped.
 */
import type { VedAction, VedCode } from "./chat";

/** hello: the chat just opened · listening: the student is typing · angry: abuse (see character.ts for what is drawn) */
export type VedMood = "idle" | "hello" | "listening" | "thinking" | "happy" | "sorry" | "angry";
export type VedSource = "vedam_org" | "vedam_one";

export type ChatItem = {
  id: number;
  from: "student" | "ved";
  text: string;
  actions?: VedAction[];
  /** a notice (limit, pause, error) rather than an answer: shown in a quieter style */
  notice?: boolean;
};

const CODES: ReadonlySet<string> = new Set<VedCode>([
  "OK", "ABUSE", "SIGNUP_REQUIRED", "NOTHING_PENDING", "COOL_DOWN", "RATE_LIMITED", "DAILY_LIMIT", "BUDGET", "OFF",
  "NOT_LOGGED_IN", "TEXT_LENGTH", "BAD_REQUEST", "FORBIDDEN", "AI_ERROR", "SERVER",
]);

/** What the page says when the server sent a code without a reply of its own. */
const CODE_TEXT: Partial<Record<VedCode, string>> = {
  RATE_LIMITED: "That was a lot of messages in a short time. Please try again in a little while.",
  DAILY_LIMIT: "You have reached today's question limit. Please come back tomorrow, or ask a counsellor for a call back.",
  OFF: "Ved is not available right now. Please try again later.",
  TEXT_LENGTH: "Please keep your question between 1 and 500 characters.",
  NOTHING_PENDING: "I am ready. What would you like to know?",
  NOT_LOGGED_IN: "Please verify your mobile number to continue.",
};
export const GENERIC_ERROR = "Something went wrong on our side. Please try again in a moment.";
export const NETWORK_ERROR = "I could not reach the server. Please check your connection and try again.";

/** Only https links to vedam.org pages may be shown as buttons. */
export function safeLink(url: unknown): string | null {
  if (typeof url !== "string") return null;
  try {
    const u = new URL(url);
    const host = u.hostname.toLowerCase();
    return u.protocol === "https:" && (host === "vedam.org" || host.endsWith(".vedam.org")) ? u.toString() : null;
  } catch {
    return null;
  }
}

function cleanActions(raw: unknown): VedAction[] {
  if (!Array.isArray(raw)) return [];
  const out: VedAction[] = [];
  for (const a of raw.slice(0, 4)) {
    if (!a || typeof a !== "object") continue;
    const { type, label, url } = a as Record<string, unknown>;
    if (type === "counsellor") out.push({ type: "counsellor" });
    else if (type === "link" && typeof label === "string" && label.trim()) {
      const safe = safeLink(url);
      if (safe) out.push({ type: "link", label: label.trim().slice(0, 80), url: safe });
    }
  }
  return out;
}

export type UiResult = {
  code: VedCode;
  /** Ved's line to add to the chat (absent for SIGNUP_REQUIRED: the account card speaks instead) */
  say?: { text: string; actions: VedAction[]; notice: boolean };
  /** show the account card (name + phone + OTP) */
  signup: boolean;
  /** the chat is paused until this time (ISO), or null */
  pausedUntil: string | null;
  /** no more messages can be sent in this visit (switched off) */
  closed: boolean;
  loggedIn: boolean | null;
  mood: VedMood;
};

/** The JSON from /api/ved/chat (already parsed, or null when it was not JSON) → what the page should do. */
export function readResponse(json: unknown): UiResult {
  const d = (json && typeof json === "object" && !Array.isArray(json) ? json : {}) as Record<string, unknown>;
  const code = (typeof d.code === "string" && CODES.has(d.code) ? d.code : "SERVER") as VedCode;
  const reply = typeof d.reply === "string" && d.reply.trim() ? d.reply.trim().slice(0, 2000) : null;
  const actions = cleanActions(d.actions);
  const until = typeof d.until === "string" && !Number.isNaN(Date.parse(d.until)) ? d.until : null;
  const loggedIn = typeof d.logged_in === "boolean" ? d.logged_in : null;
  const base = { code, signup: false, pausedUntil: null as string | null, closed: false, loggedIn };

  if (code === "SIGNUP_REQUIRED" || code === "NOT_LOGGED_IN") return { ...base, signup: true, mood: "idle" };
  if (code === "OK") {
    if (!reply) return { ...base, code: "SERVER", say: { text: GENERIC_ERROR, actions: [], notice: true }, mood: "sorry" };
    const unanswered = d.kind === "unanswered";
    return { ...base, say: { text: reply, actions, notice: false }, mood: unanswered ? "sorry" : "happy" };
  }
  if (code === "ABUSE" || code === "COOL_DOWN") {
    return { ...base, say: { text: reply ?? "Let us keep it respectful.", actions: [], notice: true }, pausedUntil: until, mood: "angry" };
  }
  if (code === "OFF") return { ...base, say: { text: CODE_TEXT.OFF!, actions: [], notice: true }, closed: true, mood: "sorry" };
  if (code === "BUDGET" || code === "AI_ERROR") {
    return { ...base, say: { text: reply ?? GENERIC_ERROR, actions: actions.length ? actions : [{ type: "counsellor" }], notice: true }, mood: "sorry" };
  }
  const text = CODE_TEXT[code] ?? GENERIC_ERROR;
  const offerCall = code === "DAILY_LIMIT";
  return { ...base, say: { text, actions: offerCall ? [{ type: "counsellor" }] : [], notice: true }, mood: code === "NOTHING_PENDING" ? "idle" : "sorry" };
}

/** Where the "Talk to a Counsellor" button goes (the existing page; it records where the student came from). */
export const counsellorPath = (source: VedSource): string => (source === "vedam_org" ? "/talk-to-counsellor?from=vedam_org" : "/talk-to-counsellor");

export const sourceFromParam = (from: string | null | undefined): VedSource => (from === "vedam_org" ? "vedam_org" : "vedam_one");

/** Minutes left of a pause, rounded up; 0 when it is over or the time is not valid. */
export function minutesLeft(until: string | null, nowMs: number): number {
  if (!until) return 0;
  const t = Date.parse(until);
  return Number.isNaN(t) || t <= nowMs ? 0 : Math.ceil((t - nowMs) / 60_000);
}

/** Account card checks (the server and Supabase check again). */
export const cleanPhone = (raw: string): string => raw.replace(/\D/g, "").replace(/^(?:91|0)(?=\d{10}$)/, "").slice(-10);
export const e164 = (raw: string): string => "+91" + cleanPhone(raw);
export function checkAccount(name: string, phone: string): string | null {
  const n = name.trim();
  if (n.length < 2 || n.length > 80) return "Please enter your full name.";
  if (!/^[\p{L}\p{M}][\p{L}\p{M} .'-]*$/u.test(n)) return "Please enter your name using letters only.";
  if (!/^[6-9]\d{9}$/.test(cleanPhone(phone))) return "Please enter a valid 10-digit mobile number.";
  return null;
}

export const SUGGESTIONS = ["What is VSAT?", "Is JEE needed for admission?", "What scholarships are available?"] as const;
export const WELCOME = "Hi, I am Ved! Ask me anything about Vedam admissions: the program, VSAT, eligibility, scholarships or campus life.";
