"use client";

import { useEffect, useMemo, useState } from "react";
import {
  MAX_ALIASES, fmtDate, fmtInt, lastDays, unmatchedTotals,
  type Campaign, type Channel, type RowAlias, type Unmatched,
} from "@/lib/growth/marketing";
import { Err, rpc, type Client } from "./shared";

/**
 * "Unmatched leads" warning above the Ads / Influencer listing (migration 0216).
 * Lists first-touch UTM keys that look like this channel's traffic (Ads: paid / google / meta …; Influencers:
 * influencer / creator / youtube …), have leads in the chosen dates, and match no row or extra UTM key on any
 * Growth page. A suggested row (same campaign part) can be linked in one click: the key becomes that row's extra
 * UTM key and its leads count for the row from then on. The database decides everything (growth_unmatched_utms,
 * growth_row_aliases_save, both admin-only).
 */

type Range = "30" | "90" | "all" | `c:${string}`;

const UM_CSS = `
.um{border:1px solid rgba(255,190,90,.42);background:rgba(255,190,90,.08);border-radius:14px;padding:12px 16px;display:flex;flex-direction:column;gap:10px}
.um-ok{border-color:var(--line);background:transparent}
.um-head{display:flex;flex-wrap:wrap;align-items:center;gap:10px}
.um-title{font-size:14px;font-weight:600;color:#ffd59a}
.um-ok .um-title{color:var(--mut);font-weight:500}
.um-sub{font-size:12.5px;color:var(--mut)}
.um-list{display:flex;flex-direction:column;gap:8px}
.um-row{display:grid;grid-template-columns:minmax(0,1.6fr) auto auto auto minmax(0,1.4fr);gap:6px 16px;align-items:center;padding:8px 10px;border-radius:10px;background:rgba(0,0,0,.14)}
.um-key{font-family:var(--mk-code);font-size:12.5px;word-break:break-all}
.um-n{font-size:12.5px;color:var(--mk-soft);white-space:nowrap;text-align:right}
.um-n b{color:var(--ink);font-weight:600}
.um-act{display:flex;flex-wrap:wrap;gap:6px;justify-content:flex-end}
.um-act .mk-btn{font-size:12px;padding:4px 10px}
@media (max-width:760px){.um-row{grid-template-columns:1fr 1fr 1fr}.um-key,.um-act{grid-column:1 / -1}.um-act{justify-content:flex-start}}
`;

