"use client";

/**
 * Talk to your Counsellor (0258) · the student flow on /talk-to-counsellor.
 *
 *   not logged in            → name, email, phone → phone OTP → lead (same as Apply part 1) → question
 *   logged in, not a lead    → same form (phone already verified: no OTP) → lead → question
 *   logged in, already lead  → question straight away
 *   request already waiting  → "your question is with us" + after 24 h a reminder box (0262)
 * The question step asks for a topic first and shows that topic's FAQs (vedam.org/faqs) — decision 5.
 * The end screens say when we call, from the calling hours (9 am – 9 pm) — decision 6.
 *
 * The sign-up steps copy the Apply form (vsat-apply-form.tsx) so a lead made here is the same lead:
 * /api/vsat/lead with lead_source = "talk_to_counsellor". The question goes through
 * /api/counsellor/request → ctc_request_callback, which checks everything again in the database.
 */
import { useCallback, useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { saveProfile } from "@/lib/supabase/profile-write";
import { readUtm } from "@/lib/utm";
import { track } from "@/lib/analytics/track";
import {
  DEFAULT_HOURS, QUESTION_MAX, QUESTION_MIN, callTimingLine, checkQuestion, cleanQuestion, codeMessage, fmtIst, parseCode, reminderOpen,
  type CallHours, type CtcSource,
} from "@/lib/counsellor/request";
import { FAQS, FAQ_URL, TOPICS, type CtcTopic } from "@/lib/counsellor/faqs";
import { PLAY_MS, Seal, reducedMotion } from "@/components/referral/celebrate";

type Step = "loading" | "signup" | "otp" | "question" | "waiting" | "done";

const LEAD_SOURCE = "talk_to_counsellor";
const inputCls = "w-full rounded-xl border border-white/15 bg-white/[0.06] px-4 py-3 text-sm text-white placeholder-white/35 outline-none transition focus:border-[#00cfe5] [color-scheme:dark]";
const btnCls = "inline-flex w-full items-center justify-center rounded-xl bg-[linear-gradient(90deg,#8a18ff,#c200db)] px-5 py-3 text-sm font-semibold text-white transition hover:opacity-90 disabled:cursor-not-allowed disabled:opacity-50";
const e164 = (raw: string) => "+91" + raw.replace(/\D/g, "").slice(-10);

export const REMINDER_LENGTH_MSG = "Please write your message in 10 to 500 characters.";

type Waiting = { id: string; created_at: string; reminders: number; reminder_at: string };
type Me = { ok?: boolean; is_lead?: boolean; waiting?: Waiting | null; hours?: { start?: string; end?: string } };

function Field({ label, children }: { label: string; children: React.ReactNode }) {
  return <label className="block"><span className="mb-1.5 block text-xs font-medium text-white/60">{label}</span>{children}</label>;
}

export function TalkToCounsellor({ source }: { source: CtcSource }) {
  const [supabase] = useState(() => createClient());
  const [step, setStep] = useState<Step>("loading");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const [fullName, setFullName] = useState("");
  const [email, setEmail] = useState("");
  const [phone, setPhone] = useState("");
  const [otp, setOtp] = useState("");
  const [phoneVerified, setPhoneVerified] = useState(false);
  const [question, setQuestion] = useState("");
  const [topic, setTopic] = useState<CtcTopic | null>(null);
  const [hours, setHours] = useState<CallHours>(DEFAULT_HOURS);
  const [waiting, setWaiting] = useState<Waiting | null>(null);

  /** Read my state (lead? waiting? calling hours) and keep the parts the screens need. */
  const readMe = useCallback(async (): Promise<Me> => {
    const { data } = await supabase.rpc("ctc_my_request");
    const me = (data ?? {}) as Me;
    if (me.hours?.start && me.hours?.end) setHours({ start: me.hours.start, end: me.hours.end });
    setWaiting(me.waiting ?? null);
    return me;
  }, [supabase]);

  // where does this visitor stand? (login → lead → waiting request)
  useEffect(() => {
    let on = true;
    (async () => {
      const { data: { session } } = await supabase.auth.getSession();
      if (!session?.user) { if (on) setStep("signup"); return; }
      const me = await readMe();
      if (!on) return;
      if (me.ok && me.waiting) return setStep("waiting");
      if (me.ok && me.is_lead) return setStep("question");
      // logged in but not a lead yet: prefill from the profile, like the Apply form
      const { data: p } = await supabase.from("profiles").select("full_name,email,phone,mobile_verified").eq("id", session.user.id).maybeSingle();
      if (!on) return;
      if (p) {
        const prof = p as Record<string, unknown>;
        setFullName((prof.full_name as string) ?? "");
        setEmail((prof.email as string) ?? "");
        setPhone(((prof.phone as string) ?? "").replace(/^\+91/, ""));
        if (prof.mobile_verified) setPhoneVerified(true);
      }
      setStep("signup");
    })();
    return () => { on = false; };
  }, [supabase, readMe]);

  async function makeLead(): Promise<boolean> {
    const utm = readUtm();
    const triple = (utm.utm_source || utm.utm_medium || utm.utm_campaign)
      ? `${utm.utm_source ?? ""}/${utm.utm_medium ?? ""}/${utm.utm_campaign ?? ""}` : null;
    const { data: { session } } = await supabase.auth.getSession();
    try {
      const res = await fetch("/api/vsat/lead", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({
        accessToken: session?.access_token,
        lead: { name: fullName.trim(), email: email.trim(), phone: e164(phone),
          utm_source: utm.utm_source, utm_medium: utm.utm_medium, utm_campaign: utm.utm_campaign,
          full_utm: triple, lead_source: LEAD_SOURCE },
      }) });
      if (!res.ok) return false;
    } catch { return false; }
    track("vsat_lead_created", { surface: "talk_to_counsellor" });
    return true;
  }

  function checkDetails(): string | null {
    if (!fullName.trim()) return "Enter your full name.";
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email.trim())) return "Enter a valid email.";
    if (phone.replace(/\D/g, "").length < 10) return "Enter a valid 10-digit mobile number.";
    return null;
  }

  async function sendOtp() {
    setError(null);
    const bad = checkDetails();
    if (bad) return setError(bad);
    setBusy(true);
    // phone already verified on this login: no OTP, make the lead and go on
    if (phoneVerified) {
      const uid = (await supabase.auth.getUser()).data.user?.id;
      const { error: e1 } = await saveProfile(supabase, uid, { full_name: fullName.trim(), email: email.trim() });
      if (e1) console.warn("[ctc] prefill profile write did not confirm:", e1);
      const ok = await makeLead();
      setBusy(false);
      if (!ok) return setError("Couldn't save your details. Please try again.");
      return setStep("question");
    }
    try { await fetch("/api/auth/reclaim", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ phone: e164(phone), email: email.trim() }) }); } catch { /* best effort */ }
    const u = readUtm();
    const { error: e2 } = await supabase.auth.signInWithOtp({ phone: e164(phone), options: { data: {
      full_name: fullName.trim(), email: email.trim(), consent_given: "true",
      utm_source: u.utm_source, utm_medium: u.utm_medium, utm_campaign: u.utm_campaign,
    } } });
    setBusy(false);
    if (e2) return setError(e2.message || "Couldn't send OTP.");
    setStep("otp");
  }

  async function verify() {
    setError(null);
    if (otp.replace(/\D/g, "").length < 4) return setError("Enter the OTP.");
    setBusy(true);
    const { data, error: e1 } = await supabase.auth.verifyOtp({ phone: e164(phone), token: otp.replace(/\D/g, ""), type: "sms" });
    if (e1 || !data.user) { setBusy(false); return setError(e1?.message || "OTP didn't work."); }
    const utm = readUtm();
    const { error: vErr } = await saveProfile(supabase, data.user.id, {
      full_name: fullName.trim(), email: email.trim(), mobile_verified: true,
      utm_source: utm.utm_source ?? null, utm_medium: utm.utm_medium ?? null, utm_campaign: utm.utm_campaign ?? null,
    });
    if (vErr) console.warn("[ctc] verify profile write did not confirm:", vErr);
    track("sign_up", { method: "otp", surface: "talk_to_counsellor" });
    setPhoneVerified(true);
    // an existing lead (verified on another device before) keeps its lead as it is
    const st = await readMe();
    if (st.waiting) { setBusy(false); return setStep("waiting"); }
    if (!st.is_lead && !(await makeLead())) { setBusy(false); return setError("Couldn't save your details. Please try again."); }
    setBusy(false);
    setStep("question");
  }

  async function submitQuestion() {
    setError(null);
    if (!topic) return setError("Please choose what your question is about.");
    const chk = checkQuestion(question);
    if (!chk.ok) return setError(codeMessage(chk.code));
    setBusy(true);
    let code;
    try {
      const res = await fetch("/api/counsellor/request", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ question: chk.value, source, topic }) });
      code = parseCode(await res.json().catch(() => null));
    } catch { code = parseCode(null); }
    setBusy(false);
    if (code === "OK") { track("counsellor_request", { source, topic }); return setStep("done"); }
    if (code === "ALREADY_WAITING") { await readMe(); return setStep("waiting"); }
    if (code === "NOT_A_LEAD" || code === "NOT_LOGGED_IN") { setStep("signup"); return setError(codeMessage(code)); }
    setError(codeMessage(code));
  }

  const left = QUESTION_MAX - cleanQuestion(question).length;

  return (
    <div className="mx-auto w-full max-w-[460px] rounded-2xl border border-white/10 bg-white/[0.04] p-6 sm:p-7">
      {step === "loading" && <p className="py-10 text-center text-sm text-white/60" role="status">Loading…</p>}

      {step === "signup" && (
        <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); void sendOtp(); }}>
          <h2 className="text-lg font-semibold text-white">Your details</h2>
          <p className="text-sm text-white/60">We verify your phone number so the counsellor can call you.</p>
          <Field label="Full name"><input className={inputCls} value={fullName} onChange={(e) => setFullName(e.target.value)} autoComplete="name" maxLength={120} /></Field>
          <Field label="Email"><input className={inputCls} type="email" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="email" maxLength={200} /></Field>
          <Field label="Mobile number">
            <div className="flex items-center gap-2">
              <span className="rounded-xl border border-white/15 bg-white/[0.06] px-3 py-3 text-sm text-white/70">+91</span>
              <input className={inputCls} inputMode="numeric" value={phone} onChange={(e) => { setPhone(e.target.value.replace(/\D/g, "").slice(0, 10)); setPhoneVerified(false); }} autoComplete="tel-national" disabled={phoneVerified && !!phone} />
            </div>
          </Field>
          {error && <p className="text-sm text-[#ff8fa3]" role="alert">{error}</p>}
          <button className={btnCls} disabled={busy}>{busy ? "Please wait…" : phoneVerified ? "Continue" : "Send OTP"}</button>
        </form>
      )}

      {step === "otp" && (
        <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); void verify(); }}>
          <h2 className="text-lg font-semibold text-white">Enter the OTP</h2>
          <p className="text-sm text-white/60">Sent to +91 {phone}. <button type="button" className="text-[#00cfe5] underline" onClick={() => { setOtp(""); setError(null); setStep("signup"); }}>Change number</button></p>
          <Field label="OTP"><input className={inputCls} inputMode="numeric" autoComplete="one-time-code" value={otp} onChange={(e) => setOtp(e.target.value.replace(/\D/g, "").slice(0, 6))} /></Field>
          {error && <p className="text-sm text-[#ff8fa3]" role="alert">{error}</p>}
          <button className={btnCls} disabled={busy}>{busy ? "Verifying…" : "Verify"}</button>
        </form>
      )}

      {step === "question" && (
        <QuestionForm question={question} onQuestion={setQuestion} topic={topic} onTopic={(t) => { setTopic(t); setError(null); }}
          left={left} error={error} busy={busy} onSubmit={() => void submitQuestion()} />
      )}

      {(step === "done" || step === "waiting") && <ThankYou waiting={step === "waiting"} hours={hours} />}
      {step === "waiting" && waiting && (
        <ReminderBox waiting={waiting} onSent={(at) => setWaiting({ ...waiting, reminder_at: at, reminders: waiting.reminders + 1 })}
          onClosed={() => { setWaiting(null); setStep("question"); }} />
      )}
    </div>
  );
}

