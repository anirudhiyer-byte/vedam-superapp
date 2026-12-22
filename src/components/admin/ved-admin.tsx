"use client";

/**
 * Ved chatbot · admin page (/admin/ved). Two lists:
 *   Unanswered  questions Ved could not answer from the FAQ → add a FAQ from one, or ignore it
 *   FAQ         the list Ved answers from (public.ved_faq, 0271): add, edit, hide, import a CSV, export
 *
 * Every read and write goes through ved_admin_* database functions, which refuse non-admins themselves; this page
 * only hides. Text is shown as plain text. An edit reaches Ved within about 2 minutes (the server caches the list).
 */
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { FAQ_MAX_ANSWER, FAQ_MAX_QUESTION, parseFaqCsvRows, type FaqRow } from "@/lib/ved/faq";
import {
  FAQ_FILTERS, FAQ_STATE_LABEL, UNANSWERED_FILTERS, adminError, checkFaq, csvName, faqCsv, faqState, fmtIst, importSummary, searchFaqs, unansweredCsv,
  type AdminFaq, type FaqCounts, type FaqFilter, type Unanswered, type UnansweredCounts, type UnansweredFilter, type UnansweredStatus,
} from "@/lib/ved/admin";

type Client = ReturnType<typeof createClient>;
type Draft = { id: string | null; question: string; answer: string; stage: string; active: boolean; fromUnanswered: number | null };

const field = "w-full rounded-lg border border-border bg-background px-3 py-2 text-sm text-foreground outline-none focus:border-[color:rgb(var(--accent))]";
const btn = "rounded-lg border border-border-strong px-3 py-1.5 text-xs font-semibold text-foreground hover:bg-surface-warm disabled:opacity-50";
const btnMain = "rounded-lg bg-brand-gradient px-4 py-2 text-sm font-semibold text-white disabled:opacity-50";
const chip = (on: boolean) => `rounded-full border px-3 py-1 text-xs font-semibold ${on ? "border-transparent bg-foreground text-background" : "border-border-strong text-foreground hover:bg-surface-warm"}`;

function download(name: string, csv: string) {
  const url = URL.createObjectURL(new Blob(["\uFEFF" + csv], { type: "text/csv;charset=utf-8" }));
  const a = document.createElement("a");
  a.href = url; a.download = name; a.click();
  URL.revokeObjectURL(url);
}

/** One call to a ved_admin_* function → { ok, data } with a readable error. */
async function call<T>(supabase: Client, fn: string, p: Record<string, unknown>): Promise<{ ok: true; data: T } | { ok: false; error: string }> {
  const { data, error } = await supabase.rpc(fn, { p });
  const d = (data ?? {}) as { ok?: boolean; code?: string };
  return error || !d.ok ? { ok: false, error: adminError(d.code) } : { ok: true, data: data as T };
}