export function UnmatchedBox({ sb, channel, campaigns, tick, onLinked, onAliases }: {
  sb: Client; channel: Channel; campaigns: Campaign[]; tick: number;
  onLinked: () => void; onAliases: (list: RowAlias[]) => void;
}) {
  const [range, setRange] = useState<Range>("30");
  const [data, setData] = useState<Unmatched | null>(null);
  const [err, setErr] = useState("");
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState("");
  const [ok, setOk] = useState("");
  const [own, setOwn] = useState(0);

  const bounds = useMemo((): { from?: string; to?: string } => {
    if (range === "all") return {};
    if (range === "30" || range === "90") return lastDays(Number(range));
    const c = campaigns.find((x) => `c:${x.id}` === range);
    return { ...(c?.campaign_start ? { from: c.campaign_start } : {}), ...(c?.campaign_end ? { to: c.campaign_end } : {}) };
  }, [range, campaigns]);

  useEffect(() => {
    let on = true;
    void rpc<Unmatched>(sb, "growth_unmatched_utms", { channel, ...bounds }).then((r) => {
      if (!on) return;
      if (r.error || !r.data) { setErr(r.error ?? "Could not load."); return; }
      setErr(""); setData(r.data); onAliases(r.data.aliases ?? []);
    });
    return () => { on = false; };
    // onAliases is a setter from the parent; tick / own reload after any change
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sb, channel, bounds, tick, own]);

  async function link(key: string, rowId: string, label: string) {
    const cur = (data?.aliases ?? []).filter((a) => a.row_id === rowId).map((a) => a.alias_key);
    if (cur.length >= MAX_ALIASES) { setErr(`${label} already has ${MAX_ALIASES} extra UTM keys. Open Edit to change them.`); return; }
    if (!window.confirm(`Count the leads of "${key}" for "${label}"?\n\nThis adds it as an extra UTM key of that row. You can remove it later under Edit.`)) return;
    setBusy(`${key}|${rowId}`); setErr(""); setOk("");
    const r = await rpc<{ aliases: string[] }>(sb, "growth_row_aliases_save", { channel, row_id: rowId, keys: [...cur, key] });
    setBusy("");
    if (r.error) { setErr(r.error); return; }
    setOk(`"${key}" now counts for ${label}.`);
    setOwn((t) => t + 1); onLinked();
  }

  const keys = data?.keys ?? [];
  const t = unmatchedTotals(keys);
  const what = channel === "ads" ? "paid ads" : "influencer posts";

  return (
    <div className={`um ${keys.length ? "" : "um-ok"}`} role={keys.length ? "alert" : undefined}>
      <style>{UM_CSS}</style>
      <div className="um-head">
        <span className="um-title">
          {data === null && !err ? "Checking for unmatched leads…"
            : keys.length ? `⚠ ${fmtInt(t.leads)} lead${t.leads === 1 ? "" : "s"} (${fmtInt(t.payments)} paid) came from ${fmtInt(t.keys)} UTM${t.keys === 1 ? "" : "s"} that look like ${what} but match no row`
            : `✓ Every lead that looks like ${what} matches a row`}
        </span>
        <span style={{ flex: 1 }} />
        <select className="mk-sel" value={range} onChange={(e) => setRange(e.target.value as Range)} aria-label="Unmatched leads dates">
          <option value="30">Last 30 days</option>
          <option value="90">Last 90 days</option>
          {campaigns.filter((c) => c.campaign_start || c.campaign_end).map((c) => <option key={c.id} value={`c:${c.id}`}>{c.name}</option>)}
          <option value="all">All time</option>
        </select>
        {keys.length > 0 && <button className="mk-btn" onClick={() => setOpen(!open)} aria-expanded={open}>{open ? "Hide" : "Show"}</button>}
      </div>
      {keys.length > 0 && !open && (
        <span className="um-sub">These leads are in the database but no listing row counts them, so the rows look weaker than they are. Usually the live ad&apos;s link differs from the row&apos;s UTM link (for example a missing utm_source). Check them before pausing a campaign.</span>
      )}
      <Err msg={err} onClose={() => setErr("")} />
      {ok && <div className="mk-ok" onClick={() => setOk("")}>{ok}</div>}
      {open && keys.length > 0 && (
        <div className="um-list">
          {keys.map((k) => (
            <div className="um-row" key={k.key}>
              <span className="um-key" title="First-touch UTM key of the leads (source/medium/campaign)">{k.key}</span>
              <span className="um-n"><b>{fmtInt(k.leads)}</b> leads</span>
              <span className="um-n"><b>{fmtInt(k.payments)}</b> paid</span>
              <span className="um-n" title="First and last lead in the chosen dates">{fmtDate(k.first_date)} – {fmtDate(k.last_date)}</span>
              <span className="um-act">
                {k.suggest.length === 0 && <span className="um-sub">No row with this campaign name. Add a row, or add the key under Edit of the right row.</span>}
                {k.suggest.map((s) => (
                  <button key={s.row_id} className="mk-btn" disabled={!!busy} onClick={() => link(k.key, s.row_id, s.label)}
                    title={`Add "${k.key}" as an extra UTM key of ${s.label}`}>
                    {busy === `${k.key}|${s.row_id}` ? "Linking…" : `Link to ${s.label}${s.campaign ? ` (${s.campaign})` : ""}`}
                  </button>
                ))}
              </span>
            </div>
          ))}
          <span className="um-sub">Linking only changes how leads are counted on the Growth pages. The lead&apos;s own UTM stays as it is. Also fix the link in the ad itself so new leads arrive on the row&apos;s UTM.</span>
        </div>
      )}
    </div>
  );
}
