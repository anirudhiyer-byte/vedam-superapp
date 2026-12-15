"use client";

import { useCallback, useEffect, useState } from "react";
import type { createClient } from "@/lib/supabase/client";
import { DarkSelect } from "@/components/admin/dark-select";
import { SoftphoneBar, useSoftphone } from "@/components/caller/softphone";
import { callingStageLabel } from "@/lib/calling/stage";
import {
  NOT_INTERESTED_REASONS, NOTE_MAX, OUTCOMES, checkDisposition, formatIst, levelLabel, nextLeadError, sourceLine, toIstLocal,
  type DispositionDraft,
} from "@/lib/calling/next-lead";

/**
 * Caller console · Next Lead and My callbacks (migration 0243; shown only while calling_next_lead is on).
 * The database picks the lead (calling_next_lead: one lead per caller at a time, FOR UPDATE SKIP LOCKED),
 * checks ownership and every disposition value (calling_dispose). Calls go through the existing
 * /api/calling/call route, which still refuses a lead that is not assigned to this caller.
 */

type Client = ReturnType<typeof createClient>;
type Json = Record<string, unknown>;
const str = (v: unknown) => (v == null ? "" : String(v));

const CALL_ERR: Record<string, string> = {
  disabled: "Calling isn't switched on yet.", no_agent: "You're not set up for calling yet — ask an admin to map your TeleCMI user.",
  not_your_lead: "That lead isn't assigned to you.", bad_number: "This lead has no valid phone number.",
  NOT_CONFIGURED: "Calling isn't configured yet.", RATE_LIMITED: "Too many calls — wait a moment.",
  TELEPHONY_REJECTED: "The phone system rejected the call. Check your TeleCMI setup.", TELEPHONY_UNREACHABLE: "Couldn't reach the phone system.",
};
const EMPTY: DispositionDraft = { outcome: "", reason: "", callbackLocal: "", note: "" };

