"use client";

/**
 * Ved chatbot · the account card shown on the second question (owner's decisions D2, D3):
 * name + mobile number → human check (Turnstile) → OTP by SMS → Vedam account → the waiting question is answered.
 * No email is asked.
 *
 * The steps are the same ones the Apply form and Talk to a Counsellor use (vsat-auth-overlay.tsx,
 * talk-to-counsellor.tsx): /api/auth/reclaim → supabase.auth.signInWithOtp → verifyOtp → profile → /api/vsat/lead.
 * One difference, on purpose: a student who is ALREADY a lead is left exactly as they are. /api/vsat/lead rewrites
 * the lead's email and source, and this card has no email to send, so calling it for an existing lead would wipe
 * their email and change where the lead came from. Only a new student gets a lead (lead_source = "ved_chatbot").
 */
import { useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { saveProfile } from "@/lib/supabase/profile-write";
import { readUtm } from "@/lib/utm";
import { track } from "@/lib/analytics/track";
import { Turnstile } from "@/components/turnstile";
import { checkAccount, cleanPhone, e164 } from "@/lib/ved/ui";

const LEAD_SOURCE = "ved_chatbot";
const captchaRequired = !!process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY;

const inputCls = "w-full rounded-xl border border-[#DCCFF3] bg-white px-3.5 py-2.5 text-[15px] text-[#160a30] placeholder-[#9A8FB5] outline-none transition focus:border-[#8A18FF] focus:ring-2 focus:ring-[#8A18FF]/20";
const btnCls = "inline-flex w-full items-center justify-center rounded-xl bg-[#F97D03] px-4 py-2.5 text-[15px] font-semibold text-white transition hover:bg-[#E57000] focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-[#8A18FF] disabled:cursor-not-allowed disabled:opacity-50";

export function VedAccountCard({ onVerified }: { onVerified: () => void }) {
  const [supabase] = useState(() => createClient());
  const [step, setStep] = useState<"details" | "otp">("details");
  const [name, setName] = useState("");
  const [phone, setPhone] = useState("");
  const [otp, setOtp] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [captchaToken, setCaptchaToken] = useState<string | null>(null);
  const [captchaKey, setCaptchaKey] = useState(0);

  async function sendOtp() {
    setError(null);
    const bad = checkAccount(name, phone);
    if (bad) return setError(bad);
    if (captchaRequired && !captchaToken) return setError("Please complete the human check.");
    setBusy(true);
    // clear an unverified leftover account on this number (best effort, same as the Apply form)
    try { await fetch("/api/auth/reclaim", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ phone: e164(phone) }) }); } catch { /* best effort */ }
    const u = readUtm();
    const { error: err } = await supabase.auth.signInWithOtp({
      phone: e164(phone),
      options: {
        shouldCreateUser: true, channel: "sms",
        captchaToken: captchaToken || undefined,
        data: { full_name: name.trim(), consent_given: "true", utm_source: u.utm_source, utm_medium: u.utm_medium, utm_campaign: u.utm_campaign },
      },
    });
    setBusy(false);
    setCaptchaToken(null); setCaptchaKey((k) => k + 1); // a human-check token works once
    if (err) return setError(err.message || "Could not send the code. Please try again.");
    track("ved_otp_sent");
    setStep("otp");
  }

  /** A lead for a NEW student only (see the note at the top). true = there is a lead now. */
  async function ensureLead(userId: string, accessToken: string | undefined): Promise<boolean> {
    const { data: me } = await supabase.rpc("ctc_my_request"); // existing function: tells us whether this login is already a lead
    if ((me as { is_lead?: boolean } | null)?.is_lead) return true;
    const { error: pErr } = await saveProfile(supabase, userId, { full_name: name.trim(), mobile_verified: true });
    if (pErr) console.warn("[ved] profile write did not confirm");
    const { data: prof } = await supabase.from("profiles").select("email").eq("id", userId).maybeSingle();
    const email = ((prof as { email?: string | null } | null)?.email || "").trim() || undefined;
    const utm = readUtm();
    const triple = utm.utm_source || utm.utm_medium || utm.utm_campaign ? `${utm.utm_source ?? ""}/${utm.utm_medium ?? ""}/${utm.utm_campaign ?? ""}` : undefined;
    const body = JSON.stringify({
      accessToken,
      lead: { name: name.trim(), email, phone: e164(phone), utm_source: utm.utm_source, utm_medium: utm.utm_medium, utm_campaign: utm.utm_campaign, full_utm: triple, lead_source: LEAD_SOURCE },
    });
    for (let attempt = 0; attempt < 3; attempt++) {
      try {
        const res = await fetch("/api/vsat/lead", { method: "POST", headers: { "Content-Type": "application/json" }, body });
        if (res.ok) { track("vsat_lead_created", { surface: "ved_chatbot" }); return true; }
      } catch { /* network blip: retry */ }
      if (attempt < 2) await new Promise((r) => setTimeout(r, 600));
    }
    return false;
  }

  async function verify() {
    setError(null);
    const code = otp.replace(/\D/g, "");
    if (code.length < 4) return setError("Enter the code we sent you.");
    setBusy(true);
    const { data, error: err } = await supabase.auth.verifyOtp({ phone: e164(phone), token: code, type: "sms" });
    if (err || !data.user) { setBusy(false); return setError(err?.message || "That code did not work. Please try again."); }
    track("sign_up", { method: "otp", surface: "ved_chatbot" });
    const ok = await ensureLead(data.user.id, data.session?.access_token);
    if (!ok) console.warn("[ved] lead creation did not confirm after retries"); // the student is logged in: do not block the answer
    setBusy(false);
    onVerified();
  }

  return (
    <div className="rounded-2xl border border-[#E3D8F6] bg-white p-4 shadow-[0_8px_24px_-12px_rgba(43,19,92,0.25)]" role="group" aria-label="Create your Vedam account">
      {step === "details" ? (
        <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); void sendOtp(); }} noValidate>
          <div>
            <p className="text-[15px] font-semibold text-[#160a30]">One quick step to keep chatting</p>
            <p className="mt-0.5 text-[13px] leading-snug text-[#5E5478]">Verify your mobile number and I will answer your question right away.</p>
          </div>
          <label className="block">
            <span className="mb-1 block text-xs font-medium text-[#5E5478]">Full name</span>
            <input className={inputCls} value={name} onChange={(e) => setName(e.target.value)} autoComplete="name" maxLength={80} placeholder="Your name" />
          </label>
          <label className="block">
            <span className="mb-1 block text-xs font-medium text-[#5E5478]">Mobile number</span>
            <span className="flex items-center gap-2">
              <span className="rounded-xl border border-[#DCCFF3] bg-[#F7F3FD] px-3 py-2.5 text-[15px] text-[#5E5478]" aria-hidden>+91</span>
              <input className={inputCls} value={phone} onChange={(e) => setPhone(e.target.value.replace(/[^\d\s+-]/g, "").slice(0, 16))} inputMode="numeric" autoComplete="tel-national" placeholder="10-digit number" />
            </span>
          </label>
          {captchaRequired && <Turnstile onToken={setCaptchaToken} resetKey={captchaKey} />}
          {error && <p className="text-[13px] text-[#C0261B]" role="alert">{error}</p>}
          <button type="submit" className={btnCls} disabled={busy || (captchaRequired && !captchaToken)}>{busy ? "Sending…" : "Send code"}</button>
          <p className="text-[11px] leading-snug text-[#8A80A3]">By continuing you agree to be contacted by Vedam about admissions.</p>
        </form>
      ) : (
        <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); void verify(); }} noValidate>
          <div>
            <p className="text-[15px] font-semibold text-[#160a30]">Enter the code</p>
            <p className="mt-0.5 text-[13px] leading-snug text-[#5E5478]">
              Sent by SMS to +91 {cleanPhone(phone)}.{" "}
              <button type="button" className="font-medium text-[#8A18FF] underline" onClick={() => { setOtp(""); setError(null); setStep("details"); }}>Change number</button>
            </p>
          </div>
          <label className="block">
            <span className="sr-only">Code from the SMS</span>
            <input className={`${inputCls} text-center text-lg tracking-[0.4em]`} value={otp} onChange={(e) => setOtp(e.target.value.replace(/\D/g, "").slice(0, 6))} inputMode="numeric" autoComplete="one-time-code" placeholder="••••••" autoFocus />
          </label>
          {error && <p className="text-[13px] text-[#C0261B]" role="alert">{error}</p>}
          <button type="submit" className={btnCls} disabled={busy}>{busy ? "Checking…" : "Verify and continue"}</button>
        </form>
      )}
    </div>
  );
}