/**
 * The question step. Order (owner, 18 Dec 2026): the question box first, so a phone user sees "ask" straight away;
 * then the topic (required, so it stays above the button); then the button; then Quick answers for that topic.
 */
export function QuestionForm({ question, onQuestion, topic, onTopic, left, error, busy, onSubmit }: {
  question: string; onQuestion: (v: string) => void; topic: CtcTopic | null; onTopic: (t: CtcTopic) => void;
  left: number; error: string | null; busy: boolean; onSubmit: () => void;
}) {
  return (
    <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); onSubmit(); }}>
      <h2 className="text-lg font-semibold text-white">What would you like to ask?</h2>
      <Field label="Your question">
        <textarea className={`${inputCls} min-h-[140px] resize-y`} value={question} onChange={(e) => onQuestion(e.target.value)} maxLength={QUESTION_MAX + 50}
          placeholder="For example: fees, scholarship, the VSAT exam, campus life" />
      </Field>
      <p className={`text-right text-xs ${left < 0 ? "text-[#ff8fa3]" : "text-white/45"}`}>{left} characters left · at least {QUESTION_MIN}</p>
      <fieldset>
        <legend className="mb-2 text-xs font-medium text-white/60">Your question is about</legend>
        <div className="flex flex-wrap gap-2" role="radiogroup" aria-label="Your question is about">
          {TOPICS.map((t) => (
            <button key={t.id} type="button" role="radio" aria-checked={topic === t.id} onClick={() => onTopic(t.id)}
              className={`rounded-full border px-3.5 py-1.5 text-sm transition ${topic === t.id ? "border-[#c9a4ff] bg-[#8a18ff]/25 text-white" : "border-white/15 bg-white/[0.04] text-white/75 hover:border-white/35"}`}>
              {t.label}
            </button>
          ))}
        </div>
      </fieldset>
      {error && <p className="text-sm text-[#ff8fa3]" role="alert">{error}</p>}
      <button className={btnCls} disabled={busy}>{busy ? "Sending…" : "Request a call back"}</button>
      {topic && (
        <div className="rounded-xl border border-white/10 bg-white/[0.03] p-3">
          <p className="mb-2 text-xs font-medium text-white/60">Quick answers</p>
          <div className="space-y-1.5">
            {FAQS[topic].map((f) => (
              <details key={f.q} className="group rounded-lg px-2 py-1.5 open:bg-white/[0.04]">
                <summary className="cursor-pointer list-none text-sm text-white/85 marker:hidden">
                  <span className="mr-1.5 inline-block text-[#c9a4ff] transition group-open:rotate-90" aria-hidden>›</span>{f.q}
                </summary>
                <p className="mt-1.5 pl-4 text-sm leading-relaxed text-white/60">{f.a}</p>
              </details>
            ))}
          </div>
          <a href={FAQ_URL} target="_blank" rel="noopener noreferrer" className="mt-2 inline-block text-xs text-[#00cfe5] underline">Read all FAQs on vedam.org</a>
          <p className="mt-1 text-xs text-white/45">Still have a question? Ask a counsellor above.</p>
        </div>
      )}
    </form>
  );
}