export function NextLead({ supabase, onDisposed }: { supabase: Client; onDisposed?: () => void }) {
  const [lead, setLead] = useState<Json | null>(null);
  const [info, setInfo] = useState<string | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [tele, setTele] = useState(false);
  const [call, setCall] = useState<{ state: "ringing" | "done" | "err"; msg?: string } | null>(null);
  const [form, setForm] = useState<DispositionDraft>(EMPTY);
  const [fErr, setFErr] = useState<Record<string, string>>({});
  const sp = useSoftphone(tele);

  useEffect(() => { let on = true; void supabase.rpc("calling_telecmi_on").then(({ data }) => { if (on) setTele(data === true); }); return () => { on = false; }; }, [supabase]);

  const fetchLead = useCallback(async (peek: boolean) => {
    setBusy(true); setErr(null); setInfo(null);
    const { data, error } = await supabase.rpc("calling_next_lead", { p: peek ? { peek: true } : {} });
    setBusy(false); setLoading(false);
    if (error) { setErr(error.code === "42501" ? "Next Lead is only for callers." : error.message); return; }
    const d = (data ?? {}) as Json;
    if (!d.ok) { setLead(null); setInfo(nextLeadError(str(d.error), { opens_at: str(d.opens_at) || null })); return; }
    const l = (d.lead ?? null) as Json | null;
    setLead(l);
    if (!l && d.empty) setInfo("No lead to call right now. Try again in a few minutes.");
    if (l && !peek && d.pending) setInfo("Finish this lead first — save what happened on the call.");
    setForm(EMPTY); setFErr({}); setCall(null);
  }, [supabase]);

  useEffect(() => { void fetchLead(true); }, [fetchLead]);

  async function placeCall(id: string) {
    const fail = (msg: string) => setCall({ state: "err", msg });
    if (sp.phase !== "off") {
      if (sp.phase !== "ready") { fail("Your browser phone isn't connected yet — see the bar above."); return; }
      if (sp.line !== "idle") { fail("Finish the current call first."); return; }
      if (!(await sp.prepare())) { fail("Allow microphone access in your browser to call from here."); return; }
      sp.expectCall();
    }
    setCall({ state: "ringing" });
    try {
      const res = await fetch("/api/calling/call", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ lead_id: id }) });
      const d = (await res.json().catch(() => ({}))) as { ok?: boolean; code?: string; mode?: string };
      if (d.ok) setCall({ state: "done", msg: d.mode === "softphone" ? "Ringing in your browser…" : "Ringing your phone…" });
      else { sp.cancelExpect(); fail(CALL_ERR[d.code ?? ""] ?? "Couldn't start the call."); }
    } catch {
      sp.cancelExpect();
      fail("Network error — try again.");
    }
  }

  async function save() {
    if (!lead) return;
    const c = checkDisposition(str(lead.id), form);
    if (!c.ok) { setFErr(c.errors as Record<string, string>); return; }
    setFErr({}); setBusy(true); setErr(null);
    const { data, error } = await supabase.rpc("calling_dispose", { p: c.request });
    setBusy(false);
    if (error) { setErr(error.message); return; }
    const d = (data ?? {}) as Json;
    if (!d.ok) {
      const key = str(d.key);
      const msg = nextLeadError(str(d.error), { hours_start: str(d.hours_start), hours_end: str(d.hours_end) });
      if (key || str(d.error).startsWith("callback")) setFErr({ [key || "callback_at"]: msg });
      else setErr(msg);
      if (d.error === "not_your_lead" || d.error === "not_found" || d.error === "closed") { setLead(null); setInfo(msg); }
      return;
    }
    setLead(null); setForm(EMPTY); setCall(null);
    setInfo(d.callback_at ? `Saved. Callback set for ${formatIst(str(d.callback_at))} — it's in My callbacks.` : "Saved.");
    onDisposed?.();
  }

  const id = str(lead?.id);
  const src = sourceLine(lead?.source as Json | null);
  const notes = Array.isArray(lead?.notes) ? (lead?.notes as Json[]) : [];
  const out = form.outcome;
  // an error goes away as soon as its field is changed
  const clearErr = (k: string) => setFErr((e) => { if (!(k in e)) return e; const n = { ...e }; delete n[k]; return n; });
  const showCb = out === "callback" || out === "interested";

  return (
    <div className="cc-page">
      <style>{NL_CSS}</style>
      {err && <div className="cc-err" onClick={() => setErr(null)}>{err} · dismiss</div>}
      <SoftphoneBar sp={sp} />
      {info && <div className="nl-info">{info}</div>}
      {loading && <div className="cc-mid">Loading…</div>}

      {!loading && !lead && (
        <div className="nl-empty">
          <button className="nl-next" disabled={busy} onClick={() => void fetchLead(false)}>{busy ? "Finding…" : "Next Lead →"}</button>
          <p className="cc-mut">You get one lead at a time. Due callbacks come first.</p>
        </div>
      )}

      {lead && (
        <div className="cc-card nl-card">
          <div className="nl-head">
            <div>
              <div className="cc-cname">{str(lead.name) || "—"}
                {lead.level != null && <span className={`cc-badge nl-lv nl-lv${str(lead.level)}`}>{lead.hold === "priority" ? "Priority" : levelLabel(Number(lead.level))}</span>}
                {lead.registered ? <span className="cc-badge cc-ok">on Vedam One</span> : null}
                {lead.vsat_paid ? <span className="cc-badge cc-paid">VSAT paid</span> : null}
              </div>
              <div className="cc-cmeta">
                <a className="cc-tel" href={`tel:${str(lead.phone)}`}>{str(lead.phone)}</a>
                {str(lead.email) && <span className="cc-mut">{str(lead.email)}</span>}
                {str(lead.stream) && <span>{str(lead.stream)}</span>}
                <span className="cc-mut">· {str(lead.call_count) || "0"} calls{Number(lead.attempts) > 0 ? ` · ${str(lead.attempts)} unanswered` : ""}</span>
              </div>
            </div>
            {lead.lease_until ? <span className="cc-mut nl-lease">Yours until {formatIst(str(lead.lease_until))}</span> : null}
          </div>

          <div className="nl-grid">
            <div><label>Stage</label><div>{str(lead.stage) ? callingStageLabel(lead.stage) : "—"}</div></div>
            <div><label>Why call</label><div>{str(lead.reason) || "—"}</div></div>
            <div><label>Source</label><div>{src || "—"}</div></div>
            {lead.callback_at ? <div><label>Callback</label><div>{formatIst(str(lead.callback_at))}{str(lead.callback_by) ? ` · promised by ${str(lead.callback_by)}` : ""}</div></div> : null}
          </div>
          {str(lead.script) && <div className="nl-script"><label>What to say</label><p>{str(lead.script)}</p></div>}
          {notes.length > 0 && (
            <div className="nl-notes"><label>Notes</label>
              {notes.map((n, i) => <div key={i} className="nl-note"><span className="cc-mut">{formatIst(str(n.at))} · {str(n.by)}</span> {str(n.note)}</div>)}
            </div>
          )}

          <div className="cc-controls">
            {tele && <button className="cc-call" disabled={call?.state === "ringing"} onClick={() => void placeCall(id)}>{call?.state === "ringing" ? "Calling…" : "📞 Call"}</button>}
            {!tele && <a className="cc-call nl-tel" href={`tel:${str(lead.phone)}`}>📞 Call</a>}
          </div>
          {call && <div className={`cc-callmsg ${call.state}`}>{call.state === "ringing" ? "Starting call…" : call.msg}</div>}

          <form className="nl-form" onSubmit={(e) => { e.preventDefault(); void save(); }}>
            <div className="nl-ftitle">What happened? <span className="cc-mut">(required before the next lead)</span></div>
            <div className="nl-outs">
              {OUTCOMES.map((o) => (
                <button type="button" key={o.value} title={o.hint} className={out === o.value ? "on" : ""}
                  onClick={() => { setFErr({}); setForm((f) => ({ ...f, outcome: o.value, reason: o.value === "not_interested" ? f.reason : "", callbackLocal: o.value === "callback" || o.value === "interested" ? f.callbackLocal : "" })); }}>
                  {o.label}
                </button>
              ))}
            </div>
            {fErr.outcome && <div className="nl-ferr">{fErr.outcome}</div>}
            {out === "not_interested" && (
              <div className="cc-ct"><label>Reason</label>
                <DarkSelect value={form.reason} placeholder="Pick a reason" onChange={(v) => { clearErr("reason"); setForm((f) => ({ ...f, reason: v })); }} options={NOT_INTERESTED_REASONS.map((r) => ({ value: r.value, label: r.label }))} />
                {fErr.reason && <div className="nl-ferr">{fErr.reason}</div>}
              </div>
            )}
            {showCb && (
              <div className="cc-ct"><label>Callback (IST){out === "interested" ? " · optional" : ""}</label>
                <input className="cc-dt" type="datetime-local" min={toIstLocal(new Date())} value={form.callbackLocal} onChange={(e) => { clearErr("callback_at"); setForm((f) => ({ ...f, callbackLocal: e.target.value })); }} />
                {Number(lead.callback_count) > 0 && <span className="cc-mut">{str(lead.callback_count)} of 4 callbacks used</span>}
                {fErr.callback_at && <div className="nl-ferr">{fErr.callback_at}</div>}
              </div>
            )}
            <div className="cc-ct cc-grow"><label>Note</label>
              <textarea className="cc-rem nl-ta" maxLength={NOTE_MAX} value={form.note} placeholder="What did they say?" onChange={(e) => { clearErr("note"); setForm((f) => ({ ...f, note: e.target.value })); }} />
              {fErr.note && <div className="nl-ferr">{fErr.note}</div>}
            </div>
            <button type="submit" className="cc-log nl-save" disabled={busy || !out}>{busy ? "Saving…" : "Save"}</button>
          </form>
        </div>
      )}
    </div>
  );
}

