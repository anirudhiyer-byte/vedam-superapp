"use client";
import { useCallback, useEffect, useRef, useState, type ReactNode } from "react";
import Link from "next/link";
import Image from "next/image";
import { createClient } from "@/lib/supabase/client";
import { track } from "@/lib/analytics/track";
import { VsatFormFill } from "@/components/vsat/vsat-form-fill";
import { HelpBox } from "@/components/vsat/help-box";
import { ReferFriendCard } from "@/components/referral/refer-friend-card";
import { VsatEmailOverlay } from "@/components/vsat/vsat-email-overlay";
import { InterviewCard } from "@/components/vsat/interview-card";
import { offerPayable, type EnrollApp } from "@/lib/payments/enroll-fee";
import { ArrowLeft, ArrowRight, BookOpen, Books, Check, ChevronDown, ChevronRight, ChevronUp, ClipboardPen, FileText, GraduationCap, Hourglass, Lock, Mail, MailCheck, Receipt, Award, Target, Timer, Users, Zap } from "@/components/vsat/icons";
import { LaunchMessages, MockCard, SlotCard, StartExamButton, ui, useExamDates, useExamLaunch, useNow } from "@/components/vsat/vsat-exam-block";
import { examWindow, istParts, timeLeft } from "@/lib/vsat/exam-window";
import { couponErrorText, parseQuoteReferral, referralAppliedText, type QuoteReferral } from "@/lib/referral/checkout-view";

type IconC = typeof ArrowRight;

const RESULT_STAGES = ["vsat_cleared", "vsat_not_cleared", "interview_selected", "interview_rejected", "counselling_done", "offer_released", "offer_cancelled", "enrolled"];

type App = Record<string, unknown> | null;
type Lead = Record<string, unknown> | null;
type Quote = { base: number; discount: number; net: number; within24h: boolean; windowEndsAt: string | null; couponCode?: string | null; couponDiscount?: number; earlyReg?: boolean; earlyRegDiscount?: number; autoDiscount?: number } | null;

type CashfreeCheckout = { checkout: (o: { paymentSessionId: string; redirectTarget?: string }) => void };
declare global { interface Window { Cashfree?: (opts: { mode: string }) => CashfreeCheckout } }

/** Lazy-load the Cashfree v3 web SDK and return an initialised checkout instance. */
function loadCashfree(mode: string): Promise<CashfreeCheckout> {
  return new Promise((resolve, reject) => {
    if (typeof window === "undefined") return reject(new Error("no window"));
    if (window.Cashfree) return resolve(window.Cashfree({ mode }));
    const s = document.createElement("script");
    s.src = "https://sdk.cashfree.com/js/v3/cashfree.js";
    s.async = true;
    s.onload = () => (window.Cashfree ? resolve(window.Cashfree({ mode })) : reject(new Error("Cashfree SDK unavailable")));
    s.onerror = () => reject(new Error("Could not load the payment SDK"));
    document.head.appendChild(s);
  });
}

// #11: pay + date-selection + form fill run in parallel, so they collapse into one
// "Apply" step; then Give VSAT (flipped by the Wheebox result callback), then the rest.
// Short labels for the horizontal stepper (redesign, Dec 2026). Step 1 "Registered" and step 2 "VSAT Application"
// as asked by ma'am (9 Dec 2026; were "Applied" and "Pay · date · form").
const MILESTONES = [
  { key: "started", label: "Registered" },
  { key: "apply", label: "VSAT Application" },
  { key: "exam", label: "Give VSAT" },
  { key: "result", label: "Result" },
  { key: "interview", label: "Interview" },
  { key: "counselling", label: "Counselling" },
  { key: "enrolled", label: "Enroll" },
];

// Campus is asked AFTER VSAT is cleared (not in the /vsat form). Same options as src/lib/vsat/stage-updates.ts.
// "No preference" was removed (owner, 9 Dec 2026): a student must pick Pune or Gurugram.
const CAMPUSES = ["Ajeenkya DY Patil University — Pune", "Sushant University — Gurugram"];

function activeIndex(appl: string | undefined): number {
  if (appl === "enrolled") return 6;
  if (appl === "offer_released" || appl === "counselling_done" || appl === "offer_cancelled") return 5;
  if (appl === "interview_selected" || appl === "interview_rejected") return 4;
  if (appl === "vsat_cleared" || appl === "vsat_not_cleared") return 3;
  if (appl === "slot_selected") return 2;
  return 1; // applicant → Apply phase (pay / date / form)
}

/** Live HH:MM:SS left until `endsAt` (ISO); null once elapsed. Ticks every second. */
function useCountdown(endsAt: string | null): string | null {
  const [, tick] = useState(0);
  useEffect(() => {
    if (!endsAt) return;
    const id = setInterval(() => tick((n) => n + 1), 1000);
    return () => clearInterval(id);
  }, [endsAt]);
  if (!endsAt) return null;
  const ms = new Date(endsAt).getTime() - Date.now();
  if (ms <= 0) return null;
  const totalH = Math.floor(ms / 3_600_000), d = Math.floor(totalH / 24), h = totalH % 24;
  const m = Math.floor((ms % 3_600_000) / 60_000), s = Math.floor((ms % 60_000) / 1000);
  return `${d > 0 ? `${d}d ` : ""}${String(h).padStart(2, "0")}:${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}`;
}

// ── brand tokens (light, restrained: gradient only on the hero) ──────────────
// ink #1b1030 · muted #6c6485 · grey text #7a7291 (≥ 4.5:1) · line #ece8f4 · violet #8a18ff · page #f6f4fa
const HERO_GRAD = "linear-gradient(104deg,#f97d03 0%,#c200db 52%,#8a18ff 100%)";
const card = ui.card;

/** The two offer letters (Early Intake): the university's provisional offer (OL1) and Vedam's (OL2). */
function OfferLetterLinks({ className }: { className: string }) {
  return (
    <div className="flex flex-wrap gap-x-5">
      <a href="/api/vsat/offer-letter?letter=ol1" className={className}>Download University Offer Letter (PDF)</a>
      <a href="/api/vsat/offer-letter?letter=ol2" className={className}>Download Vedam Offer Letter (PDF)</a>
    </div>
  );
}
const leadCard = `${card} border-t-[3px] border-t-[#8a18ff]`;
const btn = "inline-flex items-center justify-center gap-2 rounded-[12px] bg-[#8a18ff] px-5 py-2.5 text-sm font-semibold text-white transition hover:bg-[#7312e0] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#8a18ff]/40 focus-visible:ring-offset-2 disabled:opacity-50";
const btnGhost = "inline-flex items-center justify-center gap-2 rounded-[12px] border border-[#ece8f4] bg-white px-4 py-2 text-sm font-semibold text-[#1b1030] transition hover:border-[#8a18ff] disabled:opacity-50";
const pillGood = "inline-flex items-center gap-1.5 rounded-md bg-[#eafaf1] px-2.5 py-1 text-xs font-bold text-[#177a46]";
const pillOrange = "inline-flex items-center gap-1.5 rounded-md bg-[#fff3e6] px-2.5 py-1 text-xs font-bold text-[#b26a00]";
const iconTint = "grid h-9 w-9 shrink-0 place-items-center rounded-[10px] bg-[#f2ebfd] text-[#8a18ff]";
const plural = (n: number, one: string, many: string) => (n === 1 ? one : many);

const firstName = (s: string) => (s || "").trim().split(/\s+/)[0] || "";

