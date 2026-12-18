"use client";

/**
 * Talk to your Counsellor (0258) · the student flow on /talk-to-counsellor.
 *
 *   not logged in            → name, email, phone → phone OTP → lead (same as Apply part 1) → question
 *   logged in, not a lead    → same form (phone already verified: no OTP) → lead → question
 *   logged in, already lead  → question straight away
 *   request already waiting  → "your question is with us"
 *
 * The sign-up steps copy the Apply form (vsat-apply-form.tsx) so a lead made here is the same lead:
 * /api/vsat/lead with lead_source = "talk_to_counsellor". The question goes through
 * /api/counsellor/request → ctc_request_callback, which checks everything again in the database.
 */
import { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { saveProfile } from "@/lib/supabase/profile-write";
import { readUtm } from "@/lib/utm";
import { track } from "@/lib/analytics/track";
import { QUESTION_MAX, QUESTION_MIN, checkQuestion, cleanQuestion, codeMessage, parseCode, type CtcSource } from "@/lib/counsellor/request";
import { PLAY_MS, Seal, reducedMotion } from "@/components/referral/celebrate";

type Step = "loading" | "signup" | "otp" | "question" | "waiting" | "done";

const LEAD_SOURCE = "talk_to_counsellor";
const inputCls = "w-full rounded-xl border border-white/15 bg-white/[0.06] px-4 py-3 text-sm text-white placeholder-white/35 outline-none transition focus:border-[#00cfe5] [color-scheme:dark]";
const btnCls = "inline-flex w-full items-center justify-center rounded-xl bg-[linear-gradient(90deg,#8a18ff,#c200db)] px-5 py-3 text-sm font-semibold text-white transition hover:opacity-90 disabled:cursor-not-allowed disabled:opacity-50";
const e164 = (raw: string) => "+91" + raw.replace(/\D/g, "").slice(-10);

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

  // where does this visitor stand? (login → lead → waiting request)
  useEffect(() => {
    let on = true;
    (async () => {
      const { data: { session } } = await supabase.auth.getSession();
      if (!session?.user) { if (on) setStep("signup"); return; }
      const { data } = await supabase.rpc("ctc_my_request");
      const me = (data ?? {}) as { ok?: boolean; is_lead?: boolean; waiting?: unknown };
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
  }, [supabase]);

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
    const { data: me } = await supabase.rpc("ctc_my_request");
    const st = (me ?? {}) as { is_lead?: boolean; waiting?: unknown };
    if (st.waiting) { setBusy(false); return setStep("waiting"); }
    if (!st.is_lead && !(await makeLead())) { setBusy(false); return setError("Couldn't save your details. Please try again."); }
    setBusy(false);
    setStep("question");
  }

  async function submitQuestion() {
    setError(null);
    const chk = checkQuestion(question);
    if (!chk.ok) return setError(codeMessage(chk.code));
    setBusy(true);
    let code;
    try {
      const res = await fetch("/api/counsellor/request", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ question: chk.value, source }) });
      code = parseCode(await res.json().catch(() => null));
    } catch { code = parseCode(null); }
    setBusy(false);
    if (code === "OK") { track("counsellor_request", { source }); return setStep("done"); }
    if (code === "ALREADY_WAITING") return setStep("waiting");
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
        <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); void submitQuestion(); }}>
          <h2 className="text-lg font-semibold text-white">What would you like to ask?</h2>
          <Field label="Your question">
            <textarea className={`${inputCls} min-h-[140px] resize-y`} value={question} onChange={(e) => setQuestion(e.target.value)} maxLength={QUESTION_MAX + 50}
              placeholder="For example: fees, scholarship, the VSAT exam, campus life" />
          </Field>
          <p className={`text-right text-xs ${left < 0 ? "text-[#ff8fa3]" : "text-white/45"}`}>{left} characters left · at least {QUESTION_MIN}</p>
          {error && <p className="text-sm text-[#ff8fa3]" role="alert">{error}</p>}
          <button className={btnCls} disabled={busy}>{busy ? "Sending…" : "Request a call back"}</button>
        </form>
      )}

      {(step === "done" || step === "waiting") && <ThankYou waiting={step === "waiting"} />}
    </div>
  );
}

/**
 * The end screen. Just sent → the brand wavy seal (referral page, celebrate.tsx) plays once: violet seal, orange tick,
 * sheen, ripples and confetti. Coming back while the request still waits → the same seal at rest, no animation.
 * Reduce motion → always at rest (the resting look is the animation's last frame).
 */
export function ThankYou({ waiting }: { waiting: boolean }) {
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
    </div>
  );
}