export function MyCallbacks({ supabase }: { supabase: Client }) {
  const [rows, setRows] = useState<Json[] | null>(null);
  const [err, setErr] = useState<string | null>(null);
  const load = useCallback(async () => {
    setErr(null);
    const { data, error } = await supabase.rpc("calling_my_callbacks");
    if (error) { setErr(error.code === "42501" ? "Callbacks are only for callers." : error.message); setRows([]); return; }
    setRows(Array.isArray(data) ? (data as Json[]) : []);
  }, [supabase]);
  useEffect(() => { void load(); }, [load]);

  return (
    <div className="cc-page">
      <style>{NL_CSS}</style>
      {err && <div className="cc-err">{err}</div>}
      <div className="cc-bar"><span className="cc-mut">Callbacks you promised. Due ones come first in Next Lead. If one is missed for too long, it goes back to the team.</span>
        <button className="cc-calls-t" onClick={() => void load()}>Refresh</button></div>
      <div className="cc-list">
        {rows === null && <div className="cc-mid">Loading…</div>}
        {rows !== null && rows.length === 0 && <div className="cc-mid">No callbacks.</div>}
        {rows?.map((r) => (
          <div className="cc-card nl-cbrow" key={str(r.lead_id)}>
            <div>
              <div className="cc-cname">{str(r.name) || "—"} {r.due ? <span className="cc-badge nl-due">Due</span> : null}</div>
              <div className="cc-cmeta">
                <a className="cc-tel" href={`tel:${str(r.phone)}`}>{str(r.phone)}</a>
                <span>{str(r.stage) ? callingStageLabel(r.stage) : ""}</span>
                <span className="cc-mut">· {str(r.callback_count)} of 4</span>
              </div>
            </div>
            <div className="nl-cbt">
              <div>{formatIst(str(r.callback_at))}</div>
              {r.due ? <div className="cc-mut">goes back to the team at {formatIst(str(r.hand_back_at))}</div> : null}
            </div>
          </div>
        ))}
      </div>
    </div>
  );
}

