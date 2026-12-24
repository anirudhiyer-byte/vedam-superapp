"use client";

/**
 * Growth → Calling → Call Log (migration 0277). Admin only.
 *
 * Reads through calling_call_log, which refuses anyone who is not an admin in the database. Newest call first,
 * 50 at a time; "Load more" asks for the rows after the last one shown (keyset), so a new call never repeats or
 * hides a row. The four numbers on top cover the same filters and come with the first page.
 * A recording plays through /api/calling/recording/<file> (admins only since 0277), one at a time.
 */
import { useCallback, useEffect, useRef, useState } from "react";
import type { createClient } from "@/lib/supabase/client";
import { DarkSelect } from "@/components/admin/dark-select";
import {
  CALL_LOG_SEARCH_MAX, EMPTY_FILTERS, callLogError, callLogParams, callStatusLabel, callStatusTone, callTime, checkCallLogFilters,
  istDay, mergeRows, resultLabel, safeRecordingUrl, talkTime, talkTotal,
  type CallLogCursor, type CallLogFilters, type CallLogResponse, type CallLogRow, type CallLogTotals,
} from "@/lib/calling/call-log";

type Client = ReturnType<typeof createClient>;
type Caller = { id: string; email: string };

const RANGES: { key: string; label: string; days: number | null }[] = [
  { key: "today", label: "Today", days: 0 }, { key: "7", label: "7 days", days: 6 },
  { key: "30", label: "30 days", days: 29 }, { key: "all", label: "All", days: null },
];
const ANSWERED = [
  { value: "", label: "All calls" }, { value: "yes", label: "Answered" }, { value: "no", label: "Not answered" },
];
const TONE_CLASS = { ok: "cl-tag cl-tag-paid", no: "cl-tag cl-lg-no", wait: "cl-tag" } as const;
const COLS = 7;

const lastDays = (days: number | null): Pick<CallLogFilters, "from" | "to"> =>
  days === null ? { from: "", to: "" } : { from: istDay(days), to: istDay(0) };

