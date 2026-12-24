"use client";

/**
 * Growth → Calling → Callback Requests (Talk to your Counsellor, 0258). Admin only.
 *
 * Reads through ctc_admin_list and writes through ctc_admin_set_status; both refuse non-admins in the
 * database. Waiting / Open / No answer lists are oldest first (who has waited longest is on top); the rest are
 * newest first. "Waiting" = open + no answer (the student cannot ask again until the request is marked Called or
 * Closed). Rows waiting over 24 hours are marked "Over 24 h" (0262). The numbers on top come from ctc_admin_stats
 * (admin only). Export CSV downloads the rows on screen (formula-safe cells).
 */
import { useCallback, useEffect, useState } from "react";
import type { createClient } from "@/lib/supabase/client";
import {
  SOURCE_LABEL, STATUS_LABEL, callingLabel, csvFileName, dayLabel, fmtIst, pctLine, toCsv,
  type CtcFilter, type CtcRow, type CtcStats, type CtcStatus,
} from "@/lib/counsellor/request";
import { TOPIC_LABEL, isTopic } from "@/lib/counsellor/faqs";

type Client = ReturnType<typeof createClient>;
type Counts = Record<"open" | "no_answer" | "called" | "closed" | "all", number> & { overdue?: number };
const RANGES = [7, 14, 30] as const;
const LATE = { background: "rgba(255,90,120,.14)", borderColor: "rgba(255,90,120,.4)", color: "#ffd4dc" };

const FILTERS: { key: CtcFilter; label: string }[] = [
  { key: "waiting", label: "Waiting" }, { key: "open", label: "Open" }, { key: "no_answer", label: "No answer" },
  { key: "called", label: "Called" }, { key: "closed", label: "Closed" }, { key: "all", label: "All" },
];
const ACTIONS: Record<CtcStatus, { to: CtcStatus; label: string }[]> = {
  open: [{ to: "called", label: "Called" }, { to: "no_answer", label: "No answer" }, { to: "closed", label: "Close" }],
  no_answer: [{ to: "called", label: "Called" }, { to: "closed", label: "Close" }],
  called: [{ to: "open", label: "Re-open" }],
  closed: [{ to: "open", label: "Re-open" }],
};
const ERR: Record<string, string> = {
  FORBIDDEN: "Only admins can see call-back requests.",
  ALREADY_WAITING: "This student already has another request waiting.",
  NOT_FOUND: "That request is gone. Refresh the list.",
  BAD_REQUEST: "That change was not accepted.",
};

const countFor = (c: Counts | null, k: CtcFilter) =>
  !c ? null : k === "waiting" ? c.open + c.no_answer : c[k];

