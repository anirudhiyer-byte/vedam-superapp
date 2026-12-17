"use client";

import { useCallback, useEffect, useId, useRef, useState } from "react";
import { fmtInr } from "@/lib/growth/season-spend";
import { OFFLINE_CHANNELS, channelLabel, checkSpendForm, fmtPeriod, parseSpendList, MAX_NOTE, type FieldErrors, type SpendList } from "@/lib/growth/offline-spend";
import { Icon } from "../consultants/icons";
import { call, type Client } from "./api";

/**
 * Growth → School Connect → Spend (migration 0255; Ranita Ma'am, 17 Dec 2026). What School Connect and Education Fairs
 * cost is filled in here by hand, for any period (one day, a few days of a fair, a month). It adds to Offline spend on
 * the Season Dashboard; a period that runs past the dashboard's window counts only its days inside it.
 * Every read and write goes through growth_offline_spend_* (admin or Growth role, checked in the database); the
 * browser has no access to the table. Delete is soft and stays in the audit log.
 */

type Form = { channel: string; range: boolean; from: string; to: string; amount: string; note: string };
const EMPTY: Form = { channel: "school_connect", range: false, from: "", to: "", amount: "", note: "" };

export function SchoolConnectSpend({ sb }: { sb: Client }) {
  const [list, setList] = useState<SpendList | null>(null);
  const [loading, setLoading] = useState(true);
  const [loadErr, setLoadErr] = useState("");
  const [tick, setTick] = useState(0);
  const [form, setForm] = useState<Form>(EMPTY);
  const [fe, setFe] = useState<FieldErrors>({});
  const [saving, setSaving] = useState(false);
  const [busyId, setBusyId] = useState("");
  const [err, setErr] = useState("");
  const [ok, setOk] = useState("");
  const seq = useRef(0);
  const uid = useId();

  useEffect(() => {
    const id = ++seq.current;
    setLoading(true);
    void call<unknown>(sb, "growth_offline_spend_list", {}).then((r) => {
      if (id !== seq.current) return;
      setLoading(false);
      if (r.error) { setLoadErr(r.error); return; }
      const v = parseSpendList(r.data);
      if (!v) { setLoadErr("Something went wrong. Please try again."); return; }
      setLoadErr(""); setList(v);
    });
  }, [sb, tick]);
  useEffect(() => { if (!ok) return; const t = setTimeout(() => setOk(""), 4000); return () => clearTimeout(t); }, [ok]);

  const set = useCallback(<K extends keyof Form>(k: K, v: Form[K]) => {
    setForm((f) => ({ ...f, [k]: v }));
    setFe((e) => { const n = { ...e }; delete n[k === "range" ? "to" : (k as keyof FieldErrors)]; return n; });
  }, []);

  async function save(e: React.FormEvent) {
    e.preventDefault();
    if (saving) return;
    setErr(""); setOk("");
    const c = checkSpendForm(form);
    if (!c.ok) { setFe(c.errors); return; }
    setFe({}); setSaving(true);
    const r = await call<{ id: string }>(sb, "growth_offline_spend_save", c.payload);
    setSaving(false);
    if (r.error) { setErr(r.error); return; }
    setForm((f) => ({ ...EMPTY, channel: f.channel, range: f.range }));
    setOk(`Saved: ${channelLabel(c.payload.channel)}, ${fmtPeriod(c.payload.date_from, c.payload.date_to)}, ${fmtInr(c.payload.amount)}.`);
    setTick((t) => t + 1);
  }

  async function remove(id: string) {
    if (busyId) return;
    setErr(""); setOk(""); setBusyId(id);
    const r = await call<{ deleted: number }>(sb, "growth_offline_spend_delete", { id });
    setBusyId("");
    if (r.error) { setErr(r.error); return; }
    setOk("Entry deleted.");
    setTick((t) => t + 1);
  }

  const fid = (k: string) => `${uid}-${k}`;
  const errOf = (k: keyof FieldErrors) => fe[k] && <span className="vosp-fe" id={fid(`${k}-e`)}>{fe[k]}</span>;
  const aria = (k: keyof FieldErrors) => ({ "aria-invalid": !!fe[k] || undefined, "aria-describedby": fe[k] ? fid(`${k}-e`) : undefined });

  return (
    <div className="vcn-page vosp">
      <div className="vcn-head">
        <div>
          <h1 className="vcn-h1">Offline spend</h1>
          <p className="vcn-sub">Add what School Connect and Education Fairs cost. It adds to Offline spend on the Season Dashboard. Any period: one day, a few days of a fair, or a whole month.</p>
        </div>
      </div>

      {err && <div className="vcn-banner err" role="alert"><Icon n="alert" /><div>{err}</div><button type="button" className="vcn-x" onClick={() => setErr("")} aria-label="Dismiss"><Icon n="x" size="s" /></button></div>}
      {ok && <div className="vcn-banner ok" role="status"><Icon n="check" /><div>{ok}</div><button type="button" className="vcn-x" onClick={() => setOk("")} aria-label="Dismiss"><Icon n="x" size="s" /></button></div>}

      <div className="vosp-grid">
        <form className="vcn-card vosp-form" onSubmit={save} noValidate aria-labelledby={fid("fh")}>
          <h2 className="vosp-h2" id={fid("fh")}>Add spend</h2>

          <label className="vosp-f">
            <span>Channel</span>
            <select className="vosp-in" value={form.channel} onChange={(e) => set("channel", e.target.value)} {...aria("channel")}>
              {OFFLINE_CHANNELS.map((c) => <option key={c.key} value={c.key}>{c.label}</option>)}
            </select>
            {errOf("channel")}
          </label>

          <div className="vosp-f" role="group" aria-labelledby={fid("per")}>
            <span id={fid("per")}>Period</span>
            <div className="vosp-seg">
              <button type="button" aria-pressed={!form.range} onClick={() => set("range", false)}>One day</button>
              <button type="button" aria-pressed={form.range} onClick={() => set("range", true)}>Date range</button>
            </div>
          </div>

          <div className={form.range ? "vosp-two" : undefined}>
            <label className="vosp-f">
              <span>{form.range ? "From" : "Date"}</span>
              <input className="vosp-in" type="date" min="2000-01-01" max="2100-12-31" value={form.from} onChange={(e) => set("from", e.target.value)} {...aria("from")} />
              {errOf("from")}
            </label>
            {form.range && (
              <label className="vosp-f">
                <span>To</span>
                <input className="vosp-in" type="date" min={form.from || "2000-01-01"} max="2100-12-31" value={form.to} onChange={(e) => set("to", e.target.value)} {...aria("to")} />
                {errOf("to")}
              </label>
            )}
          </div>

          <label className="vosp-f">
            <span>Amount (₹)</span>
            <input className="vosp-in" inputMode="decimal" autoComplete="off" placeholder="e.g. 30000" value={form.amount} onChange={(e) => set("amount", e.target.value)} {...aria("amount")} />
            {errOf("amount")}
          </label>

          <label className="vosp-f">
            <span>Note (optional)</span>
            <input className="vosp-in" maxLength={MAX_NOTE} autoComplete="off" placeholder="e.g. Prayagraj fair stall" value={form.note} onChange={(e) => set("note", e.target.value)} {...aria("note")} />
            {errOf("note")}
          </label>

          <button type="submit" className="vcn-tb pri vosp-save" disabled={saving}>
            {saving ? <><Icon n="loader" spin size="xs" /> Saving…</> : "Save spend"}
          </button>
          <p className="vosp-rule">For a date range, the Season Dashboard counts only the days inside its window: ₹30,000 over 10–12 Dec counts ₹10,000 a day, so a 11–22 Dec window shows ₹20,000.</p>
        </form>

        <div className="vcn-card vosp-list">
          <div className="vosp-lh">
            <h2 className="vosp-h2">Entries</h2>
            {list && <span className="vosp-tot">Total <b>{fmtInr(list.totals.all)}</b></span>}
          </div>
          {loadErr ? (
            <div className="vcn-empty" role="alert"><b>Couldn&apos;t load the entries.</b><span>{loadErr}</span>
              <button type="button" className="vcn-tb" onClick={() => setTick((t) => t + 1)}>Try again</button></div>
          ) : loading && !list ? (
            <div className="vosp-mid"><Icon n="loader" spin size="xs" /> Loading entries…</div>
          ) : !list || list.rows.length === 0 ? (
            <div className="vosp-mid">No spend added yet. School Connect and Education Fair show ₹0 on the Season Dashboard until you add it.</div>
          ) : (
            <div className="vcn-scroll" aria-busy={loading}>
              <table className="vosp-t">
                <thead><tr><th scope="col">Period</th><th scope="col">Channel</th><th scope="col" className="vosp-num">Amount</th><th scope="col">Note</th><th scope="col"><span className="vcn-sr">Action</span></th></tr></thead>
                <tbody>
                  {list.rows.map((r) => (
                    <tr key={r.id}>
                      <td className="vosp-nw">{fmtPeriod(r.from, r.to)}</td>
                      <td className="vosp-nw">{channelLabel(r.channel)}</td>
                      <td className="vosp-num">{fmtInr(r.amount)}</td>
                      <td className="vosp-note">{r.note ?? "—"}</td>
                      <td className="vosp-act">
                        <button type="button" className="vcn-lnk" disabled={!!busyId} onClick={() => remove(r.id)}
                          aria-label={`Delete ${channelLabel(r.channel)}, ${fmtPeriod(r.from, r.to)}, ${fmtInr(r.amount)}`}>
                          {busyId === r.id ? "Deleting…" : "Delete"}
                        </button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="vosp-foot">Only admins and the Growth team can add or delete. A deleted entry stays in the audit log.</p>
        </div>
      </div>
      <style>{VOSP_CSS}</style>
    </div>
  );
}

const VOSP_CSS = `
.vosp .vosp-grid{display:grid;grid-template-columns:minmax(0,1fr);gap:16px;align-items:start}
@media (min-width:1024px){.vosp .vosp-grid{grid-template-columns:minmax(300px,380px) minmax(0,1fr)}}
.vosp .vosp-form,.vosp .vosp-list{padding:20px;display:flex;flex-direction:column;gap:14px;overflow:visible}
.vosp .vosp-h2{margin:0;font-size:16px;line-height:24px;font-weight:700;color:var(--fg)}
.vosp .vosp-f{display:flex;flex-direction:column;gap:6px;min-width:0}
.vosp .vosp-f>span:first-child{font-size:12px;font-weight:600;color:var(--fg70)}
.vosp .vosp-in{height:40px;padding:0 12px;border-radius:8px;border:1px solid var(--bd);background:var(--inp);color:var(--fg);font:400 14px/20px var(--ui);outline:none;color-scheme:dark;width:100%;box-sizing:border-box}
.vosp .vosp-in:focus{box-shadow:0 0 0 2px #8a18ff80}
.vosp .vosp-in[aria-invalid="true"]{border-color:#e80074aa}
.vosp select.vosp-in option{background:#14122b;color:#fff}
.vosp .vosp-fe{font-size:12px;color:#ff6fae}
.vosp .vosp-seg{display:flex;gap:4px;padding:4px;border-radius:10px;border:1px solid var(--bd);background:var(--inp)}
.vosp .vosp-seg button{flex:1;min-height:34px;border:0;border-radius:7px;background:transparent;color:var(--fg60);font:500 14px/20px var(--ui);cursor:pointer}
.vosp .vosp-seg button[aria-pressed="true"]{background:var(--a);color:#fff;font-weight:600}
.vosp .vosp-seg button:focus-visible,.vosp .vcn-lnk:focus-visible,.vosp .vosp-save:focus-visible{outline:2px solid #b9a7ff;outline-offset:2px}
.vosp .vosp-two{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:10px}
.vosp .vosp-save{justify-content:center;min-height:40px}
.vosp .vosp-rule,.vosp .vosp-foot{margin:0;font-size:12px;line-height:1.5;color:var(--fg60)}
.vosp .vosp-lh{display:flex;align-items:baseline;justify-content:space-between;gap:12px;flex-wrap:wrap}
.vosp .vosp-tot{font-size:13px;color:var(--fg70)}
.vosp .vosp-tot b{font-size:16px;color:var(--fg);font-variant-numeric:tabular-nums}
.vosp .vosp-mid{display:flex;align-items:center;justify-content:center;gap:8px;min-height:120px;font-size:13px;color:var(--fg60);text-align:center;padding:0 12px}
.vosp .vosp-t{width:100%;border-collapse:collapse;font-size:14px;color:var(--fg)}
.vosp .vosp-t th{text-align:left;font-size:11px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:var(--fg70);padding:10px 12px;border-bottom:1px solid var(--bd);white-space:nowrap}
.vosp .vosp-t td{padding:10px 12px;border-bottom:1px solid var(--bd);vertical-align:top}
.vosp .vosp-t tbody tr:last-child td{border-bottom:0}
.vosp .vosp-num{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}
.vosp .vosp-nw{white-space:nowrap}
.vosp .vosp-note{min-width:160px;color:var(--fg70);overflow-wrap:anywhere}
.vosp .vosp-act{text-align:right;white-space:nowrap}
@media (max-width:480px){.vosp .vosp-form,.vosp .vosp-list{padding:16px}.vosp .vosp-two{grid-template-columns:minmax(0,1fr)}}
/* A narrow Entries card (sidebar open at 1280px, tablets, phones): each entry becomes a small block instead of a table
   row, so nothing scrolls sideways and Delete is never cut. vcn-scroll is already an inline-size container. */
@container (max-width:600px){
  .vosp .vosp-t thead{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap}
  .vosp .vosp-t,.vosp .vosp-t tbody{display:block}
  .vosp .vosp-t tr{display:grid;grid-template-columns:minmax(0,1fr) auto;grid-template-areas:"per amt" "ch act" "note note";gap:4px 12px;padding:12px 0;border-bottom:1px solid var(--bd)}
  .vosp .vosp-t tbody tr:last-child{border-bottom:0}
  .vosp .vosp-t td{display:block;padding:0;border:0;min-width:0}
  .vosp .vosp-t td:nth-child(1){grid-area:per;font-weight:600;white-space:normal}
  .vosp .vosp-t td:nth-child(2){grid-area:ch;color:var(--fg70)}
  .vosp .vosp-t td:nth-child(3){grid-area:amt;font-weight:700}
  .vosp .vosp-t td:nth-child(4){grid-area:note;min-width:0;font-size:13px}
  .vosp .vosp-t td:nth-child(5){grid-area:act}
}
`;