export function CallLog({ supabase }: { supabase: Client }) {
  const [filters, setFilters] = useState<CallLogFilters>(() => ({ ...EMPTY_FILTERS, ...lastDays(6) }));
  const [search, setSearch] = useState("");
  const [callers, setCallers] = useState<Caller[]>([]);
  const [rows, setRows] = useState<CallLogRow[]>([]);
  const [next, setNext] = useState<CallLogCursor | null>(null);
  const [totals, setTotals] = useState<CallLogTotals | null>(null);
  const [loading, setLoading] = useState(true);
  const [more, setMore] = useState(false);
  const [err, setErr] = useState<string | null>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const [badAudio, setBadAudio] = useState<Record<string, boolean>>({});
  const seq = useRef(0);

  useEffect(() => {
    let on = true;
    (async () => {
      const { data } = await supabase.rpc("calling_callers");
      if (on && Array.isArray(data)) setCallers(data as Caller[]);
    })();
    return () => { on = false; };
  }, [supabase]);

  const fetchPage = useCallback(async (f: CallLogFilters, cursor: CallLogCursor | null) => {
    const { data, error } = await supabase.rpc("calling_call_log", { p: callLogParams(f, cursor) });
    const d = (data ?? {}) as CallLogResponse;
    if (error) return { ok: false as const, msg: callLogError(/forbidden/i.test(error.message) ? "forbidden" : null) };
    if (!d.ok) return { ok: false as const, msg: callLogError(d.error, d.key) };
    return { ok: true as const, rows: Array.isArray(d.rows) ? d.rows : [], next: d.next ?? null, totals: d.totals ?? null };
  }, [supabase]);

  // first page + totals, whenever the filters change
  useEffect(() => {
    const bad = checkCallLogFilters(filters);
    const me = ++seq.current;
    setOpenId(null);
    if (bad) { setErr(bad); setRows([]); setNext(null); setTotals(null); setLoading(false); return; }
    setLoading(true); setErr(null);
    void (async () => {
      const r = await fetchPage(filters, null);
      if (me !== seq.current) return; // a newer filter change has started
      setLoading(false);
      if (!r.ok) { setErr(r.msg); setRows([]); setNext(null); setTotals(null); return; }
      setRows(r.rows); setNext(r.next); setTotals(r.totals);
    })();
  }, [filters, fetchPage]);

  async function loadMore() {
    if (!next || more || loading) return;
    const me = seq.current;
    setMore(true);
    const r = await fetchPage(filters, next);
    if (me !== seq.current) return;
    setMore(false);
    if (!r.ok) { setErr(r.msg); return; }
    setErr(null);
    setRows((have) => mergeRows(have, r.rows)); setNext(r.next);
  }

  const patch = (p: Partial<CallLogFilters>) => setFilters((f) => ({ ...f, ...p }));
  const applySearch = () => patch({ search: search.trim() });
  const reset = () => { setSearch(""); setFilters({ ...EMPTY_FILTERS, ...lastDays(6) }); };
  const rangeOn = (days: number | null) => {
    const r = lastDays(days);
    return filters.from === r.from && filters.to === r.to;
  };

  const cards = [
    { k: "calls", label: "Total calls", v: totals ? String(totals.calls) : "—", sub: totals?.no_report ? `${totals.no_report} with no report yet` : "" },
    { k: "answered", label: "Answered", v: totals ? String(totals.answered) : "—", sub: totals && totals.calls > 0 ? `${Math.round((totals.answered * 100) / totals.calls)}% of calls` : "" },
    { k: "missed", label: "Not answered", v: totals ? String(totals.not_answered) : "—", sub: "" },
    { k: "talk", label: "Talk time", v: totals ? talkTotal(totals.talk_sec) : "—", sub: "" },
  ];

  return (
    <div className="cl-page">
      <style>{CSS}</style>
      <div className="cl-cards cl-lg-cards">
        {cards.map((c) => (
          <div key={c.k} className={c.k === "answered" ? "cl-card cl-card-a" : "cl-card"}>
            <div className="cl-cv">{loading ? "…" : c.v}</div>
            <div className="cl-cl">{c.label}</div>
            {c.sub && !loading && <div className="cl-cs">{c.sub}</div>}
          </div>
        ))}
      </div>

      <div className="cl-bar">
        {RANGES.map((r) => (
          <button key={r.key} type="button" className={rangeOn(r.days) ? "cl-add" : "cl-ghost"} aria-pressed={rangeOn(r.days)}
            onClick={() => patch(lastDays(r.days))}>{r.label}</button>
        ))}
        <label className="cl-lg-date">
          <span className="cl-sub">From</span>
          <input type="date" aria-label="From date (IST)" value={filters.from} max={filters.to || undefined} onChange={(e) => patch({ from: e.target.value })} />
        </label>
        <label className="cl-lg-date">
          <span className="cl-sub">To</span>
          <input type="date" aria-label="To date (IST)" value={filters.to} min={filters.from || undefined} onChange={(e) => patch({ to: e.target.value })} />
        </label>
      </div>
      <div className="cl-bar">
        <form className="cl-search cl-lg-search" role="search" onSubmit={(e) => { e.preventDefault(); applySearch(); }}>
          <input aria-label="Search by student name or phone" placeholder="Name or phone" maxLength={CALL_LOG_SEARCH_MAX}
            value={search} onChange={(e) => setSearch(e.target.value)} />
          <button type="submit">Search</button>
        </form>
        <div className="cl-filt cl-w180 cl-lg-sel">
          <DarkSelect value={filters.caller} onChange={(v) => patch({ caller: v })}
            options={[{ value: "", label: "All callers" }, ...callers.map((c) => ({ value: c.id, label: c.email }))]} />
        </div>
        <div className="cl-filt cl-w160">
          <DarkSelect value={filters.answered} onChange={(v) => patch({ answered: v === "yes" || v === "no" ? v : "" })} options={ANSWERED} />
        </div>
        <button type="button" className="cl-ghost" onClick={reset}>Reset</button>
        <span style={{ flex: 1 }} />
        <button type="button" className="cl-ghost" disabled={loading} onClick={() => setFilters((f) => ({ ...f }))}>Refresh</button>
      </div>

      {err && <div className="cl-err" role="alert" onClick={() => setErr(null)}>{err}</div>}

      <div className="cl-tablewrap">
        <table className="cl-table cl-lg-table">
          <thead>
            <tr><th>Time (IST)</th><th>Student</th><th>Caller</th><th>Status</th><th>Talk time</th><th>Result</th><th>Recording</th></tr>
          </thead>
          <tbody>
            {loading && <tr><td colSpan={COLS} className="cl-mid">Loading…</td></tr>}
            {!loading && !err && rows.length === 0 && <tr><td colSpan={COLS} className="cl-mid">No calls match these filters.</td></tr>}
            {!loading && err && rows.length === 0 && <tr><td colSpan={COLS} className="cl-mid">Nothing to show.</td></tr>}
            {!loading && rows.map((r) => {
              const rec = safeRecordingUrl(r.recording_url);
              const open = openId === r.id;
              return (
                <RowView key={r.id} r={r} rec={rec} open={open} bad={!!badAudio[r.id]}
                  onToggle={() => setOpenId(open ? null : r.id)}
                  onBad={() => setBadAudio((b) => ({ ...b, [r.id]: true }))} />
              );
            })}
          </tbody>
        </table>
      </div>

      <div className="cl-pager">
        <span>
          {loading ? "" : totals ? `Showing ${rows.length} of ${totals.calls} call${totals.calls === 1 ? "" : "s"}` : `Showing ${rows.length}`}
        </span>
        {next && !loading && (
          <button type="button" className="cl-ghost" onClick={() => void loadMore()} disabled={more}>{more ? "Loading…" : "Load more"}</button>
        )}
      </div>
      <p className="cl-sub">
        Dates are IST days. Result is what the caller saved in Next Lead after that call; &quot;Not saved&quot; means nothing was saved before
        the student&apos;s next call. Recordings are for admins only.
      </p>
    </div>
  );
}

