/**
 * Ved chatbot · POST /api/ved/chat — one student message in, Ved's reply out (migration 0268, decision record 0003).
 *
 * Body: { text, source? } for a new message, or { resume: true, source? } to answer the question that was waiting
 * for the account (after the OTP login). Nothing else is accepted.
 *
 * Order (cheap checks first, the paid AI call last):
 *   1. CSRF: same Origin only (the chat page is served by this app, also when it sits in a frame on vedam.org)
 *   2. JSON, at most 4 KB, only the allowed keys; text 1–500 characters
 *   3. per-IP limit with the trusted Vercel IP (before the login check, so junk never reaches Supabase Auth)
 *   4. who is asking: the login cookie only (never a user id from the body); the chat window: the ved_sid cookie
 *   5. abusive-word filter and greeting / fees check on the server → the message kind
 *   6. ved_chat_begin (service role): switch, cool-down, limits, free-question gate, AI budget; stores the message
 *   7. greeting / fees → fixed reply · question → ONE AI call over the cached FAQ (public.ved_faq), reply checked by answer.ts
 *   8. ved_chat_finish stores exactly what the student is shown
 *
 * The browser only gets a code, Ved's reply and actions; never the raw database answer and never AI error text.
 * No student text is logged.
 */
import { NextResponse } from "next/server";
import { createClient as createCookieClient } from "@/lib/supabase/server";
import { adminDb, allowIp, trustedIp } from "@/lib/peerpath/meet-sync";
import { readJsonObject, sameOrigin } from "@/lib/peerpath/book-request";
import { hasAbuse } from "@/lib/ved/abuse";
import { parseAiReply } from "@/lib/ved/answer";
import {
  CHAT_MAX_BODY, CHAT_PER_IP_PER_HOUR, ipHash, newToken, parseBegin, parseChatBody, readToken, sessionCookie, statusFor, tokenHash,
  type BeginResult, type VedAction, type VedCode, type VedResponse,
} from "@/lib/ved/chat";
import { createFaqLoader } from "@/lib/ved/faq";
import { detectKind, replyLanguage } from "@/lib/ved/intent";
import { ANTHROPIC_URL, ANTHROPIC_VERSION, FEE_LINKS, VED_MODEL, buildAiRequest, cleanHistory, fixedReply, usageFrom } from "@/lib/ved/prompt";

export const dynamic = "force-dynamic";
export const maxDuration = 30;
export const preferredRegion = "bom1"; // same region as the Supabase database (ap-south-1, Mumbai)

const AI_TIMEOUT_MS = 15_000;
const HEADERS = { "Cache-Control": "no-store, max-age=0", "X-Content-Type-Options": "nosniff" };
const FEE_ACTIONS: VedAction[] = FEE_LINKS.map((l) => ({ type: "link", label: l.label, url: l.url }));
const COUNSELLOR: VedAction[] = [{ type: "counsellor" }];

/** One FAQ cache per server instance (2 minutes). The list is public.ved_faq, read through ved_faq_for_chat (0272). */
const faqLoader = createFaqLoader({
  fetchRows: async () => {
    const { data, error } = await adminDb().rpc("ved_faq_for_chat");
    if (error) throw new Error(String(error.code ?? "rpc"));
    return data;
  },
});

type Db = ReturnType<typeof adminDb>;
type AiResult = { text: string; stopReason: string | null; usage: unknown };

/** The one AI call. Any failure (network, timeout, non-200) → null; no error text leaves this function. */
async function askAi(key: string, body: unknown): Promise<AiResult | null> {
  try {
    const r = await fetch(ANTHROPIC_URL, {
      method: "POST",
      headers: { "content-type": "application/json", "x-api-key": key, "anthropic-version": ANTHROPIC_VERSION },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(AI_TIMEOUT_MS),
    });
    if (!r.ok) {
      console.error(`[ved] AI call failed (status ${r.status})`);
      return null;
    }
    const j = (await r.json()) as { content?: { type: string; text?: string }[]; stop_reason?: string; usage?: unknown };
    const text = (j.content ?? []).filter((c) => c.type === "text").map((c) => c.text ?? "").join("").trim();
    return { text, stopReason: j.stop_reason ?? null, usage: j.usage };
  } catch {
    console.error("[ved] AI call failed (network or timeout)");
    return null;
  }
}

async function begin(db: Db, p: Record<string, unknown>): Promise<BeginResult> {
  const { data, error } = await db.rpc("ved_chat_begin", { p });
  if (error) {
    console.error(`[ved] ved_chat_begin failed (code ${String(error.code ?? "unknown")})`);
    return parseBegin(null);
  }
  return parseBegin(data);
}

/** Stores Ved's reply. true when it is stored (or was already stored by a twin request). */
async function finish(db: Db, p: Record<string, unknown>): Promise<boolean> {
  const { data, error } = await db.rpc("ved_chat_finish", { p });
  const code = !error && data && typeof data === "object" ? (data as Record<string, unknown>).code : null;
  if (code === "OK" || code === "ALREADY_DONE") return true;
  console.error(`[ved] ved_chat_finish failed (code ${String(error?.code ?? code ?? "unknown")})`);
  return false;
}

