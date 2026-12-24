"use client";

/**
 * Ved chatbot · the chat window (page /ved; shown on vedam.org inside a frame by public/ved-embed.js).
 *
 * The page only shows what the server decides: every message goes to POST /api/ved/chat, and lib/ved/ui.ts turns
 * the answer into "say this / show the account card / pause". Text is always rendered as plain text (React escapes
 * it), never as HTML. Nothing about the chat is kept in the browser: a reload starts a fresh view.
 *
 * States: welcome (suggestions) · chatting · Ved is thinking · account card (second question) · paused (cool-down)
 * · closed (switched off) · error with "Try again".
 *
 * `season` (from the page, by the date in India) puts a sky behind Ved and the messages (components/ved/ved-season.tsx)
 * and dresses Ved for the weather (ved-character.tsx). No season → the plain background and his usual T-shirt.
 */
import { useCallback, useEffect, useRef, useState } from "react";
import { track } from "@/lib/analytics/track";
import { VED_TEXT_MAX } from "@/lib/ved/text";
import type { VedAction } from "@/lib/ved/chat";
import { NETWORK_ERROR, SUGGESTIONS, WELCOME, counsellorPath, minutesLeft, readResponse, type ChatItem, type VedMood, type VedSource } from "@/lib/ved/ui";
import { VedAccountCard } from "./ved-account-card";
import { HELLO_MS, SETTLE_MS, stageMood, stageSize } from "@/lib/ved/character";
import type { VedSeason } from "@/lib/ved/season";
import { VedCharacter } from "./ved-character";
import { VedSeasonBackdrop } from "./ved-season";

type Body = { text: string } | { resume: true };