/**
 * The end screen. Just sent → the brand wavy seal (referral page, celebrate.tsx) plays once: violet seal, orange tick,
 * sheen, ripples and confetti. Coming back while the request still waits → the same seal at rest, no animation.
 * Reduce motion → always at rest (the resting look is the animation's last frame).
 */
export function ThankYou({ waiting, hours = DEFAULT_HOURS, now }: { waiting: boolean; hours?: CallHours; now?: Date }) {
  const [play, setPlay] = useState(() => !waiting && !reducedMotion());
  useEffect(() => {
    if (!play) return;
    const t = setTimeout(() => setPlay(false), PLAY_MS);
    return () => clearTimeout(t);
  }, [play]);
  return (
    <div className="space-y-4 py-6 text-center" role="status">
      <div className="flex justify-center"><Seal size={56} play={play} burst={play} ripples={2} /></div>
      <p className="text-base font-semibold text-white">{codeMessage(waiting ? "ALREADY_WAITING" : "OK")}</p>
      <p className="text-sm text-white/60">{callTimingLine(now ?? new Date(), hours)}</p>
    </div>
  );
}

/**
 * 24-hour reminder (0262). Shown while a request waits. Opens 24 h after asking (or after the last reminder); the
 * database checks the time again (TOO_SOON) and keeps the reminder on the same request.
 */