export function CallbackRequests({ supabase }: { supabase: Client }) {
  const [filter, setFilter] = useState<CtcFilter>("waiting");
  const [rows, setRows] = useState<CtcRow[]>([]);
  const [counts, setCounts] = useState<Counts | null>(null);
  const [loading, setLoading] = useState(true);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [notes, setNotes] = useState<Record<string, string>>({});
  const [msg, setMsg] = useState<string | null>(null);
  const [days, setDays] = useState<(typeof RANGES)[number]>(7);
  const [stats, setStats] = useState<CtcStats | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    const { data, error } = await supabase.rpc("ctc_admin_list", { p: { status: filter } });
    const d = (data ?? {}) as { ok?: boolean; code?: string; rows?: CtcRow[]; counts?: Counts };
    setLoading(false);
    if (error || !d.ok) { setRows([]); setMsg(ERR[d.code ?? ""] ?? "Couldn't load the list."); return; }
    setRows(Array.isArray(d.rows) ? d.rows : []);
    setCounts(d.counts ?? null);
  }, [supabase, filter]);
  useEffect(() => { void load(); }, [load]);

  const loadStats = useCallback(async () => {
    const { data, error } = await supabase.rpc("ctc_admin_stats", { p: { days } });
    const d = (data ?? {}) as { ok?: boolean } & Partial<CtcStats>;
    setStats(error || !d.ok ? null : (d as CtcStats));
  }, [supabase, days]);
  useEffect(() => { void loadStats(); }, [loadStats]);

  async function setStatus(r: CtcRow, to: CtcStatus) {
    setBusyId(r.id); setMsg(null);
    const note = notes[r.id];
    const p: Record<string, unknown> = { id: r.id, status: to };
    if (note !== undefined) p.note = note.trim() || null;
    const { data, error } = await supabase.rpc("ctc_admin_set_status", { p });
    setBusyId(null);
    const d = (data ?? {}) as { ok?: boolean; code?: string };
    if (error || !d.ok) { setMsg(ERR[d.code ?? ""] ?? "Couldn't save. Try again."); return; }
    setNotes((n) => { const x = { ...n }; delete x[r.id]; return x; });
    await Promise.all([load(), loadStats()]);
  }

  function exportCsv() {
    const blob = new Blob(["\uFEFF" + toCsv(rows)], { type: "text/csv;charset=utf-8" });
    const a = document.createElement("a");
    a.href = URL.createObjectURL(blob);
    a.download = csvFileName();
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  }

  return (
    <div className="cl-page">
      <div className="cl-bar">
        <span className="cl-sub">Last</span>
        {RANGES.map((n) => (
          <button key={n} type="button" className={days === n ? "cl-add" : "cl-ghost"} onClick={() => setDays(n)} aria-pressed={days === n}>{n} days</button>
        ))}
      </div>
      {stats && <StatsView s={stats} />}
      <div className="cl-bar">
        {FILTERS.map((f) => {
          const n = countFor(counts, f.key);
          return (
            <button key={f.key} type="button" className={filter === f.key ? "cl-add" : "cl-ghost"} onClick={() => setFilter(f.key)} aria-pressed={filter === f.key}>
              {f.label}{n !== null ? ` · ${n}` : ""}
            </button>
          );
        })}
        {!!counts?.overdue && (
          <span className="cl-tag" style={LATE} title="Waiting over 24 hours with no call">{counts.overdue} waiting over 24 h</span>
        )}
        <span style={{ flex: 1 }} />
        <button type="button" className="cl-ghost" onClick={() => { void load(); void loadStats(); }} disabled={loading}>Refresh</button>
        <button type="button" className="cl-ghost" onClick={exportCsv} disabled={!rows.length}>Export CSV</button>
      </div>
      {msg && <div className="cl-err" role="alert" onClick={() => setMsg(null)}>{msg}</div>}
      <div className="cl-tablewrap">
        <table className="cl-table">
          <thead>
            <tr><th>Asked (IST)</th><th>Student</th><th>Question</th><th>From</th><th>Lead stage</th><th>Status</th><th>Action</th><th>Calling</th><th>Note</th></tr>
          </thead>
          <tbody>
            {loading && <tr><td colSpan={9} className="cl-mid">Loading…</td></tr>}
            {!loading && rows.length === 0 && <tr><td colSpan={9} className="cl-mid">No requests here.</td></tr>}
            {!loading && rows.map((r) => (
              <tr key={r.id} style={r.overdue ? { background: "rgba(255,90,120,.06)" } : undefined}>
                <td className="cl-mono" style={{ whiteSpace: "nowrap" }}>
                  {fmtIst(r.created_at)}
                  {r.overdue && <div style={{ marginTop: 4 }}><span className="cl-tag" style={LATE}>Over 24 h</span></div>}
                  {!!r.reminders && (
                    <div className="cl-sub" style={{ marginTop: 4 }}>
                      {r.reminders} reminder{r.reminders > 1 ? "s" : ""}{r.last_reminder_at ? ` · last ${fmtIst(r.last_reminder_at)}` : ""}
                    </div>
                  )}
                </td>
                <td>
                  <div className="cl-name">{r.name || "—"}
                    <span className="cl-sub">{r.phone || "no phone"}</span>
                    <span className="cl-sub">{r.email || ""}</span>
                  </div>
                </td>
                <td style={{ minWidth: 200, maxWidth: 320, whiteSpace: "pre-wrap", color: "var(--ink)" }}>
                  {isTopic(r.topic) && <span className="cl-tag cl-tag-a" style={{ display: "inline-block", marginBottom: 4 }}>{TOPIC_LABEL[r.topic]}</span>}
                  <div>{r.question}</div>
                </td>
                <td><span className="cl-tag">{SOURCE_LABEL[r.source] ?? r.source}</span></td>
                <td>{r.lead_stage || "—"}</td>
                <td>
                  <span className={r.status === "called" ? "cl-tag cl-tag-paid" : r.status === "open" ? "cl-tag cl-tag-a" : "cl-tag"}>{STATUS_LABEL[r.status] ?? r.status}</span>
                  {r.closed_at && <div className="cl-sub" style={{ marginTop: 4 }}>{fmtIst(r.closed_at)}{r.closed_by ? ` · ${r.closed_by}` : ""}</div>}
                </td>
                <td>
                  {/* stacked, so the column stays narrow and fits a 1280px screen next to Status */}
                  <div style={{ display: "flex", flexDirection: "column", alignItems: "flex-start", gap: 2, whiteSpace: "nowrap" }}>
                    {(ACTIONS[r.status] ?? []).map((a) => (
                      <button key={a.to} type="button" className="cl-link" disabled={busyId === r.id} onClick={() => void setStatus(r, a.to)}>{a.label}</button>
                    ))}
                  </div>
                </td>
                <td className="cl-sub" style={{ minWidth: 150, maxWidth: 220 }}>{callingLabel(r.calling)}</td>
                <td className="cl-rem">
                  <div className="cl-remedit">
                    <input aria-label="Note" maxLength={500} placeholder="Add a note" value={notes[r.id] ?? r.note ?? ""}
                      onChange={(e) => setNotes((n) => ({ ...n, [r.id]: e.target.value }))} />
                  </div>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="cl-sub">A student can ask again only after their request is marked Called or Closed. No answer keeps it waiting for another try. A student who waits 24 hours can send a reminder; it goes to the top of the calling queue as an alert. A note is saved with the next action.</p>
    </div>
  );
}

/** The four success numbers from the review doc, for the chosen range (ctc_admin_stats). */
function StatsView({ s }: { s: CtcStats }) {
  const max = Math.max(1, ...s.per_day.map((d) => d.n));
  const cards = [
    { k: "req", v: String(s.requests), label: "Requests", sub: `${s.students} student${s.students === 1 ? "" : "s"}` },
    { k: "24h", v: pctLine(s.called_24h, s.called_24h_base), label: "Called within 24 h", sub: "Of requests already called or waiting 24 h+" },
    { k: "new", v: String(s.new_leads), label: "New leads from this page", sub: "Signed up here first" },
    { k: "app", v: String(s.to_application), label: "Moved to application", sub: "Asked, then applied" },
  ];
  return (
    <div style={{ display: "grid", gap: 12 }}>
      <div className="cl-cards">
        {cards.map((c) => (
          <div key={c.k} className="cl-card">
            <div className="cl-cv" style={c.k === "24h" ? { fontSize: 18 } : undefined}>{c.v}</div>
            <div className="cl-cl">{c.label}</div>
            <div className="cl-cs">{c.sub}</div>
          </div>
        ))}
      </div>
      {s.per_day.length > 0 && (
        <div className="cl-break">
          <h4>Requests per day</h4>
          {s.per_day.map((d) => (
            <div key={d.day} className="cl-brow">
              <span className="cl-bk">{dayLabel(d.day)}</span>
              <span className="cl-bbar"><i style={{ width: `${(d.n / max) * 100}%` }} /></span>
              <span className="cl-bv">{d.n}</span>
            </div>
          ))}
        </div>
      )}
    </div>
  );
}
