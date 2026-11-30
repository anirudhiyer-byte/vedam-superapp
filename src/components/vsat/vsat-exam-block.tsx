"use client";
import { useCallback, useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { mockResultForStudent } from "@/lib/vsat/mock-result";
import { AlertCircle, ArrowRight, Calendar, Check, ExternalLink, Info, Lock } from "./icons";

type OpenDate = { id: string; label: string; examDate: string; startAt: string; endAt: string; clickableFrom: string };

// Same tokens as the dashboard around it (vsat-dashboard.tsx): ink #1b1030, muted #6c6485, faint #a79fbd,
// line #e9e4f2, violet #8a18ff.
const card = "rounded-2xl border border-[#e9e4f2] bg-white p-5 shadow-[0_10px_30px_-22px_rgba(43,19,92,0.38)] sm:p-6";
const btn = "inline-flex items-center justify-center gap-2 rounded-xl bg-[#8a18ff] px-5 py-2.5 text-sm font-semibold text-white transition hover:bg-[#7312e0] disabled:opacity-50";
const btnLocked = "inline-flex cursor-not-allowed items-center justify-center gap-2 rounded-xl border border-[#ece7f5] bg-[#f7f5fb] px-5 py-2.5 text-sm font-semibold text-[#a79fbd]";
const pill = "inline-flex items-center gap-1.5 rounded-full px-2.5 py-1 text-xs font-bold";
const iconTile = "grid h-10 w-10 shrink-0 place-items-center rounded-xl bg-[#f2ebfd] text-[#8a18ff]";
/** "6.0" → "6", "-2.0" → "−2", "4.5" → "4.5"; anything non-numeric unchanged. */
const mark = (v: unknown): string => {
  const n = typeof v === "number" ? v : typeof v === "string" && v.trim() !== "" ? Number(v) : NaN;
  if (!Number.isFinite(n)) return String(v ?? "—");
  const t = Number.isInteger(n) ? String(Math.abs(n)) : String(Math.abs(Math.round(n * 100) / 100));
  return n < 0 ? `\u2212${t}` : t;
};
const istFull = (v?: string | number) => (v ? new Date(v).toLocaleString("en-IN", { timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short" }) : "—");
const istTime = (v: string) => new Date(v).toLocaleTimeString("en-IN", { timeZone: "Asia/Kolkata", hour: "2-digit", minute: "2-digit" });

/**
 * Post-payment exam sub-flow on the applicant dashboard: the mock test, choosing
 * an exam date (from the admin's enabled dates), and the Start-exam button that
 * only goes live inside the chosen window. The actual Wheebox launch is wired when
 * the UAT creds are in; until then the buttons explain that the exam opens here.
 */
export function VsatExamBlock({ app, onChange, isAdmin = false, mockEnabled = false, examEnabled = true }:
  { app: Record<string, unknown>; onChange: () => void; isAdmin?: boolean; mockEnabled?: boolean; examEnabled?: boolean }) {
  const [supabase] = useState(() => createClient());
  const [dates, setDates] = useState<OpenDate[]>([]);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const [note, setNote] = useState("");
  const [launchUrl, setLaunchUrl] = useState("");
  const [showDates, setShowDates] = useState(false);
  const [, tick] = useState(0);
  useEffect(() => { const id = setInterval(() => tick((n) => n + 1), 30000); return () => clearInterval(id); }, []);

  const appl = String(app.application_stage_1 ?? "");
  const slotSelected = appl === "slot_selected";
  const examDateId = app.exam_date_id ? String(app.exam_date_id) : "";

  const loadDates = useCallback(async () => {
    const { data } = await supabase.rpc("vsat_exam_open_dates");
    if (data?.ok) setDates((data.dates as OpenDate[]) ?? []);
  }, [supabase]);
  useEffect(() => { void loadDates(); }, [loadDates]);
  // Once a test is completed, drop any lingering launch link / note so no stale "Open your test"
  // button remains (re-opening a finished test errors on Wheebox).
  useEffect(() => { if (app.mock_given === true || app.exam_given === true) { setLaunchUrl(""); setNote(""); } }, [app.mock_given, app.exam_given]);

  async function selectDate(id: string) {
    setBusy(true); setErr("");
    const { data } = await supabase.rpc("vsat_exam_select_date", { p: { dateId: id } });
    setBusy(false);
    if (!data?.ok) return setErr(data?.code === "DATE_FULL" ? "That date is full — pick another." : data?.code || "Couldn't select the date.");
    onChange();
  }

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
  };

  async function launch(kind: "mock" | "exam") {
    setBusy(true); setErr(""); setNote(""); setLaunchUrl("");
    // Open the tab SYNCHRONOUSLY, inside the click, so the browser keeps the user-gesture and
    // doesn't block it as a popup. We set its URL after the fetch. (A plain window.open after an
    // await is treated as non-user-initiated and silently blocked — that left students "in
    // progress" with no tab.) We also always surface a direct link as a fallback for the case
    // where even the synchronous open is blocked.
    let win: Window | null = null;
    try { win = window.open("about:blank", "_blank"); } catch { win = null; }
    try {
      const res = await fetch("/api/vsat/exam/launch", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        credentials: "include",
        body: JSON.stringify({ kind }),
      });
      const data = await res.json().catch(() => ({}));
      if (data?.ok && typeof data.url === "string") {
        let opened = false;
        if (win && !win.closed) { try { win.location.href = data.url; opened = true; } catch { opened = false; } }
        // Only surface the fallback link when the tab was actually blocked — otherwise it lingers
        // as a confusing "Open your test" button (and re-opening a finished test errors on Wheebox).
        if (!opened) setLaunchUrl(data.url);
        setNote(opened
          ? "Your test is opening in a new tab. Keep this page open — your result shows here once you finish."
          : "Your test is ready — tap “Open your test” below. Keep this page open; your result shows here once you finish.");
        onChange();
      } else {
        if (win && !win.closed) win.close();
        setErr(launchMsg[data?.code] || "Couldn't open the test right now. Please try again in a moment.");
      }
    } catch {
      if (win && !win.closed) win.close();
      setErr("Couldn't reach the exam platform. Check your connection and try again.");
    } finally {
      setBusy(false);
    }
  }

  const mockResult = (app.mock_result as Record<string, unknown> | null) ?? null;
  const mockHasResult = !!mockResult && Object.keys(mockResult).length > 0;
  // Completed = a real result is in (mock_given is only set when a genuine result was stored).
  const mockDone = app.mock_given === true;
  // In progress = launched/assigned but no result yet. We can't tell "finished, awaiting result"
  // from "launched then bailed" without the Wheebox callback, so we don't claim "completed" here —
  // we show an awaiting-result state and let them resume if they didn't finish.
  const mockInProgress = !mockDone && (app.mock_assigned === true || app.mock_launched_at != null);
  // result rows: scalars (Score, Percentage, Result…) become stat tiles; an object (Sections) becomes the list
  const resultRows = mockHasResult ? mockResultForStudent(mockResult) : [];
  const stats = resultRows.filter(([, v]) => v === null || typeof v !== "object");
  const sectionRows = resultRows.filter(([, v]) => v !== null && typeof v === "object") as [string, Record<string, unknown>][];

  // resolve the chosen date's window (from the open-dates list; falls back to the stored start)
  const sel = dates.find((d) => d.id === examDateId);
  const now = Date.now();
  const startMs = sel ? new Date(sel.startAt).getTime() : app.vsat_slot_datetime_1 ? new Date(String(app.vsat_slot_datetime_1)).getTime() : 0;
  const clickableFromMs = sel ? new Date(sel.clickableFrom).getTime() : startMs;
  const endMs = sel ? new Date(sel.endAt).getTime() : startMs ? startMs + 2 * 3600 * 1000 : 0;
  const inWindow = slotSelected && startMs > 0 && now >= clickableFromMs && now <= endMs;
  const windowClosed = slotSelected && endMs > 0 && now > endMs;

  return (
    <div className={card}>
      {/* MOCK */}
      <div className="flex flex-wrap items-center justify-between gap-3">
        <h2 className="font-display text-[19px] font-extrabold tracking-tight text-[#1b1030]">Mock test</h2>
        {mockDone ? (
          <span className={`${pill} bg-[#eafaf1] text-[#1f9d57]`}><Check size={14} strokeWidth={2.4} />Completed</span>
        ) : mockInProgress ? (
          <span className={`${pill} bg-[#f2ebfd] text-[#8a18ff]`}><span className="h-1.5 w-1.5 rounded-full bg-[#8a18ff]" />In progress</span>
        ) : null}
      </div>

      {mockDone ? (
        mockHasResult && (
          <div className="mt-4">
            {stats.length > 0 && (
              <dl className="grid overflow-hidden rounded-xl border border-[#e9e4f2] bg-[#fbfaff] sm:grid-cols-2">
                {stats.map(([k, v], i) => {
                  const isUrl = typeof v === "string" && v.startsWith("http");
                  const [main, of] = typeof v === "string" && v.includes(" / ") ? v.split(" / ") : [null, null];
                  return (
                    <div key={k} className={`px-5 py-4 ${i > 0 ? "border-t border-[#e9e4f2] sm:border-l sm:border-t-0" : ""} ${i > 1 ? "sm:border-t" : ""}`}>
                      <dt className="text-[12.5px] font-semibold text-[#6c6485]">{k}</dt>
                      <dd className="mt-1 font-display text-[28px] font-extrabold leading-none tracking-tight tabular-nums text-[#1b1030]">
                        {isUrl ? (
                          <a href={String(v)} target="_blank" rel="noopener noreferrer" className="inline-flex items-center gap-1.5 text-base font-bold text-[#8a18ff] hover:underline">View report <ExternalLink size={15} /></a>
                        ) : main !== null ? (
                          <>{main}<span className="ml-1 text-base font-bold text-[#a79fbd]">/ {of}</span></>
                        ) : (
                          String(v ?? "—")
                        )}
                      </dd>
                    </div>
                  );
                })}
              </dl>
            )}
            {sectionRows.map(([k, sections]) => (
              <div key={k} className="mt-5">
                <div className="flex items-baseline justify-between gap-3">
                  <h3 className="font-display text-sm font-bold text-[#1b1030]">Section-wise marks</h3>
                  <span className="text-xs font-semibold text-[#a79fbd]">{Object.keys(sections).length} sections</span>
                </div>
                <ul className="mt-2.5 grid gap-x-8 sm:grid-cols-2">
                  {Object.entries(sections).map(([name, val]) => {
                    const n = Number(val);
                    const tone = !Number.isFinite(n) ? "text-[#1b1030]" : n < 0 ? "text-[#d14343]" : n === 0 ? "text-[#b9b2cb]" : "text-[#1b1030]";
                    return (
                      <li key={name} className="flex items-center justify-between gap-4 border-b border-[#f0edf6] py-2.5 text-[13.5px]">
                        <span className="min-w-0 truncate text-[#4b4462]" title={name}>{name}</span>
                        <span className={`font-display font-bold tabular-nums ${tone}`}>{typeof val === "object" ? "—" : mark(val)}</span>
                      </li>
                    );
                  })}
                </ul>
              </div>
            ))}
          </div>
        )
      ) : mockInProgress ? (
        <div className="mt-3">
          <p className="text-sm leading-relaxed text-[#6c6485]">Once you finish, your result will appear here (it can take a little while to process).</p>
          <button onClick={() => launch("mock")} disabled={busy} className="mt-3 inline-flex items-center gap-1.5 text-sm font-semibold text-[#8a18ff] transition hover:text-[#7312e0] disabled:opacity-50">
            {busy ? "Opening…" : <>Didn’t finish? Re-enter the mock <ArrowRight size={16} /></>}
          </button>
        </div>
      ) : (
        <>
          <p className="mt-2 text-sm leading-relaxed text-[#6c6485]">Practice once before the real VSAT. Available once per applicant.</p>
          {(mockEnabled || isAdmin) ? (
            <button onClick={() => launch("mock")} disabled={busy} className={`mt-4 ${btn}`}>
              {busy ? "Opening…" : <>Start mock test{isAdmin && !mockEnabled ? " (admin)" : ""} <ArrowRight size={16} /></>}
            </button>
          ) : (
            <button disabled className={`mt-4 ${btnLocked}`} title="Coming soon"><Lock size={16} />Coming soon</button>
          )}
        </>
      )}

      {/* EXAM DATE — a button in the same box as the mock test; opens the dates to confirm */}
      <div className="mt-6 border-t border-[#e9e4f2] pt-5">
        {!slotSelected ? (
          <>
            <div className="flex flex-wrap items-center gap-3 sm:flex-nowrap">
              <span className={iconTile}><Calendar size={19} /></span>
              <div className="min-w-0 flex-1">
                <h3 className="font-display text-[15px] font-bold text-[#1b1030]">Exam date</h3>
                <p className="mt-0.5 text-[13px] leading-snug text-[#6c6485]">Pick your VSAT date — the Start-exam button goes live a few minutes before it.</p>
              </div>
              <button onClick={() => setShowDates((v) => !v)} disabled={busy} aria-expanded={showDates} className={`${btn} w-full sm:w-auto`}>
                {showDates ? "Hide dates" : "Select exam date"}
              </button>
            </div>
            {showDates && (
              <div className="mt-4 space-y-2.5">
                {dates.length === 0 && <p className="rounded-xl bg-[#f7f5fb] px-4 py-3 text-sm text-[#6c6485]">No exam dates are open yet — check back soon.</p>}
                {dates.map((d) => <ExamDateOption key={d.id} date={d} disabled={busy} onPick={() => selectDate(d.id)} />)}
              </div>
            )}
          </>
        ) : (
          <>
            <div className="flex items-center gap-3">
              <span className={iconTile}><Calendar size={19} /></span>
              <div className="min-w-0">
                <h3 className="font-display text-[15px] font-bold text-[#1b1030]">Your exam slot</h3>
                <p className="mt-0.5 text-[13px] text-[#6c6485]">{sel ? <><span className="font-semibold text-[#1b1030]">{sel.label}</span> · </> : null}{istFull(startMs)}</p>
              </div>
            </div>
            {isAdmin ? (
              <button onClick={() => launch("exam")} disabled={busy} className={`mt-4 ${btn}`}>{busy ? "Opening…" : <>Start exam (admin) <ArrowRight size={16} /></>}</button>
            ) : !examEnabled ? (
              <button disabled className={`mt-4 ${btnLocked}`}><Lock size={16} />Exam not open yet</button>
            ) : windowClosed ? (
              <p className="mt-4 inline-flex items-center gap-2 rounded-xl bg-[#fdeaea] px-4 py-2.5 text-sm font-semibold text-[#d14343]"><AlertCircle size={16} />Your exam window has closed.</p>
            ) : inWindow ? (
              <button onClick={() => launch("exam")} disabled={busy} className={`mt-4 ${btn}`}>{busy ? "Opening…" : <>Start exam <ArrowRight size={16} /></>}</button>
            ) : (
              <button disabled className={`mt-4 ${btnLocked}`}><Lock size={16} />Unlocks at {istFull(clickableFromMs)}</button>
            )}
          </>
        )}
      </div>

      {launchUrl && (
        <a href={launchUrl} target="_blank" rel="noopener noreferrer" className={`mt-4 ${btn}`}>Open your test <ExternalLink size={16} /></a>
      )}
      {note && <p className="mt-3 flex items-start gap-2 text-[13px] leading-snug text-[#7312e0]"><Info size={16} className="mt-px" />{note}</p>}
      {err && <p className="mt-3 flex items-start gap-2 text-[13px] leading-snug text-[#d14343]"><AlertCircle size={16} className="mt-px" />{err}</p>}
    </div>
  );
}

/** One open VSAT date in the picker. */
export function ExamDateOption({ date, disabled, onPick }: { date: OpenDate; disabled?: boolean; onPick: () => void }) {
  return (
    <button onClick={onPick} disabled={disabled}
      className="group flex w-full items-center gap-3 rounded-xl border border-[#e9e4f2] bg-white px-4 py-3 text-left transition hover:border-[#8a18ff] hover:bg-[#fbf8ff] disabled:opacity-50">
      <span className="min-w-0 flex-1">
        <span className="block font-display text-sm font-bold text-[#1b1030]">{date.label}</span>
        <span className="mt-0.5 block text-xs text-[#6c6485]">{istFull(date.startAt)} – {istTime(date.endAt)}</span>
      </span>
      <span className="inline-flex items-center gap-1 text-sm font-semibold text-[#8a18ff]">Confirm <ArrowRight size={15} className="transition group-hover:translate-x-0.5" /></span>
    </button>
  );
}