export function ReminderBox({ waiting, onSent, onClosed, now }: {
  waiting: Waiting; onSent: (nextAt: string) => void; onClosed: () => void; now?: Date;
}) {
  const [msg, setMsg] = useState("");
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const open = reminderOpen(waiting.reminder_at, now ?? new Date());

  async function send() {
    setNote(null);
    const chk = checkQuestion(msg);
    if (!chk.ok) return setNote(chk.code === "QUESTION_LENGTH" ? REMINDER_LENGTH_MSG : codeMessage(chk.code));
    setBusy(true);
    let body: Record<string, unknown> | null = null;
    try {
      const res = await fetch("/api/counsellor/reminder", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ message: chk.value }) });
      body = await res.json().catch(() => null);
    } catch { body = null; }
    setBusy(false);
    const code = parseCode(body);
    const at = typeof body?.reminder_at === "string" ? body.reminder_at : null;
    if (code === "OK" && at) { track("counsellor_reminder", {}); setMsg(""); setNote("Reminder sent. A counsellor will call you soon."); return onSent(at); }
    if (code === "TOO_SOON" && at) return onSent(at);
    if (code === "NOT_WAITING") return onClosed();
    setNote(codeMessage(code));
  }

  return (
    <div className="mt-2 space-y-3 border-t border-white/10 pt-4 text-left">
      <p className="text-xs text-white/50">Asked on {fmtIst(waiting.created_at)}{waiting.reminders ? ` · ${waiting.reminders} reminder${waiting.reminders > 1 ? "s" : ""} sent` : ""}</p>
      {open ? (
        <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); void send(); }}>
          <p className="text-sm text-white/80">Still waiting for a call? Send us a reminder.</p>
          <textarea className={`${inputCls} min-h-[90px] resize-y`} value={msg} onChange={(e) => setMsg(e.target.value)} maxLength={QUESTION_MAX + 50}
            aria-label="Reminder message" placeholder="For example: I am still waiting for a call about my scholarship" />
          {note && <p className="text-sm text-white/70" role="status">{note}</p>}
          <button className={btnCls} disabled={busy}>{busy ? "Sending…" : "Send a reminder"}</button>
        </form>
      ) : (
        <p className="text-sm text-white/60">
          {note ?? `No call yet? You can send us a reminder after ${fmtIst(waiting.reminder_at)}.`}
        </p>
      )}
    </div>
  );
}
