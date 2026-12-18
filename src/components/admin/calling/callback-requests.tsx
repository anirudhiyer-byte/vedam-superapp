"use client";

/**
 * Growth → Calling → Callback Requests (Talk to your Counsellor, 0258). Admin only.
 *
 * Reads through ctc_admin_list and writes through ctc_admin_set_status; both refuse non-admins in the
 * database. Newest first. "Waiting" = open + no answer (the student cannot ask again until the request is
 * marked Called or Closed). Export CSV downloads the rows on screen (formula-safe cells).
 */
import { useCallback, useEffect, useState } from "react";
import type { createClient } from "@/lib/supabase/client";
import {
  SOURCE_LABEL, STATUS_LABEL, callingLabel, csvFileName, fmtIst, toCsv, type CtcFilter, type CtcRow, type CtcStatus,
} from "@/lib/counsellor/request";

type Client = ReturnType<typeof createClient>;
type Counts = Record<"open" | "no_answer" | "called" | "closed" | "all", number>;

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
    await load();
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
        {FILTERS.map((f) => {
          const n = countFor(counts, f.key);
          return (
            <button key={f.key} type="button" className={filter === f.key ? "cl-add" : "cl-ghost"} onClick={() => setFilter(f.key)} aria-pressed={filter === f.key}>
              {f.label}{n !== null ? ` · ${n}` : ""}
            </button>
          );
        })}
        <span style={{ flex: 1 }} />
        <button type="button" className="cl-ghost" onClick={() => void load()} disabled={loading}>Refresh</button>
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
              <tr key={r.id}>
                <td className="cl-mono" style={{ whiteSpace: "nowrap" }}>{fmtIst(r.created_at)}</td>
                <td>
                  <div className="cl-name">{r.name || "—"}
                    <span className="cl-sub">{r.phone || "no phone"}</span>
                    <span className="cl-sub">{r.email || ""}</span>
                  </div>
                </td>
                <td style={{ minWidth: 200, maxWidth: 320, whiteSpace: "pre-wrap", color: "var(--ink)" }}>{r.question}</td>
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
      <p className="cl-sub">A student can ask again only after their request is marked Called or Closed. No answer keeps it waiting for another try. A note is saved with the next action.</p>
    </div>
  );
}