export function VedChat({ source, season = null }: { source: VedSource; season?: VedSeason | null }) {
  const [items, setItems] = useState<ChatItem[]>([]);
  const [input, setInput] = useState("");
  const [busy, setBusy] = useState(false);
  const [mood, setMood] = useState<VedMood>("hello");
  const [signup, setSignup] = useState(false);
  const [pausedUntil, setPausedUntil] = useState<string | null>(null);
  const [closed, setClosed] = useState(false);
  const [retry, setRetry] = useState<Body | null>(null);
  const [embedded, setEmbedded] = useState(false);
  const [viewH, setViewH] = useState(800);
  const [, tick] = useState(0);
  const nextId = useRef(1);
  const endRef = useRef<HTMLDivElement>(null);
  const inputRef = useRef<HTMLTextAreaElement>(null);

  useEffect(() => { setEmbedded(window.self !== window.top); }, []);

  // Ved's size follows the height of the window (the chat is a small panel when it is embedded)
  useEffect(() => {
    const read = () => setViewH(window.innerHeight);
    read();
    window.addEventListener("resize", read);
    return () => window.removeEventListener("resize", read);
  }, []);

  // he waves when the chat opens, then relaxes; after an answer his reaction also fades back to idle
  useEffect(() => {
    const t = setTimeout(() => setMood((m) => (m === "hello" ? "idle" : m)), HELLO_MS);
    return () => clearTimeout(t);
  }, []);
  useEffect(() => {
    if (busy || (mood !== "happy" && mood !== "sorry" && mood !== "angry")) return;
    const t = setTimeout(() => setMood("idle"), SETTLE_MS);
    return () => clearTimeout(t);
  }, [mood, busy, items.length]);

  // keep the newest line in view
  useEffect(() => {
    const smooth = !window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    endRef.current?.scrollIntoView({ behavior: smooth ? "smooth" : "auto", block: "end" });
  }, [items, busy, signup]);

  // a pause ends on its own
  const pauseMin = minutesLeft(pausedUntil, Date.now());
  useEffect(() => {
    if (!pausedUntil) return;
    const t = setInterval(() => {
      if (minutesLeft(pausedUntil, Date.now()) === 0) setPausedUntil(null);
      tick((n) => n + 1);
    }, 15_000);
    return () => clearInterval(t);
  }, [pausedUntil]);

  const add = useCallback((from: ChatItem["from"], text: string, extra: Partial<ChatItem> = {}) => {
    setItems((list) => [...list, { id: nextId.current++, from, text, ...extra }]);
  }, []);

  const post = useCallback(async (body: Body) => {
    setBusy(true);
    setMood("thinking");
    setRetry(null);
    let json: unknown = null;
    let reached = true;
    try {
      const res = await fetch("/api/ved/chat", { method: "POST", headers: { "Content-Type": "application/json" }, credentials: "same-origin", body: JSON.stringify({ ...body, source }) });
      json = await res.json().catch(() => null);
    } catch {
      reached = false;
    }
    setBusy(false);
    if (!reached) {
      setMood("sorry");
      setRetry(body);
      return add("ved", NETWORK_ERROR, { notice: true });
    }
    const r = readResponse(json);
    setMood(r.mood);
    if (r.say) add("ved", r.say.text, { actions: r.say.actions, notice: r.say.notice });
    setSignup(r.signup);
    if (r.pausedUntil) setPausedUntil(r.pausedUntil);
    if (r.closed) setClosed(true);
    if (r.code === "SERVER" || r.code === "AI_ERROR") setRetry(body);
    track("ved_reply", { code: r.code });
  }, [add, source]);

  function send(raw: string) {
    const text = raw.trim();
    if (!text || busy || signup || closed || pauseMin > 0) return;
    add("student", text.slice(0, VED_TEXT_MAX));
    setInput("");
    void post({ text: text.slice(0, VED_TEXT_MAX) });
  }

  const locked = busy || signup || closed || pauseMin > 0;
  const placeholder = closed ? "Ved is not available right now" : pauseMin > 0 ? `Paused for about ${pauseMin} min` : signup ? "Verify your number to continue" : "Ask about Vedam admissions…";
  const welcome = items.length === 0;
  // what Ved is doing right now: searching while we wait, angry while paused, listening while the student types
  const shown = stageMood({ mood, busy, pausedMinutes: pauseMin, typing: !locked && input.trim().length > 0 });
  const stage = stageSize(viewH);
  // with a sky behind the chat, Ved's white bubbles get a light shadow: fog or a white cloud would swallow their edge
  const lift = season ? "shadow-[0_1px_3px_rgba(43,19,92,0.12)]" : "";

  return (
    <div className="fixed inset-0 flex flex-col bg-[#FAF8FE] font-sans text-[#160a30] [color-scheme:light]">
      <header className="flex shrink-0 items-center gap-3 bg-[#2B135C] px-4 py-3 text-white">
        <span className="grid h-11 w-11 shrink-0 place-items-center rounded-full bg-white/10"><VedCharacter crop="head" size={38} mood={shown} season={season} /></span>
        <div className="min-w-0 flex-1">
          <p className="text-[16px] font-semibold leading-tight">Ved</p>
          <p className="truncate text-[12px] text-white/70">Vedam admissions assistant</p>
        </div>
        {embedded && (
          <button type="button" aria-label="Close chat" className="grid h-9 w-9 place-items-center rounded-full text-white/80 transition hover:bg-white/10 hover:text-white focus-visible:outline focus-visible:outline-2 focus-visible:outline-white"
            onClick={() => window.parent.postMessage({ type: "ved:close" }, "*")}>
            <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden><path d="M3 3l10 10M13 3L3 13" stroke="currentColor" strokeWidth="2" strokeLinecap="round" /></svg>
          </button>
        )}
      </header>

      {/* Ved's strip and the messages share one sky (the season); it is drawn behind them and never scrolls */}
      <div className="relative isolate flex min-h-0 flex-1 flex-col">
        {season && <VedSeasonBackdrop season={season} />}

        {!welcome && stage.strip > 0 && (
          <div className="flex shrink-0 justify-center border-b border-[#EFE8FA] pt-1.5">
            <VedCharacter size={stage.strip} mood={shown} season={season} interactive />
          </div>
        )}

        <main className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-3 py-4 sm:px-4" role="log" aria-live="polite" aria-label="Chat with Ved">
          <div className="mx-auto flex max-w-[640px] flex-col gap-3">
            {welcome && (
              <div className="flex flex-col items-center gap-3 pb-1 pt-4 text-center">
                <VedCharacter size={stage.welcome} mood={shown} season={season} interactive />
                <p className="max-w-[34ch] text-[15px] leading-relaxed text-[#3B2F58]">{WELCOME}</p>
                <div className="flex flex-wrap justify-center gap-2">
                  {SUGGESTIONS.map((s) => (
                    <button key={s} type="button" disabled={locked} onClick={() => send(s)}
                      className="rounded-full border border-[#DCCFF3] bg-white px-3.5 py-2 text-[13px] font-medium text-[#4A1FA3] transition hover:border-[#8A18FF] hover:bg-[#F4EEFC] focus-visible:outline focus-visible:outline-2 focus-visible:outline-[#8A18FF] disabled:opacity-50">
                      {s}
                    </button>
                  ))}
                </div>
              </div>
            )}

            {items.map((m) => (m.from === "student" ? (
              <div key={m.id} className="flex justify-end">
                <p className="max-w-[85%] whitespace-pre-wrap break-words rounded-2xl rounded-br-md bg-[#4A1FA3] px-3.5 py-2.5 text-[15px] leading-relaxed text-white">{m.text}</p>
              </div>
            ) : (
              <div key={m.id} className="flex items-end gap-2">
                <span className="mb-0.5 hidden shrink-0 sm:block"><VedCharacter crop="head" size={28} season={season} /></span>
                <div className="max-w-[88%] space-y-2">
                  <p className={`whitespace-pre-wrap break-words rounded-2xl rounded-bl-md px-3.5 py-2.5 text-[15px] leading-relaxed ${m.notice ? "border border-[#F3D9B8] bg-[#FFF7EC] text-[#5A3A0A]" : "border border-[#E9E0F8] bg-white text-[#160a30]"} ${lift}`}>{m.text}</p>
                  {m.actions && m.actions.length > 0 && <Actions actions={m.actions} source={source} />}
                </div>
              </div>
            )))}

            {busy && (
              <div className="flex items-end gap-2" aria-label="Ved is typing">
                <span className="mb-0.5 hidden shrink-0 sm:block"><VedCharacter crop="head" size={28} mood="thinking" season={season} /></span>
                <p className={`flex items-center gap-1.5 rounded-2xl rounded-bl-md border border-[#E9E0F8] bg-white px-4 py-3.5 ${lift}`}>
                  {[0, 1, 2].map((i) => <span key={i} className="h-2 w-2 animate-bounce rounded-full bg-[#8A18FF] motion-reduce:animate-none" style={{ animationDelay: `${i * 120}ms` }} />)}
                </p>
              </div>
            )}

            {signup && <VedAccountCard onVerified={() => { setSignup(false); void post({ resume: true }); }} />}

            {retry && !busy && (
              <button type="button" onClick={() => void post(retry)} className="self-start rounded-full border border-[#DCCFF3] bg-white px-3.5 py-1.5 text-[13px] font-medium text-[#4A1FA3] hover:bg-[#F4EEFC] focus-visible:outline focus-visible:outline-2 focus-visible:outline-[#8A18FF]">
                Try again
              </button>
            )}
            <div ref={endRef} />
          </div>
        </main>
      </div>

      <footer className="shrink-0 border-t border-[#E9E0F8] bg-white px-3 pb-[max(0.6rem,env(safe-area-inset-bottom))] pt-2.5 sm:px-4">
        <form className="mx-auto flex max-w-[640px] items-end gap-2" onSubmit={(e) => { e.preventDefault(); send(input); }}>
          <label className="sr-only" htmlFor="ved-input">Your question</label>
          <textarea id="ved-input" ref={inputRef} rows={1} value={input} maxLength={VED_TEXT_MAX} disabled={locked && !busy} placeholder={placeholder}
            onChange={(e) => setInput(e.target.value)}
            onKeyDown={(e) => { if (e.key === "Enter" && !e.shiftKey && !e.nativeEvent.isComposing) { e.preventDefault(); send(input); } }}
            className="max-h-28 min-h-[44px] flex-1 resize-none rounded-2xl border border-[#DCCFF3] bg-[#FAF8FE] px-3.5 py-2.5 text-[15px] leading-snug text-[#160a30] placeholder-[#9A8FB5] outline-none transition focus:border-[#8A18FF] focus:ring-2 focus:ring-[#8A18FF]/20 disabled:opacity-60" />
          <button type="submit" aria-label="Send" disabled={locked || !input.trim()}
            className="grid h-11 w-11 shrink-0 place-items-center rounded-full bg-[#F97D03] text-white transition hover:bg-[#E57000] focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#8A18FF] disabled:cursor-not-allowed disabled:opacity-40">
            <svg width="18" height="18" viewBox="0 0 18 18" aria-hidden><path d="M2.5 9h12M10 4l5 5-5 5" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></svg>
          </button>
        </form>
        <p className="mx-auto mt-1.5 flex max-w-[640px] justify-between text-[11px] text-[#8A80A3]">
          <span>Ved answers from Vedam&apos;s FAQ.</span>
          {input.length > VED_TEXT_MAX - 100 && <span aria-live="polite">{VED_TEXT_MAX - input.length} left</span>}
        </p>
      </footer>
    </div>
  );
}

function Actions({ actions, source }: { actions: VedAction[]; source: VedSource }) {
  const cls = "inline-flex items-center gap-1.5 rounded-full border border-[#8A18FF]/40 bg-white px-3.5 py-2 text-[13px] font-semibold text-[#4A1FA3] transition hover:bg-[#F4EEFC] focus-visible:outline focus-visible:outline-2 focus-visible:outline-[#8A18FF]";
  return (
    <div className="flex flex-wrap gap-2">
      {actions.map((a, i) => (a.type === "counsellor" ? (
        <a key={i} className={cls} href={counsellorPath(source)} target="_blank" rel="noopener" onClick={() => track("ved_counsellor_click")}>Talk to a Counsellor</a>
      ) : (
        <a key={i} className={cls} href={a.url} target="_blank" rel="noopener noreferrer" onClick={() => track("ved_link_click")}>{a.label} <span aria-hidden>↗</span></a>
      )))}
    </div>
  );
}