export function VedAdmin() {
  const [supabase] = useState(() => createClient());
  const [tab, setTab] = useState<"unanswered" | "faq">("unanswered");
  const [msg, setMsg] = useState<{ text: string; bad: boolean } | null>(null);
  const [draft, setDraft] = useState<Draft | null>(null);
  const [saving, setSaving] = useState(false);
  const [reload, setReload] = useState(0);

  async function saveDraft() {
    if (!draft) return;
    const bad = checkFaq(draft.question, draft.answer);
    if (bad) return setMsg({ text: bad, bad: true });
    setSaving(true);
    const p: Record<string, unknown> = { question: draft.question, answer: draft.answer, stage: draft.stage, active: draft.active };
    if (draft.id) p.id = draft.id;
    const r = await call<{ id: string }>(supabase, "ved_admin_faq_save", p);
    if (r.ok && draft.fromUnanswered !== null) {
      await call(supabase, "ved_admin_unanswered_set", { id: draft.fromUnanswered, status: "added_to_faq", note: r.data.id });
    }
    setSaving(false);
    if (!r.ok) return setMsg({ text: r.error, bad: true });
    setMsg({ text: `${r.data.id} saved. Ved will use the change within about 2 minutes.`, bad: false });
    setDraft(null);
    setReload((n) => n + 1);
  }

  return (
    <div className="mx-auto max-w-[1100px] px-4 py-8 sm:px-6">
      <span className="font-mono text-xs font-semibold lowercase tracking-[0.12em] text-accent">{"// ved chatbot"}</span>
      <h1 className="mt-2 font-display text-3xl font-extrabold tracking-tight text-heading">Ved: questions and FAQ</h1>
      <p className="mt-1 max-w-[70ch] text-sm text-muted">Ved answers only from the FAQ below. Questions it could not answer are listed so you can add them. Changes reach Ved within about 2 minutes.</p>

      <div className="mt-5 flex gap-2" role="tablist">
        <button type="button" role="tab" aria-selected={tab === "unanswered"} className={chip(tab === "unanswered")} onClick={() => setTab("unanswered")}>Unanswered questions</button>
        <button type="button" role="tab" aria-selected={tab === "faq"} className={chip(tab === "faq")} onClick={() => setTab("faq")}>FAQ</button>
      </div>
      {msg && <p className={`mt-4 rounded-lg border px-3 py-2 text-sm ${msg.bad ? "border-red-500/40 text-red-500" : "border-emerald-500/40 text-emerald-600"}`} role={msg.bad ? "alert" : "status"}>{msg.text}</p>}

      {draft && (
        <form className="mt-4 space-y-3 rounded-xl border border-border-strong p-4" onSubmit={(e) => { e.preventDefault(); void saveDraft(); }}>
          <p className="text-sm font-semibold text-heading">{draft.id ? `Edit ${draft.id}` : "New FAQ"}</p>
          <label className="block text-xs font-medium text-muted">Question ({draft.question.length}/{FAQ_MAX_QUESTION})
            <input className={`${field} mt-1`} value={draft.question} maxLength={FAQ_MAX_QUESTION} onChange={(e) => setDraft({ ...draft, question: e.target.value })} />
          </label>
          <label className="block text-xs font-medium text-muted">Answer ({draft.answer.length}/{FAQ_MAX_ANSWER}). Leave empty to keep it as a draft that Ved does not use.
            <textarea className={`${field} mt-1 min-h-[120px]`} value={draft.answer} maxLength={FAQ_MAX_ANSWER} onChange={(e) => setDraft({ ...draft, answer: e.target.value })} />
          </label>
          <div className="flex flex-wrap items-end gap-4">
            <label className="block text-xs font-medium text-muted">Stage (optional)
              <input className={`${field} mt-1`} style={{ width: "14rem" }} value={draft.stage} maxLength={60} onChange={(e) => setDraft({ ...draft, stage: e.target.value })} placeholder="VSAT, Scholarship, Hostel…" />
            </label>
            <label className="flex items-center gap-2 pb-2 text-sm text-foreground">
              <input type="checkbox" checked={draft.active} onChange={(e) => setDraft({ ...draft, active: e.target.checked })} /> Ved may use this FAQ
            </label>
          </div>
          <p className="text-xs text-muted">Do not write program or hostel fee amounts here: for those Ved sends the official fee pages. Never write &quot;Vedam B.Tech&quot;; the degree is from the partner university.</p>
          <div className="flex gap-2">
            <button type="submit" className={btnMain} disabled={saving}>{saving ? "Saving…" : "Save"}</button>
            <button type="button" className={btn} onClick={() => setDraft(null)} disabled={saving}>Cancel</button>
          </div>
        </form>
      )}

      {tab === "unanswered"
        ? <UnansweredList supabase={supabase} reload={reload} setMsg={setMsg} onAdd={(u) => { setMsg(null); setDraft({ id: null, question: u.question.slice(0, FAQ_MAX_QUESTION), answer: "", stage: "", active: true, fromUnanswered: u.id }); }} />
        : <FaqList supabase={supabase} reload={reload} setMsg={setMsg} onEdit={(f) => { setMsg(null); setDraft(f ? { id: f.id, question: f.question, answer: f.answer, stage: f.stage, active: f.active, fromUnanswered: null } : { id: null, question: "", answer: "", stage: "", active: true, fromUnanswered: null }); }} />}
    </div>
  );
}