export async function POST(req: Request) {
  let token = readToken(req.headers.get("cookie"));
  let setCookie = false;
  const send = (body: VedResponse) => {
    const res = NextResponse.json(body, { status: statusFor(body.code), headers: HEADERS });
    if (setCookie && token) res.headers.append("Set-Cookie", sessionCookie(token, !!process.env.VERCEL));
    return res;
  };
  const refuse = (code: VedCode) => send({ ok: false, code });

  // 1–2. request checks (no database, no login yet)
  if (!sameOrigin(req)) return refuse("FORBIDDEN");
  if (!(req.headers.get("content-type") ?? "").toLowerCase().includes("application/json")) {
    return NextResponse.json({ ok: false, code: "BAD_REQUEST" }, { status: 415, headers: HEADERS });
  }
  const body = parseChatBody(await readJsonObject(req, CHAT_MAX_BODY));
  if (!body.ok) return refuse(body.code);

  // 3. per-IP limit
  const ip = trustedIp(req);
  const db = adminDb(ip);
  if (!(await allowIp(db, "ved_chat", ip, CHAT_PER_IP_PER_HOUR, 3600))) return refuse("RATE_LIMITED");

  // 4. who is asking, and in which chat window
  const sb = await createCookieClient();
  const { data: auth } = await sb.auth.getUser();
  const uid = auth?.user?.id ?? null;
  if (body.resume && !uid) return refuse("NOT_LOGGED_IN");
  if (!token) {
    token = newToken();
    setCookie = true;
  }

  // 5. message kind, decided here (never by the browser)
  const kind = body.resume ? null : hasAbuse(body.text) ? "abuse" : detectKind(body.text);
  const params = (t: string): Record<string, unknown> => {
    const p: Record<string, unknown> = { token_hash: tokenHash(t), source: body.source };
    if (uid) p.user_id = uid;
    const ih = ipHash(ip, process.env.SUPABASE_SERVICE_ROLE_KEY, Date.now());
    if (ih) p.ip_hash = ih;
    if (body.resume) p.resume = true;
    else Object.assign(p, { kind, text: body.text });
    return p;
  };

  // 6. the database decides
  let b = await begin(db, params(token));
  if (b.code === "SESSION_MISMATCH") {
    // this browser's window belongs to another account (someone logged out, or a shared computer): start a new one
    token = newToken();
    setCookie = true;
    b = await begin(db, params(token));
  }
  if (b.code === "SESSION_MISMATCH") return refuse("SERVER");

  const said = body.resume ? (b.text ?? "") : body.text;
  const lang = replyLanguage(said);
  const who = { logged_in: !!uid };

  if (b.code === "ABUSE") {
    return send({ ok: false, code: "ABUSE", kind: "abuse", reply: fixedReply(b.until ? "cool_down" : "abuse", lang), until: b.until, ...who });
  }
  if (b.code === "COOL_DOWN") return send({ ok: false, code: "COOL_DOWN", reply: fixedReply("cool_down", lang), until: b.until, ...who });
  if (b.code === "BUDGET") {
    const reply = fixedReply("budget", lang);
    if (b.messageId) await finish(db, { message_id: b.messageId, kind: "error", text: reply });
    return send({ ok: false, code: "BUDGET", kind: "error", reply, actions: COUNSELLOR, ...who });
  }
  if (b.code !== "OK") return send({ ok: false, code: b.code, ...who });
  if (!b.messageId || !b.kind || !b.text) return refuse("SERVER");

  const base = { message_id: b.messageId };
  const done = (stored: boolean, r: VedResponse) => (stored ? send({ ...r, free: b.free, ...who }) : refuse("SERVER"));

  // 7–8. fixed replies (no AI)
  if (b.kind === "greeting") {
    const reply = fixedReply("greeting", lang);
    return done(await finish(db, { ...base, kind: "greeting", text: reply }), { ok: true, code: "OK", kind: "greeting", reply });
  }
  if (b.kind === "fees") {
    const reply = fixedReply("fees", lang);
    return done(await finish(db, { ...base, kind: "fees", text: reply }), { ok: true, code: "OK", kind: "fees", reply, actions: FEE_ACTIONS });
  }

  // 7–8. a question: one AI call over the FAQ
  const aiError = async (extra: Record<string, unknown> = {}) => {
    const reply = fixedReply("error", lang);
    return done(await finish(db, { ...base, kind: "error", text: reply, ...extra }), { ok: false, code: "AI_ERROR", kind: "error", reply, actions: COUNSELLOR });
  };
  // owner's decision (22 Dec 2026): Ved uses the app's existing Anthropic key, the same one as the staff tools
  const key = process.env.ANTHROPIC_API_KEY;
  const faq = await faqLoader.load().catch((e: unknown) => {
    console.error(`[ved] FAQ not available (${e instanceof Error ? e.message : "unknown"})`);
    return null;
  });
  if (!key || !faq) {
    if (!key) console.error("[ved] ANTHROPIC_API_KEY is not set");
    return aiError();
  }
  const ai = await askAi(key, buildAiRequest(faq, cleanHistory(b.history), b.text));
  if (!ai) return aiError();

  const meta = { model: VED_MODEL, usage: usageFrom(ai.usage) };
  const r = parseAiReply(ai.text, faq, ai.stopReason);
  if (r.kind === "error") return aiError(meta);
  if (r.kind === "answer") {
    return done(await finish(db, { ...base, kind: "answer", faq_id: r.faqId, text: r.text, ...meta }), { ok: true, code: "OK", kind: "answer", reply: r.text });
  }
  if (r.kind === "fees") {
    const reply = fixedReply("fees", lang);
    return done(await finish(db, { ...base, kind: "answer", faq_id: "FEES", text: reply, ...meta }), { ok: true, code: "OK", kind: "fees", reply, actions: FEE_ACTIONS });
  }
  const reply = fixedReply("unanswered", lang);
  return done(await finish(db, { ...base, kind: "unanswered", text: reply, ...meta }), { ok: true, code: "OK", kind: "unanswered", reply, actions: COUNSELLOR });
}