const NL_CSS = `
.nl-info{background:rgba(34,211,238,.08);border:1px solid rgba(34,211,238,.28);color:#bff4fc;font-size:12.5px;padding:9px 13px;border-radius:10px}
.nl-empty{display:flex;flex-direction:column;align-items:center;gap:10px;padding:36px 0}
.nl-next{border:0;background:linear-gradient(90deg,#34e2b0,#22d3ee);color:#04101a;font-family:'Sora',system-ui,sans-serif;font-weight:700;font-size:16px;border-radius:14px;padding:14px 34px;cursor:pointer}
.nl-next:disabled{opacity:.6;cursor:default}
.nl-card{gap:14px}
.nl-head{display:flex;justify-content:space-between;gap:12px;flex-wrap:wrap}
.nl-lease{white-space:nowrap}
.nl-lv{background:rgba(130,150,255,.1);color:#c7d0ff}
.nl-lv0{background:rgba(255,186,90,.14);border-color:rgba(255,186,90,.35);color:#ffcf8e}
.nl-lv1,.nl-lv2{background:rgba(255,90,120,.12);border-color:rgba(255,90,120,.3);color:#ffb3c1}
.nl-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(200px,1fr));gap:10px;font-size:13px}
.nl-grid label,.nl-script label,.nl-notes label{display:block;font-family:'JetBrains Mono',monospace;font-size:9px;letter-spacing:1.2px;text-transform:uppercase;color:#7681b2;margin-bottom:3px}
.nl-script p{margin:0;font-size:13px;line-height:1.5;background:rgba(52,226,176,.06);border:1px solid rgba(52,226,176,.2);border-radius:10px;padding:10px 12px}
.nl-note{font-size:12.5px;margin-top:4px}
.nl-tel{text-decoration:none;display:inline-flex;align-items:center}
.nl-form{display:flex;flex-direction:column;gap:10px;border-top:1px solid rgba(130,150,255,.12);padding-top:12px}
.nl-ftitle{font-family:'Sora',system-ui,sans-serif;font-weight:600;font-size:13px}
.nl-outs{display:flex;flex-wrap:wrap;gap:6px}
.nl-outs button{border:1px solid rgba(130,150,255,.18);background:rgba(130,150,255,.06);color:#aeb8e0;border-radius:999px;padding:7px 13px;font-size:12.5px;cursor:pointer}
.nl-outs button.on{border-color:transparent;background:linear-gradient(90deg,#34e2b0,#22d3ee);color:#04101a;font-weight:600}
.nl-ta{min-height:64px;resize:vertical}
.nl-ferr{color:#ffb3c1;font-size:12px}
.nl-save{align-self:flex-start;min-width:120px}
.nl-save:disabled{opacity:.5;cursor:default}
.nl-cbrow{flex-direction:row;justify-content:space-between;align-items:center;flex-wrap:wrap}
.nl-cbt{text-align:right;font-size:13px}
.nl-due{background:rgba(255,186,90,.14);border-color:rgba(255,186,90,.35);color:#ffcf8e}
`;