type SetMsg = (m: { text: string; bad: boolean } | null) => void;

function UnansweredList({ supabase, reload, setMsg, onAdd }: { supabase: Client; reload: number; setMsg: SetMsg; onAdd: (u: Unanswered) => void }) {
  const [filter, setFilter] = useState<UnansweredFilter>("new");
  const [rows, setRows] = useState<Unanswered[]>([]);
  const [counts, setCounts] = useState<UnansweredCounts | null>(null);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState<number | null>(null);

  const load = useCallback(async () => {
    setLoading(true);
    const r = await call<{ rows: Unanswered[]; counts: UnansweredCounts }>(supabase, "ved_admin_unanswered_list", { status: filter });
    setLoading(false);
    if (!r.ok) { setRows([]); return setMsg({ text: r.error, bad: true }); }
    setRows(Array.isArray(r.data.rows) ? r.data.rows : []);
    setCounts(r.data.counts ?? null);
  }, [supabase, filter, setMsg]);
  useEffect(() => { void load(); }, [load, reload]);

  async function setStatus(u: Unanswered, status: UnansweredStatus) {
    setBusy(u.id);
    const r = await call(supabase, "ved_admin_unanswered_set", { id: u.id, status });
    setBusy(null);
    if (!r.ok) return setMsg({ text: r.error, bad: true });
    void load();
  }

  return (
    <section className="mt-5">
      <div className="flex flex-wrap items-center gap-2">
        {UNANSWERED_FILTERS.map((f) => <button key={f.id} type="button" className={chip(filter === f.id)} onClick={() => setFilter(f.id)}>{f.label}{counts ? ` (${counts[f.id] ?? 0})` : ""}</button>)}
        <button type="button" className={`${btn} ml-auto`} disabled={rows.length === 0} onClick={() => download(csvName("unanswered"), unansweredCsv(rows))}>Export CSV</button>
      </div>
      {loading ? <p className="mt-6 text-sm text-muted" role="status">Loading…</p> : rows.length === 0 ? <p className="mt-6 text-sm text-muted">Nothing here.</p> : (
        <ul className="mt-4 divide-y divide-border rounded-xl border border-border">
          {rows.map((u) => (
            <li key={u.id} className="flex flex-wrap items-start gap-3 p-3">
              <div className="min-w-0 flex-1">
                <p className="whitespace-pre-wrap break-words text-sm text-foreground">{u.question}</p>
                <p className="mt-1 text-xs text-muted">{fmtIst(u.created_at)}{u.status !== "new" ? ` · ${u.status === "added_to_faq" ? "Added to FAQ" : "Ignored"}${u.note ? ` (${u.note})` : ""}${u.handled_by ? ` by ${u.handled_by}` : ""}` : ""}</p>
              </div>
              <div className="flex shrink-0 gap-2">
                {u.status === "new" ? (<>
                  <button type="button" className={btn} disabled={busy === u.id} onClick={() => onAdd(u)}>Add as FAQ</button>
                  <button type="button" className={btn} disabled={busy === u.id} onClick={() => void setStatus(u, "ignored")}>Ignore</button>
                </>) : <button type="button" className={btn} disabled={busy === u.id} onClick={() => void setStatus(u, "new")}>Back to new</button>}
              </div>
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

function FaqList({ supabase, reload, setMsg, onEdit }: { supabase: Client; reload: number; setMsg: SetMsg; onEdit: (f: AdminFaq | null) => void }) {
  const [filter, setFilter] = useState<FaqFilter>("all");
  const [rows, setRows] = useState<AdminFaq[]>([]);
  const [counts, setCounts] = useState<FaqCounts | null>(null);
  const [loading, setLoading] = useState(true);
  const [query, setQuery] = useState("");
  const [pending, setPending] = useState<FaqRow[] | null>(null);
  const [importing, setImporting] = useState(false);
  const fileRef = useRef<HTMLInputElement>(null);

  const load = useCallback(async () => {
    setLoading(true);
    const r = await call<{ rows: AdminFaq[]; counts: FaqCounts }>(supabase, "ved_admin_faq_list", { filter });
    setLoading(false);
    if (!r.ok) { setRows([]); return setMsg({ text: r.error, bad: true }); }
    setRows(Array.isArray(r.data.rows) ? r.data.rows : []);
    setCounts(r.data.counts ?? null);
  }, [supabase, filter, setMsg]);
  useEffect(() => { void load(); }, [load, reload]);

  const shown = useMemo(() => searchFaqs(rows, query), [rows, query]);

  async function pick(file: File | undefined) {
    if (!file) return;
    if (file.size > 1_000_000) return setMsg({ text: "That file is larger than 1 MB. Export only the FAQ tab as CSV.", bad: true });
    const found = parseFaqCsvRows(await file.text());
    setPending(found);
    setMsg({ text: importSummary(found), bad: found.length === 0 });
    if (fileRef.current) fileRef.current.value = "";
  }

  async function runImport() {
    if (!pending || pending.length === 0) return;
    setImporting(true);
    const r = await call<{ added: number; updated: number; unchanged: number; skipped: number }>(supabase, "ved_admin_faq_import", { rows: pending });
    setImporting(false);
    setPending(null);
    if (!r.ok) return setMsg({ text: r.error, bad: true });
    setMsg({ text: `Import done: ${r.data.added} added, ${r.data.updated} updated, ${r.data.unchanged} unchanged, ${r.data.skipped} skipped. Empty answers in the file never replace an answer saved here.`, bad: false });
    void load();
  }

  return (
    <section className="mt-5">
      <div className="flex flex-wrap items-center gap-2">
        {FAQ_FILTERS.map((f) => <button key={f.id} type="button" className={chip(filter === f.id)} onClick={() => setFilter(f.id)}>{f.label}{counts ? ` (${counts[f.id] ?? 0})` : ""}</button>)}
        <div className="ml-auto w-56"><input className={field} value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Search…" aria-label="Search the FAQ" /></div>
      </div>
      <div className="mt-3 flex flex-wrap items-center gap-2">
        <button type="button" className={btnMain} onClick={() => onEdit(null)}>+ Add FAQ</button>
        <input ref={fileRef} type="file" accept=".csv,text/csv" className="hidden" onChange={(e) => void pick(e.target.files?.[0])} />
        <button type="button" className={btn} onClick={() => fileRef.current?.click()}>Import CSV</button>
        <button type="button" className={btn} disabled={rows.length === 0} onClick={() => download(csvName("faq"), faqCsv(rows))}>Export CSV</button>
        {pending && pending.length > 0 && (<>
          <button type="button" className={btnMain} disabled={importing} onClick={() => void runImport()}>{importing ? "Importing…" : `Import ${pending.length} rows`}</button>
          <button type="button" className={btn} disabled={importing} onClick={() => { setPending(null); setMsg(null); }}>Cancel import</button>
        </>)}
      </div>
      {loading ? <p className="mt-6 text-sm text-muted" role="status">Loading…</p> : shown.length === 0 ? <p className="mt-6 text-sm text-muted">Nothing here.</p> : (
        <ul className="mt-4 divide-y divide-border rounded-xl border border-border">
          {shown.map((f) => {
            const state = faqState(f);
            return (
              <li key={f.id} className="flex flex-wrap items-start gap-3 p-3">
                <div className="min-w-0 flex-1">
                  <p className="text-xs text-muted"><span className="font-mono">{f.id}</span>{f.stage ? ` · ${f.stage}` : ""} · <span className={state === "live" ? "text-emerald-600" : state === "draft" ? "text-amber-600" : "text-muted"}>{FAQ_STATE_LABEL[state]}</span></p>
                  <p className="mt-0.5 break-words text-sm font-semibold text-foreground">{f.question}</p>
                  <p className="mt-0.5 line-clamp-3 break-words text-sm text-muted">{f.answer || "No answer yet. Ved does not use this row."}</p>
                </div>
                <button type="button" className={`${btn} shrink-0`} onClick={() => onEdit(f)}>Edit</button>
              </li>
            );
          })}
        </ul>
      )}
    </section>
  );
}