export function VsatDashboard({ isAdmin = false, initialApp = null, initialLead = null }: { isAdmin?: boolean; initialApp?: App; initialLead?: Lead } = {}) {
  const [supabase] = useState(() => createClient());
  const [app, setApp] = useState<App>(initialApp);
  const [lead, setLead] = useState<Lead>(initialLead);
  // Account panel "Verify email" (Dec 2026, moved off /apply): verified comes from the server (/api/vsat/me).
  const [emailState, setEmailState] = useState<{ email: string | null; verified: boolean } | null>(null);
  const [emailOpen, setEmailOpen] = useState(false);
  const [quote, setQuote] = useState<Quote>(null);
  const [coupon, setCoupon] = useState("");
  const [appliedCode, setAppliedCode] = useState<string | undefined>(undefined);
  const [couponMsg, setCouponMsg] = useState<{ ok: boolean; text: string } | null>(null);
  // Phase 4: the friend's referral offer (prefilled code + countdown), only after the server matched them to the invite
  const [referral, setReferral] = useState<QuoteReferral | null>(null);
  // Prefilled from the server? Then render populated immediately; load() still runs to
  // refresh and fetch the (best-effort) quote, but it no longer blocks first paint.
  const [loading, setLoading] = useState(initialApp === null);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const [note, setNote] = useState("");
  const [fillOpen, setFillOpen] = useState(false);
  // When the applicant taps "Continue/Fill the form", the form mounts further down the page —
  // scroll to it so it's clear the form opened (previously it just appeared below the fold).
  const formRef = useRef<HTMLDivElement>(null);
  // openForm (Start exam's "fill the form first" popup, the slot card's "Fill the form") also scrolls when the
  // form is already on the page (in progress), where setting fillOpen again would change nothing.
  const [formJump, setFormJump] = useState(0);
  const openForm = () => { setFillOpen(true); setFormJump((n) => n + 1); };
  useEffect(() => { if (fillOpen || formJump) formRef.current?.scrollIntoView({ behavior: "smooth", block: "start" }); }, [fillOpen, formJump]);
  const [perfAtt, setPerfAtt] = useState(1);
  // Server says this applicant closed attempt 1 in a terminal-fail state and may re-sit (₹500).
  const [secondEligible, setSecondEligible] = useState(false);
  // the pipeline stage itself (the legacy application stage has no value for PI cleared) — 0179 counselling mode
  const [pipe, setPipe] = useState<{ stage: string; status: string; attempt_no: number } | null>(null);
  const [examFlags, setExamFlags] = useState<{ mock: boolean; exam: boolean }>({ mock: false, exam: true });
  const [journeyOpen, setJourneyOpen] = useState(false); // mobile: journey timeline collapsed by default
  // Admin-only demo: lets staff skip the real payment to walk the post-pay flow.
  // Not a bypass of the pay screen — the admin still sees "Pay", with a Simulate
  // button below it. Persisted per browser so a refresh keeps them past the gate.
  const [simPaid, setSimPaid] = useState(false);
  useEffect(() => { try { if (isAdmin && localStorage.getItem("vsat_admin_sim_paid") === "1") setSimPaid(true); } catch { /* ignore */ } }, [isAdmin]);
  // The dashboard rendered server-side, so clear the one-shot reauth-reload guard (see DashboardReauth).
  useEffect(() => { try { sessionStorage.removeItem("vsat_dash_reauth"); } catch { /* ignore */ } }, []);
  function simulatePayment() {
    try { localStorage.setItem("vsat_admin_sim_paid", "1"); } catch { /* ignore */ }
    setSimPaid(true);
    setNote("Simulated payment (admin) — the exam/application flow is unlocked. This does not create a real payment.");
  }
  // Clears the admin simulation (browser-only flag — no DB payment exists) so you drop
  // back to the real unpaid state and can pay for real.
  function resetSimulation() {
    try { localStorage.removeItem("vsat_admin_sim_paid"); } catch { /* ignore */ }
    setSimPaid(false);
    setNote("Simulated payment cleared — back to unpaid. You can now pay for real.");
  }

  const load = useCallback(async () => {
    const { data: { session } } = await supabase.auth.getSession();
    if (!session) { setLoading(false); return; }
    const opts = { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ accessToken: session.access_token }) };
    // Fire both calls together — the quote only feeds the early-bird banner / pay amount,
    // so it must not block the main dashboard data. This roughly halves the load wait
    // (noticeable on the form→dashboard hand-off).
    const [meR, qR] = await Promise.allSettled([
      fetch("/api/vsat/me", opts),
      fetch("/api/payments/vsat-quote", opts),
    ]);
    try {
      if (meR.status === "fulfilled") { const j = await meR.value.json(); if (j.ok) { setApp(j.app); setLead(j.lead); setSecondEligible(j.secondAttemptEligible === true); setPipe(j.pipeline ?? null);setExamFlags(j.examFlags ?? { mock: false, exam: true }); setEmailState(j.emailStatus ?? null); } }
    } catch { /* ignore */ }
    try {
      if (qR.status === "fulfilled") {
        const qj = await qR.value.json();
        if (qj.ok) {
          const ref = parseQuoteReferral(qj.referral);
          setQuote({ base: qj.base, discount: qj.discount, net: qj.net, within24h: qj.within24h, windowEndsAt: qj.windowEndsAt, earlyReg: qj.earlyReg, earlyRegDiscount: qj.earlyRegDiscount, autoDiscount: qj.autoDiscount, couponCode: ref?.code ?? null, couponDiscount: ref ? qj.couponDiscount : 0 });
          // the invite link this browser opened: prefill the code (the server re-checks it at payment)
          setReferral(ref);
          if (ref) { setCoupon(ref.code); setAppliedCode(ref.code); setCouponMsg({ ok: true, text: referralAppliedText(ref) }); }
        }
      }
    } catch { /* banner is best-effort */ }
    setLoading(false);
  }, [supabase]);

  // On a Cashfree return, confirm server-side then clean the URL. Two flows:
  //   ?pay=return         -> VSAT fee        (/api/payments/vsat-status)
  //   ?pay=enroll_return  -> enrollment fee  (/api/payments/enroll-status)
  useEffect(() => {
    (async () => {
      const url = new URL(window.location.href);
      const flow = url.searchParams.get("pay");
      if (flow !== "return" && flow !== "enroll_return") { void load(); return; }
      const orderId = url.searchParams.get("order");
      const endpoint = flow === "enroll_return" ? "/api/payments/enroll-status" : "/api/payments/vsat-status";
      const { data: { session } } = await supabase.auth.getSession();
      if (orderId && session) {
        setNote("Confirming your payment…");
        try {
          const res = await fetch(endpoint, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ accessToken: session.access_token, orderId }) });
          const j = await res.json();
          setNote(j.ok && j.status === "paid" ? "Payment successful." : j.status === "already_paid" ? "" : "Payment not completed. You can try again.");
        } catch { setNote("Could not confirm payment. Refresh in a moment."); }
      }
      window.history.replaceState({}, "", "/apply/dashboard");
      void load();
    })();
  }, [supabase, load]);

  async function startPayment() {
    setBusy(true); setErr("");
    track("vsat_pay_click");
    try {
      const { data: { session } } = await supabase.auth.getSession();
      const res = await fetch("/api/payments/vsat-create-order", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ accessToken: session?.access_token, code: appliedCode }) });
      const j = await res.json();
      if (!j.ok) { setBusy(false); return setErr(j.error === "already_paid" ? "You've already paid." : j.error || "Could not start payment."); }
      const cashfree = await loadCashfree(j.mode || "sandbox");
      cashfree.checkout({ paymentSessionId: j.paymentSessionId, redirectTarget: "_self" });
      // browser now navigates to Cashfree; on return the effect above confirms.
    } catch (e) {
      setBusy(false);
      setErr(String((e as Error)?.message || "Payment could not start."));
    }
  }

  // Second attempt: pay ₹500, then re-sit the VSAT. Eligibility is enforced server-side.
  async function startSecondAttempt() {
    setBusy(true); setErr("");
    track("vsat_pay2_click");
    try {
      const { data: { session } } = await supabase.auth.getSession();
      const res = await fetch("/api/payments/vsat-second-attempt-order", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ accessToken: session?.access_token }) });
      const j = await res.json();
      if (!j.ok) {
        setBusy(false);
        return setErr(j.error === "already_paid" ? "Your second attempt is already paid." : j.error === "not_eligible_for_retry" ? "A second attempt isn't available right now." : j.error === "attempt1_not_paid" ? "Finish your first attempt payment first." : "Could not start payment.");
      }
      const cashfree = await loadCashfree(j.mode || "sandbox");
      cashfree.checkout({ paymentSessionId: j.paymentSessionId, redirectTarget: "_self" });
      // browser now navigates to Cashfree; on return the effect above confirms.
    } catch (e) {
      setBusy(false);
      setErr(String((e as Error)?.message || "Payment could not start."));
    }
  }

  async function applyCoupon() {
    const code = coupon.trim();
    const { data: { session } } = await supabase.auth.getSession();
    if (!session) return;
    try {
      const q = await fetch("/api/payments/vsat-quote", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ accessToken: session.access_token, code }) });
      const qj = await q.json();
      if (!qj.ok) { setCouponMsg({ ok: false, text: "Couldn't check that code." }); return; }
      setQuote({ base: qj.base, discount: qj.discount, net: qj.net, within24h: qj.within24h, windowEndsAt: qj.windowEndsAt, couponCode: qj.coupon?.code ?? null, couponDiscount: qj.couponDiscount, earlyReg: qj.earlyReg, earlyRegDiscount: qj.earlyRegDiscount, autoDiscount: qj.autoDiscount });
      const c = qj.coupon;
      const ref = parseQuoteReferral(qj.referral);
      setReferral(ref);
      if (!code) { setAppliedCode(ref?.code); setCouponMsg(ref ? { ok: true, text: referralAppliedText(ref) } : null); if (ref) setCoupon(ref.code); return; }
      if (c?.accepted) {
        setAppliedCode(c.code);
        setCouponMsg({ ok: true, text: ref ? referralAppliedText(ref) : c.extraOff > 0 ? `Coupon applied — ₹${c.extraOff} extra off` : "Valid, but your early-bird discount is already higher." });
      } else {
        setAppliedCode(undefined);
        setCouponMsg({ ok: false, text: couponErrorText(c?.error) });
      }
    } catch { setCouponMsg({ ok: false, text: "Couldn't check that code." }); }
  }

  async function downloadApplicationPdf() {
    const { data: { session } } = await supabase.auth.getSession();
    if (!session) return;
    window.open(`/api/vsat/application-pdf?token=${encodeURIComponent(session.access_token)}`, "_blank", "noopener");
  }

  // After the popup confirms the code: the server copies the VERIFIED login email onto the profile,
  // lead and application (nothing typed is trusted), then the dashboard reloads to show "Email verified".
  async function onEmailVerified() {
    setEmailOpen(false);
    const { data: { session } } = await supabase.auth.getSession();
    if (!session) return;
    try {
      const r = await fetch("/api/vsat/email-verified", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ accessToken: session.access_token }) });
      const j = await r.json().catch(() => ({ ok: false }));
      setNote(j.ok ? "Email verified." : "Your email was confirmed, but we couldn't update your application. Please refresh the page.");
    } catch { setNote("Your email was confirmed, but we couldn't update your application. Please refresh the page."); }
    void load();
  }

  async function startEnrollment() {
    setBusy(true); setErr("");
    track("vsat_enroll_click");
    try {
      const { data: { session } } = await supabase.auth.getSession();
      const res = await fetch("/api/payments/enroll-create-order", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ accessToken: session?.access_token }) });
      const j = await res.json();
      if (!j.ok) { setBusy(false); return setErr(j.error === "already_enrolled" ? "You're already enrolled." : j.error === "offer_expired" ? "Your offer has expired — please contact the admissions team." : j.error || "Could not start enrollment."); }
      const cashfree = await loadCashfree(j.mode || "sandbox");
      cashfree.checkout({ paymentSessionId: j.paymentSessionId, redirectTarget: "_self" });
    } catch (e) {
      setBusy(false);
      setErr(String((e as Error)?.message || "Enrollment could not start."));
    }
  }

  // Applicant-side stage save (campus choice post-VSAT-cleared) — /api/vsat/stage
  // whitelists campus_applied; payment fields stay server-only.
  const saveStage = useCallback(async (updates: Record<string, unknown>) => {
    setBusy(true); setErr("");
    const { data: { session } } = await supabase.auth.getSession();
    const res = await fetch("/api/vsat/stage", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ accessToken: session?.access_token, updates }) });
    const j = await res.json(); setBusy(false);
    if (!j.ok) return setErr(j.error || "Couldn't save. Try again.");
    await load();
  }, [supabase, load]);

  // 0179: Online / Offline counselling, chosen at PI cleared. The database checks everything (own application only,
  // PI cleared / Counselling scheduled, not after the counselling is submitted); this only shows its answer.
  const saveCounsellingMode = useCallback(async (mode: "online" | "offline") => {
    setBusy(true); setErr("");
    const { error } = await supabase.rpc("vsat_set_counselling_mode", { p: { mode } });
    setBusy(false);
    if (error) {
      return setErr(error.message === "ALREADY_COUNSELLED" ? "Your counselling is already done, so the mode can't be changed now."
        : error.message === "WRONG_STAGE" ? "The counselling mode can be chosen once you've cleared the interview."
        : "Couldn't save. Try again.");
    }
    await load();
  }, [supabase, load]);

  // live 24h countdown, shown for everyone while the early-bird window is open
  // (hook must run before any early return)
  const countdown = useCountdown(quote?.within24h ? quote?.windowEndsAt ?? null : null);
  // Phase 4: time left on the friend's referral offer
  const referralLeft = useCountdown(referral?.expiresAt ?? null);
  // #3 live countdown to the booked exam slot (null until a date is picked / after it passes)
  const examLeft = useCountdown(app ? ((app as Record<string, string>).vsat_slot_datetime_1 || null) : null);
  // Exam dates / clock / test launcher — shared by the hero card and the slot + mock cards (hooks stay above the early returns).
  const paidEarly = !!app && ((app as Record<string, unknown>).payment_stage_1 === "payment_approved" || (isAdmin && simPaid));
  const { dates } = useExamDates(paidEarly);
  const now = useNow();
  const launcher = useExamLaunch(load);
  const { clear: clearLaunch } = launcher;
  // Once a test is completed, drop any lingering launch link / note (re-opening a finished test errors on Wheebox).
  const mockGiven = (app as Record<string, unknown> | null)?.mock_given === true;
  const examGivenFlag = (app as Record<string, unknown> | null)?.exam_given === true;
  useEffect(() => { if (mockGiven || examGivenFlag) clearLaunch(); }, [mockGiven, examGivenFlag, clearLaunch]);

  const WRAP = "mx-auto max-w-[1360px] px-4 py-5 sm:px-6 lg:px-10 lg:py-7";
  const BackBar = (
    <div className="mb-5 flex items-center justify-between">
      <Image src="/vedam-logo.png" alt="Vedam School of Technology" width={200} height={70} className="h-8 w-auto" priority />
      <Link href="/apply" className="inline-flex items-center gap-2 rounded-[12px] border border-[#ece8f4] bg-white px-3.5 py-2 text-sm font-semibold text-[#1b1030] transition hover:border-[#8a18ff]"><ArrowLeft size={16} />Back</Link>
    </div>
  );

  if (loading) return <div className="min-h-screen bg-[#f6f4fa]"><div className={WRAP}>{BackBar}<div className="py-10 text-[#6c6485]">Loading your dashboard…</div></div></div>;
  if (!app) return <div className="min-h-screen bg-[#f6f4fa]"><div className={WRAP}>{BackBar}<div className="py-10 text-[#1b1030]">No VSAT application found. <a href="/apply" className="inline-flex items-center gap-1 font-semibold text-[#8a18ff] underline">Start one <ArrowRight size={15} /></a></div></div></div>;

  const a = app as Record<string, string>;
  const ao = app as Record<string, unknown>;
  const l = (lead as Record<string, string>) ?? {};
  const pay = a.payment_stage_1, appl = a.application_stage_1;
  // Admins/staff bypass payment so they can walk the full exam demo without paying.
  const paid = pay === "payment_approved" || (isAdmin && simPaid);
  // #4: the Attempt 1/2 pills (left rail) pick which attempt's journey + results show;
  // the live action panel below always stays on the current attempt.
  const attempt2Unlocked = !!a.payment_stage_2 && a.payment_stage_2 !== "payment_not_initiated";
  const viewAppl = a[`application_stage_${perfAtt}`] || (perfAtt === 1 ? appl : "");
  const idx = activeIndex(viewAppl);
  const payAmount = quote?.net ?? 1000;
  const showDiscount = !!quote && quote.discount > 0 && !paid;

  // enrollment / offer gate (same rule as the server's offerPayable)
  const enrollApp: EnrollApp = {
    enrollment_stage: (ao.enrollment_stage as string) ?? null,
    application_stage_1: appl,
    scholarship_percentage: ao.scholarship_percentage != null ? Number(ao.scholarship_percentage) : null,
    offer_released_at: (ao.offer_released_at as string) ?? null,
    offer_expires_at: (ao.offer_expires_at as string) ?? null,
    offer_cancelled: ao.offer_cancelled === true,
  };
  const enrolled = appl === "enrolled" || ao.enrollment_stage === "approved";
  const canEnroll = offerPayable(enrollApp).ok;
  const offerIssued = ao.scholarship_percentage != null && !!ao.offer_released_at;
  const offerActive = offerIssued && ao.offer_cancelled !== true;
  const letterLink = "mt-3 inline-block text-sm font-semibold text-[#7312e0] underline underline-offset-2 hover:text-[#8a18ff]";
  const inExamPhase = paid && !RESULT_STAGES.includes(appl);
  const vps = ao.vps_score != null ? Number(ao.vps_score) : null;
  const hasResults = vps != null || RESULT_STAGES.includes(appl);

  // personalisation
  const name = firstName(l.registered_name || "");
  const appId = l.public_id || a.application_no || a.application_id || "—";
  const campus = (a.campus_applied as string) || l.campus_preference || (a.campus_preference as string) || (a.campus as string) || "";
  const stream = (a.stream as string) || "";

  // quick links — offer letter appears only once an offer is live, drops if cancelled.
  // Mock test is "coming soon" (locked for everyone) until the Wheebox callback is live.
  const DOCS = "/vedam-one/docs";
  // brochures served from the public Supabase 'vsat-docs' bucket — one link per campus
  // (campus isn't chosen at signup, so both are offered)
  const SB = process.env.NEXT_PUBLIC_SUPABASE_URL || "";
  const bHref = (f: string) => (SB ? `${SB}/storage/v1/object/public/vsat-docs/${f}` : undefined);
  const formSubmitted = !!((a.form_data as { _meta?: { submitted?: boolean } } | undefined)?._meta?.submitted);
  // Right-rail resources (redesign): grouped Prepare / Documents / Account. Paid-only items stay locked until paid.
  type Res = { label: string; icon: IconC; href?: string; ext?: boolean; onClick?: () => void; locked?: boolean; badge?: string; aside?: string };
  const toMock = () => document.getElementById("vsat-mock")?.scrollIntoView({ behavior: "smooth", block: "start" });
  const resources: { group: string; items: Res[]; note?: string }[] = [
    { group: "Prepare", note: !paid ? "Unlock after you pay the VSAT fee." : undefined, items: [
      // Mock: "Soon" while the mock flag is off; then paid applicants in the exam phase jump to the mock card.
      !examFlags.mock ? { label: "Mock test", icon: ClipboardPen, locked: true, badge: "Soon" }
        : ao.mock_given === true ? { label: "Mock test", icon: ClipboardPen, onClick: inExamPhase ? toMock : undefined, badge: "Done", locked: !inExamPhase }
        : { label: "Mock test", icon: ClipboardPen, onClick: toMock, locked: !inExamPhase },
      { label: "Sample papers", icon: FileText, href: `${DOCS}/vsat-sample-paper.pdf`, ext: true, locked: !paid },
      { label: "Prep kit", icon: Books, href: `${DOCS}/vsat-prep-kit.pdf`, ext: true, locked: !paid },
    ] },
    { group: "Documents", items: [
      // NOTE: the brochure objects in the vsat-docs bucket are stored with a doubled ".pdf.pdf" extension
      // (uploaded manually that way). If they're re-uploaded with clean names, drop the extra ".pdf" here.
      { label: "Pune campus brochure", icon: BookOpen, href: bHref("adypu-pune-brochure.pdf.pdf"), ext: true },
      { label: "Gurugram campus brochure", icon: BookOpen, href: bHref("sushant-gurugram-brochure.pdf.pdf"), ext: true },
      ...(formSubmitted ? [{ label: "Application PDF", icon: Receipt, onClick: downloadApplicationPdf } as Res] : []),
      ...(offerActive
        ? [{ label: "University offer letter", icon: Award, href: "/api/vsat/offer-letter?letter=ol1" } as Res, { label: "Vedam offer letter", icon: Award, href: "/api/vsat/offer-letter?letter=ol2" } as Res]
        : [{ label: "Offer letters", icon: Lock, locked: true, aside: "After counselling" } as Res]),
    ] },
    { group: "Account", items: [
      ...(!emailState ? [] : emailState.verified
        ? [{ label: "Email verified", icon: MailCheck, badge: "Done" } as Res]
        : [{ label: "Verify email", icon: MailCheck, onClick: () => setEmailOpen(true), aside: "Not verified" } as Res]),
      { label: "My payments", icon: Receipt, href: "/apply/dashboard/payments" },
      { label: "My communications", icon: Mail, href: "/apply/dashboard/communications" },
    ] },
  ];

  // ── performance rows per attempt (student-facing; raw marks stay admin-only) ──
  const buildRows = (att: number) => {
    const applN = att === 1 ? appl : (a[`application_stage_${att}`] || "");
    const vpsRaw = a[`vps_score_${att}`];
    const vpsN = vpsRaw != null && vpsRaw !== "" ? Number(vpsRaw) : att === 1 ? vps : null;
    const schRaw = a[`scholarship_pct_${att}`] ?? (att === 1 ? (ao.scholarship_percentage as string | number | null) : null);
    const has = vpsN != null || RESULT_STAGES.includes(applN);
    const rows: { icon: IconC; title: string; desc: string; value: ReactNode }[] = [];
    if (!has) return { has, rows };
    rows.push({
      icon: Target, title: `VSAT · ${applN === "vsat_not_cleared" ? "not cleared" : "cleared"}`, desc: "VSAT Performance Score",
      value: vpsN != null ? <span className="tabular-nums">{vpsN}<small className="text-xs font-semibold text-[#6c6485]">/10</small></span> : <span className="text-[#a79fbd]">—</span>,
    });
    if (["interview_selected", "interview_rejected", "counselling_done", "offer_released", "offer_cancelled", "enrolled"].includes(applN)) {
      const sel = applN !== "interview_rejected";
      rows.push({ icon: Users, title: "Interview", desc: "Admissions panel", value: <span className={sel ? pillGood : "inline-flex items-center rounded-md bg-[#fdeaea] px-2.5 py-1 text-xs font-bold text-[#d14343]"}>{sel ? "Selected" : "Not selected"}</span> });
    }
    if (schRaw != null && schRaw !== "") rows.push({ icon: GraduationCap, title: "Counselling", desc: "Scholarship offered", value: <span className="tabular-nums">{String(schRaw)}%</span> });
    return { has, rows };
  };
  const perf = buildRows(perfAtt);

  // ── hero card: the booked slot (countdown + Start exam), else this stage's next step ──
  const win = examWindow(ao, dates, now ?? 0);
  const booked = inExamPhase && win.slotSelected;
  const examGiven = ao.exam_given === true;
  const formDone = a.form_status === "completed" || formSubmitted;
  const jump = (id: string) => () => document.getElementById(id)?.scrollIntoView({ behavior: "smooth", block: "start" });
  type Next = { title: string; sub?: string; cta?: { text: string; to: string } };
  const counsellingAsk = !!pipe && (pipe.stage === "pi_cleared" || pipe.stage === "counselling_scheduled") && pipe.status === "active";
  const firstDate = dates[0];
  const next: Next | null = booked ? null
    : !paid ? { title: "Pay your VSAT fee", sub: "Unlocks your exam date, mock test and application form.", cta: { text: `Pay ₹${payAmount}`, to: "vsat-action" } }
    : inExamPhase ? { title: "Book your VSAT date",
        sub: firstDate ? (() => { const p = istParts(new Date(firstDate.startAt).getTime()); return `${firstDate.label} opens ${p.wd}, ${p.dayMon} · ${p.time}`; })() : "Pick the date you'll take the VSAT.",
        cta: { text: "Select exam date", to: "vsat-slot" } }
    : enrolled ? { title: "You're enrolled", sub: "Welcome to Vedam! Our team will reach out with your joining details." }
    : canEnroll ? { title: "Enroll and block your seat", sub: `Scholarship ${String(ao.scholarship_percentage)}% offered.`, cta: { text: "Enroll now", to: "vsat-action" } }
    : offerIssued ? { title: "Your offer is no longer active", sub: "Contact the admissions team if you still wish to enroll." }
    : counsellingAsk ? { title: "Choose your counselling mode", sub: "Online or offline — you can change it until the session.", cta: { text: "Choose mode", to: "vsat-counselling" } }
    : appl === "vsat_cleared" && !campus ? { title: "Choose your campus", sub: "You've cleared VSAT — pick a campus to move to the interview.", cta: { text: "Choose campus", to: "vsat-action" } }
    : appl === "interview_selected" ? { title: "Your interview", cta: { text: "See interview details", to: "vsat-action" } }
    : secondEligible ? { title: "Take VSAT again", sub: "A second attempt is available.", cta: { text: "See details", to: "vsat-second" } }
    : appl === "vsat_not_cleared" || appl === "interview_rejected" ? { title: appl === "vsat_not_cleared" ? "VSAT result" : "Interview result", cta: { text: "See result", to: "vsat-action" } }
    : hasResults ? { title: appl === "vsat_cleared" ? "You've cleared VSAT" : appl === "counselling_done" ? "Counselling done" : "Offer released", sub: "Watch your email/WhatsApp for the next step." }
    : null;
  const left = now !== null && win.startMs > now ? timeLeft(win.startMs, now) : null;
  const startP = win.startMs ? istParts(win.startMs) : null;
  const stepNo = idx + 1;
  const Progress = (
    <span className="flex items-center gap-2 whitespace-nowrap text-xs font-semibold text-[#6c6485]">
      <span className="h-1.5 w-[64px] overflow-hidden rounded-full bg-[#ece6f7]"><span className="block h-full rounded-full" style={{ width: `${(stepNo / MILESTONES.length) * 100}%`, background: "linear-gradient(90deg,#f97d03,#8a18ff)" }} /></span>
      Step {stepNo} of {MILESTONES.length}
    </span>
  );
  const resRow = "flex w-full items-center gap-3 rounded-[12px] px-1 py-2.5 text-left text-sm font-semibold transition";

  return (
    <div className="min-h-screen bg-[#f6f4fa] text-[#1b1030]">
      <div className={WRAP}>
        {BackBar}

        {/* ── hero: personal greeting + the one thing to do next (the single gradient moment) ── */}
        <section className="relative overflow-hidden rounded-[24px] p-5 text-white sm:px-[30px] sm:py-[26px]" style={{ background: HERO_GRAD }}>
          <div className="pointer-events-none absolute inset-0 bg-[radial-gradient(60%_120%_at_85%_0%,rgba(255,255,255,0.18),transparent_60%)]" />
          <div className="relative flex flex-col gap-5 lg:flex-row lg:items-center lg:gap-7">
            <div className="min-w-0 flex-1">
              <p className="text-sm font-medium opacity-90">Welcome back,</p>
              <h1 className="mt-1 font-display text-[clamp(22px,3.4vw,30px)] font-extrabold leading-tight tracking-[-0.02em] text-balance">
                {name ? `${name}, ` : ""}your VSAT journey is on track.
              </h1>
              <div className="mt-3.5 flex flex-wrap gap-2">
                <span className="inline-flex items-center gap-1.5 rounded-[10px] border border-white/30 bg-white/[0.15] px-2.5 py-[5px] text-[12.5px] font-semibold"><span className="opacity-80">App ID</span> <span className="tabular-nums">{appId}</span></span>
                {campus && <span className="inline-flex items-center gap-1.5 rounded-[10px] border border-white/30 bg-white/[0.15] px-2.5 py-[5px] text-[12.5px] font-semibold"><span className="opacity-80">Campus</span> {campus}</span>}
                {stream && <span className="inline-flex items-center gap-1.5 rounded-[10px] border border-white/30 bg-white/[0.15] px-2.5 py-[5px] text-[12.5px] font-semibold"><span className="opacity-80">Stream</span> {stream}</span>}
              </div>
            </div>

            {(booked || next) && (
              <div className="w-full rounded-[18px] bg-white/[0.97] px-[18px] py-4 text-[#1b1030] shadow-[0_18px_40px_-20px_rgba(30,0,60,0.55)] lg:w-[420px] lg:shrink-0">
                {booked ? (
                  <>
                    <p className="flex items-center gap-1.5 text-xs font-bold text-[#7312e0]"><Timer size={14} strokeWidth={2} />{examGiven ? "Your VSAT is submitted" : "Your VSAT is booked"}</p>
                    <p className="mt-1.5 font-display text-[17px] font-bold">{win.sel ? `${win.sel.label} · ` : ""}{startP ? `${startP.wd}, ${startP.dayMon} · ${startP.time}` : "Your slot"}</p>
                    {examGiven ? (
                      <p className="mt-2 text-[13px] text-[#6c6485]">We&apos;ll share your result after evaluation.</p>
                    ) : left && !win.inWindow ? (
                      <div className="mt-3 grid grid-cols-3 gap-2.5" aria-label={`Starts in ${left.d} days ${left.h} hours ${left.m} minutes`}>
                        {([[left.d, plural(left.d, "day", "days")], [left.h, plural(left.h, "hr", "hrs")], [left.m, "min"]] as const).map(([n, u]) => (
                          <div key={u} className="rounded-[12px] bg-[#f6f3fc] py-2 text-center">
                            <b className="block font-display text-2xl font-extrabold leading-[1.1] tracking-[-0.02em] tabular-nums">{n}</b>
                            <span className="text-[11.5px] font-semibold text-[#6c6485]">{u}</span>
                          </div>
                        ))}
                      </div>
                    ) : win.inWindow && examFlags.exam ? (
                      <p className="mt-2 text-[13px] font-semibold text-[#177a46]">Your exam is open — start when you&apos;re ready.</p>
                    ) : win.windowClosed ? (
                      <p className="mt-2 text-[13px] font-semibold text-[#c53a3a]">Your exam window has closed.</p>
                    ) : null}
                    <div className="mt-3.5 flex flex-wrap items-center justify-between gap-x-2 gap-y-3">
                      <StartExamButton win={win} launcher={launcher} examEnabled={examFlags.exam} isAdmin={isAdmin} examGiven={examGiven} from="hero" showOpensAt formDone={formDone} onFillForm={openForm} />
                      {Progress}
                    </div>
                    <LaunchMessages launcher={launcher} at="hero" className="mt-2" />
                  </>
                ) : next ? (
                  <>
                    <p className="flex items-center gap-1.5 text-xs font-bold text-[#7312e0]"><ArrowRight size={14} strokeWidth={2} />{next.cta ? "Your next step" : "Where you are"}</p>
                    <p className="mt-1.5 font-display text-[17px] font-bold">{next.title}</p>
                    {next.sub && <p className="mt-0.5 text-[13px] text-[#6c6485]">{next.sub}</p>}
                    <div className="mt-3.5 flex flex-wrap items-center justify-between gap-3">
                      {next.cta ? <button onClick={jump(next.cta.to)} className={btn}>{next.cta.text} <ArrowRight size={16} /></button> : <span />}
                      {Progress}
                    </div>
                  </>
                ) : null}
              </div>
            )}
          </div>
        </section>

        {/* ── journey: horizontal stepper (desktop), current step + expandable list (phone) ── */}
        <nav aria-label="Your admission steps" className="mt-[18px] rounded-[18px] border border-[#ece8f4] bg-white px-4 py-3.5 sm:px-5">
          {attempt2Unlocked && (
            <div className="mb-3 flex items-center gap-2">
              {[1, 2].map((n) => (
                <button key={n} onClick={() => setPerfAtt(n)} aria-pressed={perfAtt === n}
                  className={`rounded-full border px-3 py-1 text-xs font-bold transition ${perfAtt === n ? "border-[#8a18ff] bg-[#8a18ff] text-white" : "border-[#ece8f4] text-[#6c6485] hover:border-[#8a18ff]"}`}>
                  Attempt {n}
                </button>
              ))}
            </div>
          )}
          <ol className="hidden items-center lg:flex">
            {MILESTONES.map((m, i) => {
              const done = i < idx, cur = i === idx, last = i === MILESTONES.length - 1;
              return (
                <li key={m.key} className={`flex items-center gap-2.5 ${last ? "" : "flex-1"} text-[13.5px] font-semibold ${cur ? "text-[#1b1030]" : done ? "text-[#6c6485]" : "text-[#7a7291]"}`} aria-current={cur ? "step" : undefined}>
                  <span className={`grid h-[26px] w-[26px] shrink-0 place-items-center rounded-full border-[1.5px] font-display text-xs font-bold ${done ? "border-[#1f9d57] bg-[#1f9d57] text-white" : cur ? "border-[#8a18ff] bg-[#8a18ff] text-white shadow-[0_0_0_4px_#f3ecfe]" : "border-[#ece8f4] bg-white text-[#7a7291]"}`}>
                    {done ? <Check size={13} strokeWidth={2.8} /> : i + 1}
                  </span>
                  <span className="whitespace-nowrap">
                    {m.label}
                    {cur && <small className="block text-[11px] font-semibold text-[#7312e0]">{i === 2 && booked && startP ? `${startP.dayMon}, ${startP.time}` : "You're here"}</small>}
                  </span>
                  {!last && <span className={`mx-3 h-0.5 flex-1 rounded-full ${done ? "bg-[#1f9d57]" : "bg-[#ece8f4]"}`} />}
                </li>
              );
            })}
          </ol>
          <div className="lg:hidden">
            {!journeyOpen ? (
              <>
                <div className="flex items-center gap-3">
                  <span className="grid h-[26px] w-[26px] shrink-0 place-items-center rounded-full bg-[#8a18ff] font-display text-xs font-bold text-white shadow-[0_0_0_4px_#f3ecfe]">{stepNo}</span>
                  <div className="min-w-0 flex-1">
                    <p className="text-[11.5px] font-semibold text-[#6c6485]">Step {stepNo} of {MILESTONES.length}</p>
                    <p className="font-display text-[15px] font-bold">{MILESTONES[idx].label}{idx === 2 && booked && startP ? <span className="font-semibold text-[#7312e0]"> · {startP.dayMon}</span> : null}</p>
                  </div>
                </div>
                <div className="mt-3 grid grid-cols-7 gap-1" aria-hidden="true">
                  {MILESTONES.map((m, i) => <span key={m.key} className={`h-[5px] rounded-full ${i < idx ? "bg-[#1f9d57]" : i === idx ? "bg-[#8a18ff]" : "bg-[#ece8f4]"}`} />)}
                </div>
                <button onClick={() => setJourneyOpen(true)} className="mt-3 inline-flex items-center gap-1 text-xs font-bold text-[#7312e0]">View all {MILESTONES.length} steps <ChevronDown size={14} /></button>
              </>
            ) : (
              <>
                <ol>
                  {MILESTONES.map((m, i) => (
                    <li key={m.key} className="flex items-start gap-3" aria-current={i === idx ? "step" : undefined}>
                      <div className="flex flex-col items-center">
                        <span className={`grid h-[25px] w-[25px] place-items-center rounded-full border-[1.5px] font-display text-[11px] font-bold ${i < idx ? "border-[#1f9d57] bg-[#1f9d57] text-white" : i === idx ? "border-[#8a18ff] bg-[#8a18ff] text-white shadow-[0_0_0_4px_#f3ecfe]" : "border-[#ece8f4] bg-white text-[#7a7291]"}`}>{i < idx ? <Check size={13} strokeWidth={2.6} /> : i + 1}</span>
                        {i < MILESTONES.length - 1 && <span className={`my-[3px] w-0.5 flex-1 ${i < idx ? "bg-[#1f9d57]" : "bg-[#ece8f4]"}`} style={{ minHeight: 19 }} />}
                      </div>
                      <span className={`pb-3 pt-[3px] text-[13.5px] ${i === idx ? "font-bold text-[#1b1030]" : i < idx ? "text-[#6c6485]" : "text-[#7a7291]"}`}>
                        {m.label}{i === idx && <small className="mt-0.5 block text-[11.5px] font-semibold text-[#7312e0]">You&apos;re here</small>}
                      </span>
                    </li>
                  ))}
                </ol>
                <button onClick={() => setJourneyOpen(false)} className="mt-1 inline-flex items-center gap-1 text-xs font-bold text-[#6c6485]">Show less <ChevronUp size={14} /></button>
              </>
            )}
          </div>
        </nav>

        <div className="mt-5 grid items-start gap-5 lg:mt-[22px] lg:grid-cols-[minmax(0,1fr)_340px] lg:grid-rows-[auto_1fr] lg:gap-x-[22px] lg:gap-y-0">
          {/* Refer a friend, rendered once (owner, 21 Dec 2026): seen without scrolling. Phones: right under the steps bar.
              Desktop: top of the right column. Renders nothing unless the database says this applicant may refer
              (referral_my_status); the wrapper then hides itself (empty:hidden), so no gap is left behind. */}
          <div className="empty:hidden lg:col-start-2 lg:row-start-1 lg:mb-[22px]">
            <ReferFriendCard variant="light" />
          </div>

          {/* MAIN · banners, this stage's action, the exam cards, form / performance */}
          <main className="flex min-w-0 flex-col gap-5 lg:col-start-1 lg:row-span-2 lg:row-start-1 lg:gap-[22px]">
            {isAdmin && simPaid && (
              <div className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-amber-300 bg-amber-50 p-3 text-sm text-amber-800">
                <span className="inline-flex items-center gap-2"><Zap size={16} />Admin: a <b>simulated</b> payment is active (not a real payment).</span>
                <button onClick={resetSimulation} className="rounded-lg border border-amber-400 bg-white px-3 py-1.5 text-xs font-semibold text-amber-800 hover:bg-amber-100"><span className="inline-flex items-center gap-1">Reset simulation <ArrowRight size={13} /> pay for real</span></button>
              </div>
            )}
            {note && <div className="rounded-xl border border-[#8a18ff]/25 bg-[#f6f0ff] p-3 text-sm font-medium text-[#7312e0]">{note}</div>}
            {countdown && !paid && (
              <div className="flex items-center gap-2 rounded-xl border border-[#f3d79a] bg-[#fff6e6] px-3.5 py-2.5 text-[13px] font-semibold text-[#b26a00]">
                <Hourglass size={16} /><span><b className="tabular-nums text-sm">{countdown}</b> left on your early-bird window{showDiscount ? ` — pay now to save ₹${quote?.discount}.` : "."}</span>
              </div>
            )}
            {/* #3 exam countdown — appears once a date is booked and still upcoming */}
            {examLeft && !formSubmitted && (
              <div className="rounded-xl border border-[#f3c89a] bg-[#fff6e6] px-3.5 py-3">
                <p className="flex items-start gap-2 text-[13px] font-semibold text-[#b26a00]">
                  <Timer size={16} className="mt-px" /><span>Your VSAT is in <b className="tabular-nums text-sm">{examLeft}</b> — finish your application form now, or you can&apos;t sit the test.</span>
                </p>
                <button onClick={() => setFillOpen(true)}
                  className="mt-2.5 inline-flex items-center gap-1 rounded-lg bg-[#b26a00] px-4 py-2 text-[13px] font-bold text-white transition hover:bg-[#8a5200]">
                  {a.form_status === "in_progress" ? "Continue the form" : "Fill the form"} <ArrowRight size={15} />
                </button>
              </div>
            )}

            {/* action box */}
            {!paid ? (
              <div id="vsat-action" className={`${leadCard} scroll-mt-4`}>
                <div className="flex flex-wrap items-center justify-between gap-2.5">
                  <h2 className="font-display text-[19px] font-extrabold">Pay your VSAT fee</h2>
                </div>
                <p className="mt-1.5 text-sm text-[#6c6485]">Unlocks your exam slot, mock tests and the application form.</p>
                <div className="mt-3 flex items-baseline gap-2.5">
                  <span className="font-display text-[27px] font-extrabold tabular-nums">₹{payAmount}</span>
                  {showDiscount && <span className="text-base text-[#7a7291] line-through tabular-nums">₹{quote?.base}</span>}
                  {showDiscount && <span className={pillOrange}>₹{quote?.discount} off</span>}
                </div>
                {quote?.earlyReg && !paid && (
                  <p className="mt-2 flex items-start gap-1.5 rounded-xl border border-[#cdeedd] bg-[#eafaf1] px-3 py-2 text-[13px] font-semibold text-[#1f7a4d]">
                    <GraduationCap size={16} className="mt-px" /><span>
                      {quote.autoDiscount && quote.autoDiscount > 0
                        ? `VSAT early registrant — ₹${quote.autoDiscount} early-bird + ₹${quote.earlyRegDiscount} early-registration = ₹${quote.discount} off`
                        : `VSAT early-registration bonus — ₹${quote.discount} off your form fee`}
                    </span>
                  </p>
                )}
                {/* manual coupon — codes are never shown here (the student types one in), except a referral code that the server matched to this friend (Phase 4) */}
                <div className="mt-3">
                  <div className="flex gap-2">
                    <input value={coupon} onChange={(e) => setCoupon(e.target.value.toUpperCase())} placeholder="Have a coupon code?" aria-label="Coupon code"
                      className="min-w-0 flex-1 rounded-xl border border-[#e3ddf0] bg-white px-3 py-2 text-sm font-semibold uppercase tracking-wide placeholder:font-normal placeholder:normal-case placeholder:tracking-normal placeholder:text-[#7a7291] focus:border-[#8a18ff] focus:outline-none" />
                    <button onClick={applyCoupon} type="button" className="shrink-0 rounded-xl border border-[#8a18ff]/35 bg-[#f6f0ff] px-4 py-2 text-sm font-bold text-[#7312e0] transition hover:bg-[#efe6ff]">Apply</button>
                  </div>
                  {couponMsg && <p className={`mt-1.5 text-xs font-semibold ${couponMsg.ok ? "text-[#177a46]" : "text-[#c53a3a]"}`}>{couponMsg.text}</p>}
                  {referral && referralLeft && appliedCode === referral.code && (
                    <p className="mt-1.5 flex items-center gap-1.5 text-xs font-semibold text-[#b26a00]">
                      <Hourglass size={14} /><span>Referral offer ends in <b className="tabular-nums">{referralLeft}</b></span>
                    </p>
                  )}
                </div>
                <button onClick={startPayment} disabled={busy} className={`${btn} mt-4`}>{busy ? "Starting…" : `Pay ₹${payAmount}`}</button>
                {pay === "payment_initiated" && <p className="mt-3 text-xs text-[#b26a00]">Payment initiated — if you didn&apos;t complete it, click Pay to try again.</p>}
                {pay === "payment_failed" && <p className="mt-3 text-xs text-[#c53a3a]">Last payment failed. You can try again.</p>}
                {isAdmin && (
                  <div className="mt-4 border-t border-dashed border-[#d9d2ef] pt-3">
                    <button onClick={simulatePayment} className="w-full rounded-xl border border-[#8a18ff]/35 bg-[#f6f0ff] px-4 py-2.5 text-sm font-semibold text-[#7312e0] transition hover:bg-[#efe6ff]"><span className="inline-flex items-center justify-center gap-2"><Zap size={16} />Simulate payment &amp; continue (admin)</span></button>
                    <p className="mt-1.5 text-[11px] text-[#7a7291]">Admin-only. Skips the real payment to walk the next screens — no real payment is created.</p>
                  </div>
                )}
              </div>
            ) : inExamPhase ? (
              <div id="vsat-exam" className="flex scroll-mt-4 flex-col gap-5 lg:gap-[22px]">
                {/* the VSAT slot first, then the (optional) mock test (asked 9 Dec 2026) */}
                <SlotCard app={ao} dates={dates} win={win} now={now} launcher={launcher} examEnabled={examFlags.exam} mockEnabled={examFlags.mock}
                  isAdmin={isAdmin} formDone={formDone} onFillForm={openForm} onGoToMock={toMock} onChange={load} />
                <MockCard app={ao} launcher={launcher} mockEnabled={examFlags.mock} isAdmin={isAdmin} />
              </div>
            ) : enrolled ? (
              <div id="vsat-action" className={`${card} scroll-mt-4 border-[#1f9d57]/30 bg-[#f1fbf5]`}>
                <h2 className="font-display text-[19px] font-extrabold text-[#177a46]">You&apos;re enrolled</h2>
                <p className="mt-2 text-sm text-[#2b135c]/70">Welcome to Vedam! Our team will reach out with your joining details.</p>
                {offerActive && <OfferLetterLinks className={letterLink} />}
              </div>
            ) : canEnroll ? (
              <div id="vsat-action" className={`${leadCard} scroll-mt-4`}>
                <h2 className="font-display text-[19px] font-extrabold">You&apos;re offered admission</h2>
                <p className="mt-1.5 text-sm text-[#6c6485]">
                  Scholarship <b className="text-[#1b1030]">{String(ao.scholarship_percentage)}%</b>. Block your seat by paying the Seat Blocking Fee of ₹{Number(ao.enrollment_amount ?? 50000).toLocaleString("en-IN")}.
                  {ao.offer_expires_at ? <> Offer valid till <b className="text-[#1b1030]">{new Date(String(ao.offer_expires_at)).toLocaleString()}</b>.</> : null}
                </p>
                <button onClick={startEnrollment} disabled={busy} className={`${btn} mt-4`}>{busy ? "Starting…" : "Pay Seat Blocking Fee"}</button>
                {ao.enrollment_stage === "initiated" && <p className="mt-3 text-xs text-[#b26a00]">Payment initiated. Click Pay Seat Blocking Fee to complete it.</p>}
                {ao.enrollment_stage === "failed" && <p className="mt-3 text-xs text-[#c53a3a]">Last enrollment payment failed. You can try again.</p>}
                <OfferLetterLinks className={letterLink} />
              </div>
            ) : offerIssued ? (
              <div id="vsat-action" className={`${card} scroll-mt-4 border-[#f3d79a] bg-[#fff6e6]`}>
                <h2 className="font-display text-[19px] font-extrabold text-[#b26a00]">Your offer is no longer active</h2>
                <p className="mt-2 text-sm text-[#b26a00]">The enrollment window for your offer has closed. Please contact the admissions team if you still wish to enroll.</p>
              </div>
            ) : appl === "vsat_not_cleared" || appl === "interview_rejected" ? (
              <div id="vsat-action" className={`${card} scroll-mt-4`}>
                <h2 className="font-display text-[19px] font-extrabold">{appl === "vsat_not_cleared" ? "VSAT result" : "Interview result"}</h2>
                <p className="mt-2 text-sm text-[#6c6485]">Thank you for appearing. You weren&apos;t selected to proceed this time. The admissions team will share details and any next options.</p>
              </div>
            ) : appl === "vsat_cleared" && !campus ? (
              // #1: campus is chosen here (post-VSAT-cleared), not in the /vsat form
              <div id="vsat-action" className={`${leadCard} scroll-mt-4`}>
                <h2 className="font-display text-[19px] font-extrabold">You&apos;ve cleared VSAT — choose your campus</h2>
                <p className="mt-1.5 text-sm text-[#6c6485]">Select your preferred campus to move ahead to the interview.</p>
                <div className="mt-4 space-y-2">
                  {CAMPUSES.map((c) => (
                    <button key={c} onClick={() => saveStage({ campus_applied: c })} disabled={busy} className="block w-full rounded-xl border border-[#ece8f4] bg-white px-4 py-3 text-left text-sm font-semibold transition hover:border-[#8a18ff] disabled:opacity-50">{c}</button>
                  ))}
                </div>
              </div>
            ) : appl === "interview_selected" ? (
              // #1: "Join interview" only clickable once a campus is selected
              <div id="vsat-action" className={`${leadCard} scroll-mt-4`}>
                {/* heading + time + Join button by state; the link opens from 10 minutes before the start until the end (vsat_my_interview) */}
                <InterviewCard campus={campus || null} campuses={CAMPUSES} onPickCampus={(c) => saveStage({ campus_applied: c })} picking={busy} />
              </div>
            ) : hasResults ? (
              <div id="vsat-action" className={`${card} scroll-mt-4 border-[#1f9d57]/30 bg-[#f1fbf5]`}>
                <h2 className="font-display text-[19px] font-extrabold text-[#177a46]">
                  {appl === "vsat_cleared" ? "You've cleared VSAT" : appl === "counselling_done" ? "Counselling done" : "Offer released"}
                </h2>
                <p className="mt-2 text-sm text-[#2b135c]/70">You&apos;re progressing through the admissions funnel. Watch your email/WhatsApp for the next step.</p>
              </div>
            ) : null}

            {/* 0179: Mode of counselling, asked from PI cleared until the counselling is done */}
            {counsellingAsk && (
              <div id="vsat-counselling" className={`${leadCard} scroll-mt-4`}>
                <h2 className="font-display text-[19px] font-extrabold">Mode of counselling</h2>
                <p className="mt-1.5 text-sm text-[#6c6485]">
                  {a.counselling_mode ? "You can change this until your counselling session is done." : "How would you like to attend your counselling session?"}
                </p>
                <div className="mt-4 grid grid-cols-2 gap-2">
                  {(["online", "offline"] as const).map((m) => (
                    <button key={m} onClick={() => saveCounsellingMode(m)} disabled={busy} aria-pressed={a.counselling_mode === m}
                      className={`rounded-xl border px-4 py-3 text-sm font-semibold transition disabled:opacity-50 ${a.counselling_mode === m ? "border-[#8a18ff] bg-[#f4ecff] text-[#5b0fb3]" : "border-[#ece8f4] bg-white hover:border-[#8a18ff]"}`}>
                      {m === "online" ? "Online" : "Offline"}
                    </button>
                  ))}
                </div>
              </div>
            )}

            {/* Second attempt: shown whenever the server says attempt 1 closed in a terminal-fail
                state (VSAT/PI/counselling, not-cleared or no-show) and attempt 2 isn't paid yet. */}
            {secondEligible && (
              <div id="vsat-second" className={`${card} scroll-mt-4 border-[#f3d79a] bg-[#fff6e6]`}>
                <h2 className="font-display text-[19px] font-extrabold text-[#b26a00]">Take VSAT again</h2>
                <p className="mt-2 text-sm text-[#b26a00]">You can take a second attempt — pay a one-time ₹500 fee, pick a new exam date and go through the journey again. Your first attempt stays on record.</p>
                <button onClick={startSecondAttempt} disabled={busy} className={`${btn} mt-4`}>{busy ? "Starting…" : "Start 2nd attempt · pay ₹500"}</button>
                {a.payment_stage_2 === "payment_initiated" && <p className="mt-3 text-xs text-[#b26a00]">Second-attempt payment initiated — click to complete it.</p>}
                {a.payment_stage_2 === "payment_failed" && <p className="mt-3 text-xs text-[#c53a3a]">Last payment failed. You can try again.</p>}
              </div>
            )}

            {/* secondary slot: application form in exam phase → performance summary after results.
                Once booked, a submitted form shows as a tick in the slot card's "Before your exam" list instead. */}
            {inExamPhase ? (
              a.form_status === "completed" ? (
                booked ? null : <div className={card}><p className="flex items-center gap-2 text-sm font-semibold text-[#177a46]"><span className={pillGood}><Check size={13} strokeWidth={2.6} />Submitted</span> Application form</p></div>
              ) : fillOpen || a.form_status === "in_progress" ? (
                <div ref={formRef} style={{ scrollMarginTop: 16 }}><VsatFormFill onDone={() => { setFillOpen(false); void load(); }} /></div>
              ) : (
                <div className={card}>
                  <div className="flex flex-wrap items-center justify-between gap-2.5">
                    <h3 className="font-display text-[15.5px] font-bold">Application form</h3>
                  </div>
                  <p className="mt-1.5 text-sm text-[#6c6485]">Basic details, academics, parents, documents, consent. Required before you can take VSAT.</p>
                  <button onClick={() => setFillOpen(true)} disabled={busy} className={`${btnGhost} mt-4`}>Start form <ArrowRight size={16} /></button>
                </div>
              )
            ) : hasResults ? (
              <div className={card}>
                <h3 className="font-display text-[15.5px] font-bold">Your performance <span className="font-semibold text-[#7a7291]">· Attempt {perfAtt}</span></h3>
                <div className="mt-3">
                  {perf.has ? (
                    <div className="flex flex-col gap-2.5">
                      {perf.rows.map((r, i) => (
                        <div key={i} className="flex items-center gap-3 rounded-xl border border-[#ece8f4] p-3">
                          <span className={iconTint}><r.icon size={18} /></span>
                          <div className="min-w-0 flex-1"><div className="font-display text-[13.5px] font-bold">{r.title}</div><div className="text-xs text-[#6c6485]">{r.desc}</div></div>
                          <div className="font-display text-[15px] font-extrabold">{r.value}</div>
                        </div>
                      ))}
                    </div>
                  ) : (
                    <div className="rounded-xl border border-dashed border-[#ece8f4] px-3.5 py-6 text-center text-[13px] text-[#7a7291]">No Attempt {perfAtt} results yet.{perfAtt === 2 ? " If a re-attempt is granted, it will appear here." : ""}</div>
                  )}
                </div>
              </div>
            ) : null}

            {err && <p className="text-xs text-[#c53a3a]">{err}</p>}
          </main>

          {/* RIGHT · resources + help */}
          <aside className="flex flex-col gap-5 lg:col-start-2 lg:row-start-2 lg:gap-[22px]">
            <section className={card} aria-labelledby="vsat-resources">
              <h2 id="vsat-resources" className="font-display text-[15px] font-bold">Resources</h2>
              {resources.map((g) => (
                <div key={g.group}>
                  <p className="mb-1 mt-4 text-xs font-bold text-[#7a7291]">{g.group}</p>
                  <ul className="divide-y divide-[#f2eff7]">
                    {g.items.map((r) => {
                      const tile = <span className={`grid h-[34px] w-[34px] shrink-0 place-items-center rounded-[10px] ${r.locked ? "bg-[#f6f4fa] text-[#b9b2cb]" : "bg-[#f3ecfe] text-[#8a18ff]"}`}><r.icon size={17} /></span>;
                      const end = r.badge ? <span className="ml-auto rounded-full bg-[#f3ecfe] px-[9px] py-[3px] text-[11px] font-bold text-[#7312e0]">{r.badge}</span>
                        : r.aside ? <span className="ml-auto text-xs font-semibold text-[#7a7291]">{r.aside}</span>
                        : r.locked ? <Lock size={15} className="ml-auto text-[#b9b2cb]" />
                        : <ChevronRight size={16} className="ml-auto text-[#7a7291]" />;
                      const body = <>{tile}<span className="min-w-0 flex-1 truncate">{r.label}</span>{end}</>;
                      if (r.locked) return <li key={r.label}><span aria-disabled="true" className={`${resRow} cursor-default text-[#7a7291]`}>{body}</span></li>;
                      if (r.onClick) return <li key={r.label}><button onClick={r.onClick} className={`${resRow} text-[#1b1030] hover:bg-[#f8f5fd]`}>{body}</button></li>;
                      if (r.href && !r.ext) return <li key={r.label}><Link href={r.href} className={`${resRow} text-[#1b1030] hover:bg-[#f8f5fd]`}>{body}</Link></li>;
                      if (r.href) return <li key={r.label}><a href={r.href} target="_blank" rel="noopener" className={`${resRow} text-[#1b1030] hover:bg-[#f8f5fd]`}>{body}</a></li>;
                      return <li key={r.label}><span className={`${resRow} text-[#1b1030]`}>{body}</span></li>;
                    })}
                  </ul>
                  {g.note && <p className="mt-1 text-[11.5px] text-[#7a7291]">{g.note}</p>}
                </div>
              ))}
            </section>
            <HelpBox />
          </aside>
        </div>
      </div>
      {emailOpen && (
        <VsatEmailOverlay initialEmail={emailState?.email ?? ""} onClose={() => setEmailOpen(false)} onVerified={() => { void onEmailVerified(); }} />
      )}
    </div>
  );
}
