"use client";
import { useCallback, useEffect, useId, useRef, useState, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { createClient } from "@/lib/supabase/client";
import { mockSummary, formatMark, type MockSection } from "@/lib/vsat/mock-result";
import { istParts, type ExamWindow, type OpenDate } from "@/lib/vsat/exam-window";
import { AlertCircle, ArrowRight, Calendar, Check, ClipboardPen, ExternalLink, Info, Laptop, Lock, Target, TrendingUp, Wifi } from "./icons";

/**
 * Post-payment exam sub-flow on the applicant dashboard (redesign, Dec 2026):
 *   MockCard  — the mock test: start / in progress / result (score ring, percentage, attempts, section chart).
 *   SlotCard  — choosing a VSAT date, then the booked slot with a "before your exam" list and Start exam.
 *   StartExamButton — the one Start-exam control, used by the SlotCard and the dashboard hero.
 * Hooks (called once by the dashboard, shared by both places): useExamDates, useNow, useExamLaunch.
 * The launch route re-checks payment, the window and the flags on the server; these only reflect them.
 *
 * Student visibility (migration 0040): the MOCK result is shown; the main VSAT's raw result never is.
 */

export type { OpenDate, ExamWindow };

// Tokens — same as the dashboard (vsat-dashboard.tsx). Informational grey text uses #7a7291 (≥ 4.5:1 on
// white); the lighter #a79fbd is only for disabled controls and decoration.
export const ui = {
  card: "rounded-[22px] border border-[#ece8f4] bg-white p-5 shadow-[0_1px_0_rgba(27,16,48,0.02),0_18px_40px_-30px_rgba(43,19,92,0.35)] sm:px-[26px] sm:py-6",
  btn: "inline-flex items-center justify-center gap-2 whitespace-nowrap rounded-[12px] bg-[#8a18ff] px-4 py-2.5 text-sm font-semibold text-white shadow-[0_8px_18px_-10px_rgba(138,24,255,0.9)] transition hover:bg-[#7312e0] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#8a18ff]/40 focus-visible:ring-offset-2 disabled:opacity-50",
  // a row's own action in "Before your exam" (Fill the form, Take mock test / View result): smaller than btn, same filled colour
  btnRow: "inline-flex items-center justify-center gap-1.5 whitespace-nowrap rounded-[10px] border border-transparent bg-[#8a18ff] px-3.5 py-2 text-[13px] font-semibold text-white shadow-[0_6px_14px_-10px_rgba(138,24,255,0.9)] transition hover:bg-[#7312e0] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#8a18ff]/40 focus-visible:ring-offset-2",
  btnLocked: "inline-flex cursor-not-allowed items-center justify-center gap-2 whitespace-nowrap rounded-[12px] border border-[#ece8f4] bg-[#f4f1f9] px-4 py-2.5 text-sm font-semibold text-[#a79fbd]",
  pillGreen: "inline-flex items-center gap-1.5 whitespace-nowrap rounded-full bg-[#e9f8f0] px-[11px] py-[5px] text-[12.5px] font-bold text-[#177a46]",
  pillViolet: "inline-flex items-center gap-1.5 whitespace-nowrap rounded-full bg-[#f3ecfe] px-[11px] py-[5px] text-[12.5px] font-bold text-[#7312e0]",
  h2: "font-display text-[19px] font-extrabold tracking-[-0.01em] text-[#1b1030] sm:text-[20px]",
  sub: "mt-1 text-[13px] text-[#6c6485]",
};

// ── hooks ────────────────────────────────────────────────────────────────────

/** The admin's enabled VSAT dates (vsat_exam_open_dates). Only fetched when `enabled` (paid / staff). */
export function useExamDates(enabled: boolean) {
  const [supabase] = useState(() => createClient());
  const [dates, setDates] = useState<OpenDate[]>([]);
  const reload = useCallback(async () => {
    const { data } = await supabase.rpc("vsat_exam_open_dates");
    if (data?.ok) setDates((data.dates as OpenDate[]) ?? []);
  }, [supabase]);
  useEffect(() => { if (enabled) void reload(); }, [enabled, reload]);
  return { dates, reload };
}

/** The clock, ticking every 30 s. null until mounted, so the server render never prints a stale countdown. */
export function useNow(): number | null {
  const [now, setNow] = useState<number | null>(null);
  useEffect(() => {
    const tick = () => setNow(Date.now());
    tick();
    const id = setInterval(tick, 30_000);
    return () => clearInterval(id);
  }, []);
  return now;
}

export type LaunchOrigin = "mock" | "slot" | "hero";
export type Launcher = {
  busy: boolean; err: string; note: string; launchUrl: string; origin: LaunchOrigin | null;
  /** Resolves to the refusal code (e.g. FORM_INCOMPLETE), or null when the test opened / is ready. */
  launch: (kind: "mock" | "exam", origin: LaunchOrigin, opts?: { newTab?: boolean }) => Promise<string | null>;
  clear: () => void;
};

const launchMsg: Record<string, string> = {
  NOT_PAID: "Complete your payment first to unlock the exam.",
  NO_SLOT: "Select your exam date first.",
  NOT_IN_WINDOW: "Your exam hasn't opened yet — try again closer to your slot.",
  WINDOW_CLOSED: "Your exam window has closed.",
  MOCK_NOT_CONFIGURED: "The mock test isn't set up yet — check back soon.",
  MOCK_ALREADY_DONE: "You've already completed your mock test.",
  MOCK_DISABLED: "The mock test isn't open yet — check back soon.",
  EXAM_DISABLED: "The exam isn't open yet — check back soon.",
  WHEEBOX_NOT_CONFIGURED: "The exam platform isn't connected yet — check back soon.",
  FORM_INCOMPLETE: "Fill your application form first — then start the exam.",
};

/** Opens a Wheebox test (mock or main) in a new tab. One instance per dashboard; messages show where it was started. */
export function useExamLaunch(onChange: () => void): Launcher {
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const [note, setNote] = useState("");
  const [launchUrl, setLaunchUrl] = useState("");
  const [origin, setOrigin] = useState<LaunchOrigin | null>(null);
  const clear = useCallback(() => { setErr(""); setNote(""); setLaunchUrl(""); }, []);

  const launch = useCallback(async (kind: "mock" | "exam", from: LaunchOrigin, opts?: { newTab?: boolean }): Promise<string | null> => {
    setBusy(true); setErr(""); setNote(""); setLaunchUrl(""); setOrigin(from);
    // Open the tab SYNCHRONOUSLY, inside the click, so the browser keeps the user-gesture and doesn't
    // block it as a popup; its URL is set after the fetch. If even that is blocked, a direct link is shown.
    // newTab:false skips it (a launch we expect to be refused) — if it opens after all, the direct link is shown.
    let win: Window | null = null;
    if (opts?.newTab !== false) { try { win = window.open("about:blank", "_blank"); } catch { win = null; } }
    try {
      const res = await fetch("/api/vsat/exam/launch", {
        method: "POST", headers: { "Content-Type": "application/json" }, credentials: "include",
        body: JSON.stringify({ kind }),
      });
      const data = await res.json().catch(() => ({}));
      if (data?.ok && typeof data.url === "string") {
        let opened = false;
        if (win && !win.closed) { try { win.location.href = data.url; opened = true; } catch { opened = false; } }
        // Only surface the fallback link when the tab was actually blocked (re-opening a finished test errors on Wheebox).
        if (!opened) setLaunchUrl(data.url);
        // Only the MOCK result is shown on this page; the main VSAT result is never shown here.
        const after = kind === "mock" ? " Keep this page open — your result shows here once you finish." : "";
        setNote(opened ? `Your test is opening in a new tab.${after}` : `Your test is ready — tap “Open your test” below.${after}`);
        onChange();
        return null;
      } else {
        if (win && !win.closed) win.close();
        setErr(launchMsg[data?.code] || "Couldn't open the test right now. Please try again in a moment.");
        return typeof data?.code === "string" ? data.code : "ERROR";
      }
    } catch {
      if (win && !win.closed) win.close();
      setErr("Couldn't reach the exam platform. Check your connection and try again.");
      return "NETWORK";
    } finally {
      setBusy(false);
    }
  }, [onChange]);

  return { busy, err, note, launchUrl, origin, launch, clear };
}

/** Note / error / fallback link from a launch started at `at`. */
export function LaunchMessages({ launcher, at, className = "" }: { launcher: Launcher; at: LaunchOrigin; className?: string }) {
  if (launcher.origin !== at || (!launcher.launchUrl && !launcher.note && !launcher.err)) return null;
  return (
    <div className={className}>
      {launcher.launchUrl && (
        <a href={launcher.launchUrl} target="_blank" rel="noopener noreferrer" className={ui.btn}>Open your test <ExternalLink size={16} /></a>
      )}
      {launcher.note && <p className="mt-2 flex items-start gap-2 text-[13px] leading-snug text-[#7312e0]"><Info size={16} className="mt-px" />{launcher.note}</p>}
      {launcher.err && <p className="mt-2 flex items-start gap-2 text-[13px] leading-snug text-[#c53a3a]"><AlertCircle size={16} className="mt-px" />{launcher.err}</p>}
    </div>
  );
}

// ── Start exam ───────────────────────────────────────────────────────────────

/**
 * The Start-exam control for a booked slot. Renders nothing once the exam is submitted or the window closed.
 * A student whose application form isn't submitted (the launch route answers FORM_INCOMPLETE) gets a popup
 * instead of the test: "kindly fill up the form to proceed", with a button that takes them to the form
 * (`onFillForm`). Admins skip it, as they skip the window and the flags.
 */
export function StartExamButton({ win, launcher, examEnabled, isAdmin, examGiven, from, showOpensAt = false, className = "", formDone = true, onFillForm }: {
  win: ExamWindow; launcher: Launcher; examEnabled: boolean; isAdmin: boolean; examGiven: boolean; from: LaunchOrigin; showOpensAt?: boolean; className?: string;
  formDone?: boolean; onFillForm?: () => void;
}) {
  const [askForm, setAskForm] = useState(false);
  if (!win.slotSelected) return null;
  const busy = launcher.busy && launcher.origin === from;
  if (isAdmin) {
    return <button onClick={() => launcher.launch("exam", from)} disabled={launcher.busy} className={`${ui.btn} ${className}`}>{busy ? "Opening…" : <>Start exam (admin) <ArrowRight size={16} /></>}</button>;
  }
  if (examGiven || win.windowClosed) return null;
  if (examEnabled && win.inWindow) {
    // The server decides (FORM_INCOMPLETE): a form submitted on another device since this page loaded still lets
    // them in. When this page already thinks the form isn't done, no blank tab is opened for the check.
    const start = async () => {
      const code = await launcher.launch("exam", from, formDone ? undefined : { newTab: false });
      if (code === "FORM_INCOMPLETE") setAskForm(true);
    };
    return (
      <>
        <button onClick={start} disabled={launcher.busy} className={`${ui.btn} ${className}`}>{busy ? "Opening…" : <>Start exam <ArrowRight size={16} /></>}</button>
        {askForm && <FormFirstDialog onClose={() => setAskForm(false)} onFill={() => { setAskForm(false); onFillForm?.(); }} />}
      </>
    );
  }
  const opens = showOpensAt && examEnabled && win.clickableFromMs ? ` · opens ${istParts(win.clickableFromMs).time}` : "";
  return <span aria-disabled="true" className={`${ui.btnLocked} ${className}`}><Lock size={16} />Start exam{opens}</span>;
}

/** "Fill your application form first" popup. Esc, "Not now" or a tap outside closes it. */
function FormFirstDialog({ onClose, onFill }: { onClose: () => void; onFill: () => void }) {
  const titleId = useId();
  const textId = useId();
  const fillRef = useRef<HTMLButtonElement>(null);
  const closeRef = useRef(onClose);
  useEffect(() => { closeRef.current = onClose; });
  useEffect(() => {
    const back = document.activeElement as HTMLElement | null;
    fillRef.current?.focus();
    const onKey = (e: KeyboardEvent) => { if (e.key === "Escape") closeRef.current(); };
    document.addEventListener("keydown", onKey);
    // focus goes back to Start exam without scrolling, so "Fill the form" can still move the page to the form
    return () => { document.removeEventListener("keydown", onKey); back?.focus?.({ preventScroll: true }); };
  }, []);
  return createPortal(
    <div className="fixed inset-0 z-50 flex items-end justify-center bg-[#1b1030]/45 p-4 sm:items-center"
      onMouseDown={(e) => { if (e.target === e.currentTarget) onClose(); }}>
      <div role="dialog" aria-modal="true" aria-labelledby={titleId} aria-describedby={textId}
        className="w-full max-w-[420px] rounded-[22px] border border-[#ece8f4] bg-white p-5 text-[#1b1030] shadow-[0_24px_60px_-24px_rgba(30,0,60,0.55)] sm:p-6">
        <span className="grid h-[46px] w-[46px] place-items-center rounded-[14px] bg-[#fff6e6] text-[#b26a00]"><ClipboardPen size={20} /></span>
        <h2 id={titleId} className={`${ui.h2} mt-3.5`}>Fill your application form first</h2>
        <p id={textId} className="mt-1.5 text-sm leading-relaxed text-[#6c6485]">
          Kindly fill up your application form to proceed to the exam. Once it&apos;s submitted, come back here and tap Start exam.
        </p>
        <div className="mt-5 flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
          <button onClick={onClose} className="rounded-[12px] border border-[#ece8f4] px-4 py-2.5 text-sm font-semibold text-[#6c6485] transition hover:bg-[#f6f4fa] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#8a18ff]/40">Not now</button>
          <button ref={fillRef} onClick={onFill} className={ui.btn}>Fill the form <ArrowRight size={16} /></button>
        </div>
      </div>
    </div>,
    document.body,
  );
}

// ── Mock card ────────────────────────────────────────────────────────────────

const signed = (n: number) => (n > 0 ? `+${formatMark(n)}` : formatMark(n));

export function MockCard({ app, launcher, mockEnabled, isAdmin }: { app: Record<string, unknown>; launcher: Launcher; mockEnabled: boolean; isAdmin: boolean }) {
  const mockResult = (app.mock_result as Record<string, unknown> | null) ?? null;
  const hasResult = !!mockResult && Object.keys(mockResult).length > 0;
  // Completed = a real result is in (mock_given is only set when a genuine result was stored).
  const done = app.mock_given === true;
  // In progress = launched/assigned but no result yet ("finished, awaiting result" vs "bailed" can't be told apart).
  const inProgress = !done && (app.mock_assigned === true || app.mock_launched_at != null);
  const takenAt = app.mock_launched_at ? new Date(String(app.mock_launched_at)).getTime() : 0;
  const taken = takenAt ? istParts(takenAt) : null;

  return (
    <section id="vsat-mock" className={`${ui.card} scroll-mt-4`}>
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 className={ui.h2}>Mock test</h2>
          <p className={ui.sub}>
            {done
              ? <>Practice paper{taken ? <> · taken {taken.dayMon}, {taken.time}</> : null} · doesn&apos;t count towards your VSAT</>
              : "Practice once before the real VSAT. Available once per applicant."}
          </p>
        </div>
        {done ? <span className={ui.pillGreen}><Check size={14} strokeWidth={2.6} />Completed</span>
          : inProgress ? <span className={ui.pillViolet}><span className="h-1.5 w-1.5 rounded-full bg-[#8a18ff]" />In progress</span> : null}
      </div>

      {done ? (hasResult ? <MockResult result={mockResult} /> : null)
        : inProgress ? (
          <div className="mt-3">
            <p className="text-sm leading-relaxed text-[#6c6485]">Once you finish, your result will appear here (it can take a little while to process).</p>
            <button onClick={() => launcher.launch("mock", "mock")} disabled={launcher.busy} className="mt-3 inline-flex items-center gap-1.5 text-sm font-semibold text-[#7312e0] transition hover:text-[#8a18ff] disabled:opacity-50">
              {launcher.busy && launcher.origin === "mock" ? "Opening…" : <>Didn’t finish? Re-enter the mock <ArrowRight size={16} /></>}
            </button>
          </div>
        ) : (mockEnabled || isAdmin) ? (
          <button onClick={() => launcher.launch("mock", "mock")} disabled={launcher.busy} className={`mt-4 ${ui.btn}`}>
            {launcher.busy && launcher.origin === "mock" ? "Opening…" : <>Start mock test{isAdmin && !mockEnabled ? " (admin)" : ""} <ArrowRight size={16} /></>}
          </button>
        ) : (
          <span aria-disabled="true" className={`mt-4 ${ui.btnLocked}`}><Lock size={16} />Coming soon</span>
        )}
      <LaunchMessages launcher={launcher} at="mock" className="mt-3" />
    </section>
  );
}

function ScoreRing({ got, of }: { got: number; of: number | null }) {
  const gid = useId().replace(/:/g, "");
  const C = 2 * Math.PI * 74;
  const frac = of && of > 0 ? Math.min(1, Math.max(0, got / of)) : 0;
  return (
    <div className="relative mx-auto h-[150px] w-[150px] sm:h-[176px] sm:w-[176px]" role="img" aria-label={`Score ${formatMark(got)}${of ? ` out of ${formatMark(of)}` : ""}`}>
      <svg viewBox="0 0 176 176" className="h-full w-full" aria-hidden="true">
        <defs><linearGradient id={gid} x1="0" x2="1"><stop offset="0" stopColor="#f97d03" /><stop offset="1" stopColor="#8a18ff" /></linearGradient></defs>
        <circle cx="88" cy="88" r="74" fill="none" stroke="#f2eff8" strokeWidth="14" />
        {frac > 0 && <circle cx="88" cy="88" r="74" fill="none" stroke={`url(#${gid})`} strokeWidth="14" strokeLinecap="round" strokeDasharray={C} strokeDashoffset={C * (1 - frac)} transform="rotate(-90 88 88)" />}
      </svg>
      <div className="absolute inset-0 grid place-items-center text-center">
        <div>
          <div className="font-display text-[38px] font-extrabold leading-none tracking-[-0.03em] tabular-nums text-[#1b1030] sm:text-[44px]">
            {formatMark(got)}{of ? <span className="text-[15px] font-bold tracking-normal text-[#7a7291]"> /{formatMark(of)}</span> : null}
          </div>
          <div className="mt-1.5 text-xs font-semibold text-[#6c6485]">Score</div>
        </div>
      </div>
    </div>
  );
}

function MockResult({ result }: { result: Record<string, unknown> }) {
  const m = mockSummary(result);
  const notAttempted = m.sections.filter((s) => s.attempted === false);
  const canFilter = m.sectionsAttempted !== null && notAttempted.length > 0;
  const [view, setView] = useState<"attempted" | "all">("attempted");
  const shown = canFilter && view === "attempted" ? m.sections.filter((s) => s.attempted === true) : m.sections;

  const kpis: { k: string; v: ReactNode }[] = [];
  if (m.percent !== null) kpis.push({ k: "Percentage", v: <>{formatMark(m.percent)}<small className="ml-[3px] text-sm font-bold text-[#7a7291]">%</small></> });
  if (m.questions) kpis.push({ k: "Questions attempted", v: <>{m.questions.got}<small className="ml-[3px] text-sm font-bold text-[#7a7291]">/ {m.questions.of}</small></> });
  if (m.sectionsAttempted !== null) kpis.push({ k: "Sections attempted", v: <>{m.sectionsAttempted}<small className="ml-[3px] text-sm font-bold text-[#7a7291]">/ {m.sections.length}</small></> });

  return (
    <>
      {(m.score || kpis.length > 0) && (
        <div className={`mt-5 grid items-center gap-5 ${m.score ? "sm:grid-cols-[220px_minmax(0,1fr)] lg:grid-cols-[260px_minmax(0,1fr)] sm:gap-[26px]" : ""}`}>
          {m.score && <ScoreRing got={m.score.got} of={m.score.of} />}
          <div className="min-w-0">
            {kpis.length > 0 && (
              <dl className="grid gap-2.5 sm:gap-3" style={{ gridTemplateColumns: `repeat(${kpis.length}, minmax(0, 1fr))` }}>
                {kpis.map((t) => (
                  <div key={t.k} className="rounded-[16px] border border-[#ece8f4] bg-[#fcfbfe] px-3 py-3 sm:px-4 sm:py-3.5">
                    <dt className="text-[12px] font-semibold leading-tight text-[#6c6485] sm:text-[12.5px]">{t.k}</dt>
                    <dd className="mt-1 font-display text-[22px] font-extrabold tracking-[-0.02em] tabular-nums text-[#1b1030] sm:text-[26px]">{t.v}</dd>
                  </div>
                ))}
              </dl>
            )}
            {(m.strongest || m.focus) && (
              <div className={`flex flex-col gap-2.5 sm:flex-row ${kpis.length ? "mt-3" : ""}`}>
                {m.strongest && (
                  <p className="flex flex-1 items-center gap-2.5 rounded-[14px] bg-[#e9f8f0] px-3.5 py-[11px] text-[13px] font-semibold text-[#177a46]">
                    <TrendingUp size={18} /><span>Strongest: <b className="text-[#1b1030]">{m.strongest.name}</b> ({signed(m.strongest.mark)})</span>
                  </p>
                )}
                {m.focus && (
                  <p className="flex flex-1 items-center gap-2.5 rounded-[14px] bg-[#fff4e8] px-3.5 py-[11px] text-[13px] font-semibold text-[#9a5a00]">
                    <Target size={18} /><span>Focus next: <b className="text-[#1b1030]">{m.focus.name}</b> ({signed(m.focus.mark)})</span>
                  </p>
                )}
              </div>
            )}
          </div>
        </div>
      )}

      {m.sections.length > 0 && (
        <div className="mt-6 border-t border-[#ece8f4] pt-5">
          <div className="flex flex-wrap items-center justify-between gap-3">
            <h3 className="font-display text-[15px] font-bold text-[#1b1030]">Section-wise marks</h3>
            {canFilter && (
              <div className="inline-flex rounded-[10px] bg-[#f4f1f9] p-[3px]" role="group" aria-label="Sections to show">
                {(["attempted", "all"] as const).map((v) => (
                  <button key={v} onClick={() => setView(v)} aria-pressed={view === v}
                    className={`rounded-[8px] px-3 py-1.5 text-[12.5px] font-semibold transition ${view === v ? "bg-white text-[#1b1030] shadow-[0_1px_3px_rgba(27,16,48,0.12)]" : "text-[#6c6485] hover:text-[#1b1030]"}`}>
                    {v === "attempted" ? "Attempted" : `All ${m.sections.length}`}
                  </button>
                ))}
              </div>
            )}
          </div>
          <SectionBars all={m.sections} shown={shown} />
          {canFilter && view === "attempted" && (
            <div className="mt-4 flex flex-wrap items-center gap-2">
              <span className="mr-1 text-[12.5px] font-bold text-[#7a7291]">Not attempted</span>
              {notAttempted.slice(0, 6).map((s) => (
                <span key={s.name} className="rounded-full border border-[#ece8f4] bg-[#f6f4fa] px-[11px] py-[5px] text-[12.5px] font-semibold text-[#6c6485]">{s.name}</span>
              ))}
              {notAttempted.length > 6 && (
                <button onClick={() => setView("all")} className="rounded-full border border-[#ece8f4] bg-[#f6f4fa] px-[11px] py-[5px] text-[12.5px] font-semibold text-[#6c6485] transition hover:border-[#8a18ff] hover:text-[#7312e0]">+{notAttempted.length - 6} more</button>
              )}
            </div>
          )}
        </div>
      )}
    </>
  );
}

/** Diverging bars around zero; one scale for every section so bars compare across views. */
function SectionBars({ all, shown }: { all: MockSection[]; shown: MockSection[] }) {
  const marks = all.map((s) => s.mark).filter((n): n is number => n !== null);
  const lo = Math.min(0, ...marks), hi = Math.max(0, ...marks);
  const range = hi - lo || 1;
  const axis = (-lo / range) * 100;
  return (
    <ul className="mt-4 flex flex-col gap-3">
      {shown.map((s) => {
        const n = s.mark;
        const w = n !== null ? (Math.abs(n) / range) * 100 : 0;
        return (
          <li key={s.name} className="grid grid-cols-[minmax(0,110px)_minmax(0,1fr)_32px] items-center gap-3 text-[13.5px] sm:grid-cols-[170px_minmax(0,1fr)_44px] sm:gap-3.5 sm:text-sm">
            <span className="truncate font-medium text-[#3d3552]" title={s.name}>{s.name}</span>
            <span className="relative h-2.5 rounded-full bg-[#f2eff8]" aria-hidden="true">
              <span className="absolute -bottom-1 -top-1 w-[1.5px] bg-[#d9d3e6]" style={{ left: `${axis}%` }} />
              {n !== null && n > 0 && <span className="absolute inset-y-0 rounded-full bg-gradient-to-r from-[#b06bff] to-[#8a18ff]" style={{ left: `${axis}%`, width: `${w}%` }} />}
              {n !== null && n < 0 && <span className="absolute inset-y-0 rounded-full bg-[#ef7a7a]" style={{ left: `${axis - w}%`, width: `${w}%` }} />}
            </span>
            <span className={`text-right font-display font-extrabold tabular-nums ${n === null ? "text-[#1b1030]" : n < 0 ? "text-[#c53a3a]" : n === 0 ? "text-[#7a7291]" : "text-[#1b1030]"}`}>
              {typeof s.raw === "object" && s.raw !== null ? "—" : formatMark(s.raw)}
            </span>
          </li>
        );
      })}
    </ul>
  );
}

// ── Slot card ────────────────────────────────────────────────────────────────

function CalTile({ t, big = false }: { t: number; big?: boolean }) {
  const p = istParts(t);
  return (
    <span className={`block shrink-0 overflow-hidden rounded-[12px] border border-[#ece8f4] bg-white text-center ${big ? "w-[52px]" : "w-[46px]"}`} aria-hidden="true">
      <span className="block bg-[#8a18ff] py-0.5 text-[10.5px] font-bold tracking-[0.04em] text-white">{p.mon}</span>
      <span className={`block pb-1 pt-[3px] font-display font-extrabold text-[#1b1030] ${big ? "text-[22px]" : "text-[19px]"}`}>{p.day}</span>
    </span>
  );
}

/** "3:00 pm" + "5:00 pm" → "3:00 – 5:00 pm"; mixed am/pm keeps both. */
export function timeRange(startMs: number, endMs: number): string {
  const s = istParts(startMs).time, e = istParts(endMs).time;
  const [st, sm] = s.split(" "), [, em] = e.split(" ");
  return sm && sm === em ? `${st} – ${e}` : `${s} – ${e}`;
}
const slotLine = (startMs: number, endMs: number) => {
  const s = istParts(startMs);
  return `${s.weekday}, ${s.dayMon} · ${endMs > startMs ? timeRange(startMs, endMs) : s.time}`;
};

function CheckRow({ done, title, sub, action }: { done: boolean; title: string; sub: ReactNode; action?: ReactNode }) {
  return (
    <li className="flex items-start gap-3.5 py-3">
      <span className={`mt-px grid h-[22px] w-[22px] shrink-0 place-items-center rounded-[7px] border-[1.6px] ${done ? "border-[#1f9d57] bg-[#1f9d57] text-white" : "border-[#d9d3e6] bg-white"}`}>
        {done ? <Check size={13} strokeWidth={2.8} /> : null}
        <span className="sr-only">{done ? "Done" : "Not done"}</span>
      </span>
      <RowBody title={<b className={`block text-sm font-bold ${done ? "text-[#3d3552]" : "text-[#1b1030]"}`}>{title}</b>} sub={sub} action={action} />
    </li>
  );
}

/** Title + sub on the left, the row's own button on the right (under the text on phones). */
function RowBody({ title, sub, action }: { title: ReactNode; sub: ReactNode; action?: ReactNode }) {
  return (
    <div className="flex min-w-0 flex-1 flex-col gap-2.5 sm:flex-row sm:items-center sm:justify-between sm:gap-4">
      <div className="min-w-0">
        {title}
        <span className="mt-0.5 block text-[12.5px] text-[#6c6485]">{sub}</span>
      </div>
      {action ? <div className="shrink-0">{action}</div> : null}
    </div>
  );
}

/** A reminder, not tracked anywhere — an icon instead of a checkbox so it never looks un-done. */
function TipRow({ icon, title, sub, action }: { icon: ReactNode; title: string; sub: ReactNode; action?: ReactNode }) {
  return (
    <li className="flex items-start gap-3.5 py-3">
      <span className="mt-px grid h-[22px] w-[22px] shrink-0 place-items-center rounded-[7px] bg-[#f3ecfe] text-[#7312e0]">{icon}</span>
      <RowBody title={<b className="block text-sm font-bold text-[#1b1030]">{title}</b>} sub={sub} action={action} />
    </li>
  );
}

export function SlotCard({ app, dates, win, now, launcher, examEnabled, mockEnabled, isAdmin, formDone, onFillForm, onGoToMock, onChange }: {
  app: Record<string, unknown>; dates: OpenDate[]; win: ExamWindow; now: number | null; launcher: Launcher;
  examEnabled: boolean; mockEnabled: boolean; isAdmin: boolean; formDone: boolean; onFillForm: () => void;
  /** scrolls to the Mock test card (below this card), where the mock is started and its result shown */
  onGoToMock?: () => void; onChange: () => void;
}) {
  const [supabase] = useState(() => createClient());
  const [pick, setPick] = useState<string>("");
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");

  async function confirm() {
    if (!pick) return;
    setBusy(true); setErr("");
    const { data } = await supabase.rpc("vsat_exam_select_date", { p: { dateId: pick } });
    setBusy(false);
    if (!data?.ok) return setErr(data?.code === "DATE_FULL" ? "That date is full — pick another." : data?.code === "DATE_UNAVAILABLE" ? "That date isn't available any more — pick another." : "Couldn't select the date. Please try again.");
    onChange();
  }

  // ── not booked: choose a date ──
  if (!win.slotSelected) {
    const chosen = dates.find((d) => d.id === pick);
    const leads = new Set(dates.map((d) => Math.round((new Date(d.startAt).getTime() - new Date(d.clickableFrom).getTime()) / 60_000)));
    const lead = leads.size === 1 ? [...leads][0] : null;
    return (
      <section id="vsat-slot" className={`${ui.card} scroll-mt-4`}>
        <div className="flex items-center gap-4">
          <span className="grid h-[46px] w-[46px] shrink-0 place-items-center rounded-[14px] bg-[#f3ecfe] text-[#8a18ff]"><Calendar size={20} /></span>
          <div className="min-w-0">
            <h2 className={`${ui.h2} sm:text-[18px]`}>Choose your VSAT date</h2>
            <p className="mt-0.5 text-[13px] text-[#6c6485]">{lead ? `The Start-exam button goes live ${lead} minutes before your slot.` : "The Start-exam button goes live a few minutes before your slot."}</p>
          </div>
        </div>
        {dates.length === 0 ? (
          <p className="mt-4 rounded-[12px] bg-[#f6f4fa] px-4 py-3 text-sm text-[#6c6485]">No exam dates are open yet — check back soon.</p>
        ) : (
          <div className="mt-4 grid gap-3 sm:grid-cols-2" role="radiogroup" aria-label="VSAT dates">
            {dates.map((d) => {
              const s = new Date(d.startAt).getTime(), e = new Date(d.endAt).getTime();
              const on = pick === d.id;
              return (
                <button key={d.id} role="radio" aria-checked={on} onClick={() => setPick(d.id)} disabled={busy}
                  className={`flex items-center gap-3.5 rounded-[16px] border bg-white px-4 py-3.5 text-left transition disabled:opacity-50 ${on ? "border-[#8a18ff] shadow-[0_0_0_3px_#f3ecfe]" : "border-[#ece8f4] hover:border-[#c9a8f7]"}`}>
                  <CalTile t={s} />
                  <span className="min-w-0 flex-1">
                    <span className="block text-[14.5px] font-bold text-[#1b1030]">{d.label}</span>
                    <span className="mt-0.5 block text-[12.5px] text-[#6c6485]">{istParts(s).weekday} · {timeRange(s, e)}</span>
                  </span>
                  <span className="rounded-full bg-[#e9f8f0] px-2.5 py-1 text-xs font-bold text-[#177a46]">Open</span>
                </button>
              );
            })}
          </div>
        )}
        <div className="mt-[18px] flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
          <p className="flex items-start gap-2 text-[12.5px] text-[#6c6485]"><Info size={16} className="mt-px" />Use a laptop with a working webcam — the VSAT is proctored.</p>
          {dates.length > 0 && (
            <button onClick={confirm} disabled={!chosen || busy} className={ui.btn}>
              {busy ? "Saving…" : chosen ? <>Confirm {chosen.label} <ArrowRight size={16} /></> : "Pick a date"}
            </button>
          )}
        </div>
        {err && <p className="mt-3 flex items-start gap-2 text-[13px] text-[#c53a3a]"><AlertCircle size={16} className="mt-px" />{err}</p>}
      </section>
    );
  }

  // ── booked ──
  const examGiven = app.exam_given === true;
  const mockDone = app.mock_given === true;
  const score = mockSummary((app.mock_result as Record<string, unknown> | null) ?? null).score;
  const label = win.sel?.label ?? null;
  const unlock = win.clickableFromMs ? istParts(win.clickableFromMs) : null;
  const ticking = now !== null;

  let note: ReactNode = null;
  if (examGiven) note = <>Your VSAT is submitted. We&apos;ll share your result after evaluation.</>;
  else if (!ticking) note = null;
  else if (isAdmin && !win.inWindow) note = <>Admin: you can start any time. Students can start {unlock ? `from ${unlock.time} on ${unlock.dayMon}` : "in the window"}.</>;
  else if (!examEnabled) note = <>The exam isn&apos;t open yet — check back soon.</>;
  else if (win.windowClosed) note = <span className="text-[#c53a3a]">Your exam window has closed.</span>;
  else if (win.inWindow) note = <>Your exam is open — start when you&apos;re ready.</>;
  else if (unlock) note = <>The Start-exam button unlocks at {unlock.time} on {unlock.dayMon}.</>;

  return (
    <section id="vsat-slot" className={`${ui.card} scroll-mt-4`}>
      <div className="flex items-start justify-between gap-3">
        <div className="flex min-w-0 items-center gap-4">
          {win.startMs > 0 && <CalTile t={win.startMs} big />}
          <div className="min-w-0">
            <h2 className={`${ui.h2} sm:text-[18px]`}>Your VSAT slot</h2>
            <p className="mt-0.5 text-[13px] text-[#6c6485]">
              {label ? <>{label} · </> : null}{win.startMs ? slotLine(win.startMs, win.sel ? win.endMs : 0) : "—"} · online, proctored
            </p>
          </div>
        </div>
        {examGiven ? <span className={ui.pillGreen}><Check size={13} strokeWidth={2.8} />Submitted</span>
          : <span className={ui.pillGreen}><Check size={13} strokeWidth={2.8} />Booked</span>}
      </div>

      {!examGiven && (
        <div className="mt-[18px] rounded-[18px] border border-[#ece8f4] bg-[#fcfbfe] px-4 pb-2 pt-1.5 sm:px-[18px]">
          <p className="pb-1 pt-3 text-[13px] font-bold text-[#6c6485]">Before your exam</p>
          <ul className="divide-y divide-[#f0edf6]">
            <CheckRow done={formDone} title="Application form submitted" sub="Required to sit the VSAT"
              action={formDone ? undefined : <button onClick={onFillForm} className={ui.btnRow}>Fill the form <ArrowRight size={14} /></button>} />
            {/* The mock is optional (the real exam never needs it), so it is a tip with an icon, not a tick box. Its button
                goes to the Mock test card below: "Take mock test" before it is taken (Start is there), "View result" after;
                no button while the mock is not open yet (same rule as the card's Start button). */}
            <TipRow icon={<ClipboardPen size={14} />} title={mockDone ? "Mock test done" : "Mock test"}
              sub={mockDone ? (score ? <>Score {formatMark(score.got)}{score.of ? ` / ${formatMark(score.of)}` : ""} · see your sections below</> : "Completed") : mockEnabled ? "Practice once before the real VSAT" : "Opens soon"}
              action={!onGoToMock ? undefined
                : mockDone ? <button onClick={onGoToMock} className={ui.btnRow}>View result <ArrowRight size={14} /></button>
                : (mockEnabled || isAdmin) ? <button onClick={onGoToMock} className={ui.btnRow}>Take mock test <ArrowRight size={14} /></button>
                : undefined} />
            <TipRow icon={<Laptop size={14} />} title="Laptop or desktop with a working webcam and mic" sub="Allow camera and mic access when the test asks" />
            <TipRow icon={<Wifi size={14} />} title="Stable internet and a quiet room" sub="Keep the test tab open until you submit" />
          </ul>
        </div>
      )}

      {(note || !examGiven) && (
        <div className="mt-[18px] flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
          {note ? <p className="flex items-start gap-2 text-[12.5px] text-[#6c6485]"><Info size={16} className="mt-px shrink-0" /><span>{note}</span></p> : <span />}
          <StartExamButton win={win} launcher={launcher} examEnabled={examEnabled} isAdmin={isAdmin} examGiven={examGiven} from="slot" formDone={formDone} onFillForm={onFillForm} />
        </div>
      )}
      <LaunchMessages launcher={launcher} at="slot" className="mt-3" />
    </section>
  );
}