function RowView({ r, rec, open, bad, onToggle, onBad }: {
  r: CallLogRow; rec: string | null; open: boolean; bad: boolean; onToggle: () => void; onBad: () => void;
}) {
  return (
    <>
      <tr className={open ? "cl-on" : undefined}>
        <td className="cl-mono" style={{ whiteSpace: "nowrap" }}>{callTime(r.at)}</td>
        <td>
          <div className="cl-name">{r.student || "Unknown number"}
            <span className="cl-sub">{r.phone || "no phone"}{r.direction === "inbound" ? " · incoming" : ""}</span>
          </div>
        </td>
        <td>{r.caller || "—"}</td>
        <td><span className={TONE_CLASS[callStatusTone(r.status)]}>{callStatusLabel(r.status)}</span></td>
        <td className="cl-mono" style={{ whiteSpace: "nowrap" }}>{talkTime(r.talk_sec)}</td>
        <td style={{ minWidth: 160, maxWidth: 300 }}>
          <span className={r.result ? "cl-lg-res" : "cl-sub"}>{resultLabel(r.result, r.reason)}</span>
          {r.note && <div className="cl-sub" style={{ whiteSpace: "pre-wrap", marginTop: 2 }}>{r.note}</div>}
        </td>
        <td>
          {rec
            ? <button type="button" className="cl-link" aria-expanded={open} onClick={onToggle}>{open ? "Close" : "▶ Play"}</button>
            : <span className="cl-sub">—</span>}
        </td>
      </tr>
      {open && rec && (
        <tr className="cl-on">
          <td colSpan={COLS}>
            <div className="cl-lg-audio">
              {/* preload="none": nothing is fetched for a row until its Play button is pressed; then it starts */}
              {!bad && <audio controls autoPlay preload="none" src={rec} onError={onBad} aria-label={`Recording of the call with ${r.student || "this number"}`} />}
              {bad && <span className="cl-sub" role="status">Recording not available yet</span>}
            </div>
          </td>
        </tr>
      )}
    </>
  );
}

const CSS = `
.cl-lg-cards{grid-template-columns:repeat(4,minmax(0,1fr))}
.cl-lg-table{min-width:880px}
.cl-lg-no{background:rgba(255,90,120,.12);border-color:rgba(255,90,120,.35);color:#ffc2cd}
.cl-lg-res{color:var(--ink)}
/* the input may shrink, so the Search button never slides under the next filter; a long caller email is cut with … */
.cl-lg-search input{min-width:0}
.cl-lg-sel{max-width:280px}
.cl-lg-date{display:inline-flex;align-items:center;gap:6px}
.cl-lg-date input{background:rgba(130,150,255,.06);border:1px solid var(--line);border-radius:10px;color:var(--ink);font-size:12.5px;padding:8px 10px;outline:none;color-scheme:dark;min-width:0}
.cl-lg-date input:focus{border-color:rgba(52,226,176,.4)}
/* sticky: the player stays on screen when the table is scrolled sideways on a phone */
.cl-lg-audio{position:sticky;left:12px;display:flex;align-items:center;gap:12px;padding:4px 0;width:min(520px,calc(100vw - 90px))}
.cl-lg-audio audio{width:100%;height:36px}
@media(max-width:720px){
  .cl-lg-cards{grid-template-columns:repeat(2,minmax(0,1fr))}
  .cl-lg-cards .cl-cv{font-size:21px}
  .cl-lg-date{flex:1 1 130px}
  .cl-lg-date input{flex:1;width:100%}
  .cl-w180,.cl-w160{flex:1 1 140px;min-width:0}
}
`;
