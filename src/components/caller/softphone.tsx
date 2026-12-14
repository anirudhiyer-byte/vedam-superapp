"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import type PIOPIY from "@telecmi/piopiyjs";
import { shouldAutoAnswer } from "@/lib/calling/softphone-config";

/**
 * The Caller Console's browser phone (web call).
 *
 * A click-to-call in web mode rings the caller's TeleCMI softphone first, then dials the lead. This hook signs the
 * caller's own TeleCMI user in to TeleCMI's browser SDK while the Console is open, which also keeps that user
 * online. The login comes from /api/calling/softphone (only for the signed-in caller the user is mapped to); the
 * password is passed straight to the SDK and kept nowhere else on this page.
 *
 * The leg TeleCMI rings is answered by itself only within a minute after THIS tab placed a call; any other
 * incoming call shows Answer / Reject.
 */

type Phase = "off" | "connecting" | "ready" | "error";
type Line = "idle" | "incoming" | "live";

/** Answers that mean "no browser phone for this caller" — the Call button then works as before. */
const OFF_CODES = new Set(["NOT_SOFTPHONE", "no_agent", "disabled"]);

const PHONE_ERR: Record<string, string> = {
  NOT_CONFIGURED: "Browser phone isn't configured yet — ask an admin.",
  RATE_LIMITED: "Too many reconnects — wait a few minutes, then Retry.",
  NOT_LOGGED_IN: "Your session ended — sign in again.",
  FORBIDDEN: "You can't use the browser phone.",
  LOGIN_401: "TeleCMI refused the login — ask an admin to check your TeleCMI user.",
  LOGIN_405: "Your browser phone is already open in another tab or device. Close it, then Retry.",
  LOGIN_407: "TeleCMI login failed — Retry.",
  SIGNED_IN_ELSEWHERE: "Your TeleCMI user signed in somewhere else. Retry to use it here.",
  NETWORK: "Couldn't reach the server — Retry.",
  LOAD: "Couldn't load the browser phone — Retry.",
};

export type Softphone = ReturnType<typeof useSoftphone>;

export function useSoftphone(enabled: boolean) {
  const [phase, setPhase] = useState<Phase>("off");
  const [code, setCode] = useState("");
  const [line, setLine] = useState<Line>("idle");
  const [from, setFrom] = useState("");
  const [muted, setMuted] = useState(false);
  const [note, setNote] = useState("");
  const [attempt, setAttempt] = useState(0);
  const sdk = useRef<PIOPIY | null>(null);
  const expectAt = useRef<number | null>(null);

  useEffect(() => {
    if (!enabled) return;
    let alive = true;
    let phone: PIOPIY | null = null;
    const fail = (c: string) => { if (alive) { setPhase("error"); setCode(c); } };

    void (async () => {
      setPhase("connecting"); setCode(""); setNote("");
      let d: { ok?: boolean; code?: string; user_id?: string; password?: string; region?: string };
      try {
        const res = await fetch("/api/calling/softphone", { method: "POST", credentials: "same-origin", cache: "no-store" });
        d = await res.json().catch(() => ({}));
      } catch { fail("NETWORK"); return; }
      if (!alive) return;
      if (!d.ok || !d.user_id || !d.password) {
        if (OFF_CODES.has(d.code ?? "")) setPhase("off"); else fail(d.code ?? "ERROR");
        return;
      }
      let Sdk: typeof PIOPIY;
      try { Sdk = (await import("@telecmi/piopiyjs")).default; } catch { fail("LOAD"); return; }
      if (!alive) return;

      const p = new Sdk({ name: "Vedam Caller Console", debug: false, autoplay: true, ringTime: 60 });
      phone = p; sdk.current = p;
      const idle = () => { if (alive) { setLine("idle"); setMuted(false); setFrom(""); } };
      p.on("login", () => { if (alive) { setPhase("ready"); setCode(""); } });
      p.on("loginFailed", (e) => fail(`LOGIN_${e?.code ?? ""}`));
      p.on("sbc_logout", () => { idle(); fail("SIGNED_IN_ELSEWHERE"); });
      p.on("inComingCall", (c) => {
        if (!alive) return;
        setFrom(String(c?.from ?? "")); setNote("");
        if (shouldAutoAnswer(expectAt.current, Date.now())) { expectAt.current = null; p.answer(); setLine("live"); }
        else setLine("incoming");
      });
      p.on("answered", () => { if (alive) setLine("live"); });
      p.on("ended", idle);
      p.on("hangup", idle);
      p.on("mediaFailed", () => { idle(); if (alive) setNote("Microphone or audio failed — check the mic and try again."); });
      p.login(d.user_id, d.password, d.region);
    })();

    return () => {
      alive = false;
      sdk.current = null; expectAt.current = null;
      if (phone) { try { phone.removeAllListeners(); phone.logout(); } catch { /* already closed */ } }
    };
  }, [enabled, attempt]);

  /** Ask for the microphone while the caller's click still counts, so the call can be answered right away. */
  const prepare = useCallback(async () => {
    try {
      const s = await navigator.mediaDevices.getUserMedia({ audio: true });
      s.getTracks().forEach((t) => t.stop());
      return true;
    } catch { return false; }
  }, []);

  return {
    phase: enabled ? phase : ("off" as Phase),
    line, from, muted, note,
    message: phase === "error" ? (PHONE_ERR[code] ?? `Browser phone not connected (${code || "error"}).`) : "",
    prepare,
    /** Call right before asking for a click-to-call: the next ring within a minute is answered by itself. */
    expectCall: () => { expectAt.current = Date.now(); },
    cancelExpect: () => { expectAt.current = null; },
    answer: () => { sdk.current?.answer(); },
    reject: () => { sdk.current?.reject(); setLine("idle"); setFrom(""); },
    hangup: () => { sdk.current?.terminate(); },
    toggleMute: () => {
      const p = sdk.current; if (!p) return;
      if (muted) { p.unMute(); setMuted(false); } else { p.mute(); setMuted(true); }
    },
    retry: () => setAttempt((a) => a + 1),
  };
}

export function SoftphoneBar({ sp }: { sp: Softphone }) {
  if (sp.phase === "off") return null;
  return (
    <div className={`cc-sp ${sp.phase}`}>
      <span className="cc-sp-dot" />
      {sp.phase === "connecting" && <span>Browser phone: connecting…</span>}
      {sp.phase === "ready" && sp.line === "idle" && <span>Browser phone: connected — calls ring here.</span>}
      {sp.phase === "error" && <><span>{sp.message}</span><button onClick={sp.retry}>Retry</button></>}
      {sp.line === "incoming" && <>
        <span>Incoming call{sp.from ? ` from ${sp.from}` : ""}</span>
        <button className="ok" onClick={sp.answer}>Answer</button>
        <button className="no" onClick={sp.reject}>Reject</button>
      </>}
      {sp.line === "live" && <>
        <span>On call{sp.from ? ` · ${sp.from}` : ""}</span>
        <button onClick={sp.toggleMute}>{sp.muted ? "Unmute" : "Mute"}</button>
        <button className="no" onClick={sp.hangup}>Hang up</button>
      </>}
      {sp.note && <span className="cc-sp-note">{sp.note}</span>}
    </div>
  );
}
