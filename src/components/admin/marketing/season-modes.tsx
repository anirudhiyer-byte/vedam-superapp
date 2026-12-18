"use client";

import { useEffect, useId, useRef, useState } from "react";
import type { createClient } from "@/lib/supabase/client";
import { buildCountsPayload, seasonError } from "@/lib/growth/season";
import { MODE_COST, STAGES, modeCost, parseModeSpend, parseModes, proofNote, sideWidths, type Mode, type SeasonModes as Data, type Stage } from "@/lib/growth/season-modes";
import { fmtInr } from "@/lib/growth/season-spend";
import { rpc } from "./shared";

/**
 * Season Dashboard → "Online vs Offline", drawn as a butterfly (Ranita Ma'am, 17 Dec 2026): one row each for Spend,
 * Leads, Paid and Enrolled; Online grows to the left, Offline to the right, and each bar is measured only against the
 * other side of the same row. Click a row to see the buckets inside each side.
 * Counts: growth_season_modes (0226, 0254) — admin only, checked in the database, the same students as the three cards.
 * Spend: growth_season_spend (0225, 0255), loaded once by the panel (the Total Spend card) and passed in here.
 * CPL / CPP (18 Dec 2026): under the Leads and Paid numbers of each side, that side's spend ÷ that side's count (no CPE).
 * Drawn inline (no chart package), like the donuts above it.
 */

type Props = {
  sb: ReturnType<typeof createClient>;
  from: string;
  to: string;
  campaignId: string;
  off: boolean; // the filters are not valid yet (the panel shows why)
  tick: number; // the panel's "Try again"
  spend: { raw: unknown; loading: boolean; err: string }; // the panel's growth_season_spend answer
  onRetry: () => void; // asks the panel again (spend and counts)
};

type RowKey = "spend" | Stage;
type Part = { key: string; label: string; hint?: string; value: number };
/** The cost line under a side's number: tag (CPL / CPP), its full name and the text per side ("₹1,234", "—" or "…"). */
type Cost = { tag: string; full: string; text: Record<Mode, string> };
type Row = { key: RowKey; label: string; online: number; offline: number; parts: Record<Mode, Part[]>; money: boolean; cost?: Cost };

const fmt = (n: number) => n.toLocaleString("en-IN");
const ROW_LABEL: Record<RowKey, string> = { spend: "Spend", leads: "Leads", paid: "Paid", enrolled: "Enrolled" };
const ONLINE_LIST = "Influencer (incl. Telegram) · Paid Ads · Vedantu · Other Products · Organic";
const OFFLINE_LIST = "School Connect · Education Fair · Consultant · Other Offline";

export function SeasonModes({ sb, from, to, campaignId, off, tick, spend, onRetry }: Props) {
  const [data, setData] = useState<Data | null>(null);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState("");
  const [retry, setRetry] = useState(0);
  const [open, setOpen] = useState<RowKey | null>("spend");
  const seq = useRef(0);
  const uid = useId();

  useEffect(() => {
    if (off) { setLoading(false); setErr(""); setData(null); return; }
    const id = ++seq.current;
    setLoading(true); setErr("");
    void rpc<unknown>(sb, "growth_season_modes", buildCountsPayload({ from, to, campaignId })).then((r) => {
      if (id !== seq.current) return; // an older answer arrived late
      setLoading(false);
      const parsed = r.error ? null : parseModes(r.data);
      if (!parsed) { setErr(seasonError(r.code)); setData(null); return; }
      setData(parsed);
    });
  }, [sb, from, to, campaignId, off, tick, retry]);

  if (off) return null;

  const ms = !spend.loading && !spend.err ? parseModeSpend(spend.raw) : null;
  const spendRow: Row | null = ms && {
    key: "spend", label: ROW_LABEL.spend, online: ms.online, offline: ms.offline, money: true,
    parts: {
      online: ms.parts.online.map((p) => ({ key: p.key, label: p.label, hint: p.hint, value: p.amount })),
      offline: ms.parts.offline.map((p) => ({ key: p.key, label: p.label, hint: p.hint, value: p.amount })),
    },
  };
  const spendMsg = spend.loading ? "Loading spend…" : spend.err || (!ms ? "Spend could not be loaded." : "");

  // CPL / CPP per side: "…" while the spend loads, "—" when it failed or the side's count is 0
  const costFor = (s: Stage, d: Data): Cost | undefined => {
    if (s !== "leads" && s !== "paid") return undefined;
    const c = ms ? modeCost(ms, d.totals, s) : null;
    const t = (m: Mode) => (spend.loading ? "…" : c ? fmtInr(c[m]) : "—");
    return { ...MODE_COST[s], text: { online: t("online"), offline: t("offline") } };
  };
  const countRows: Row[] = data ? STAGES.map((s) => ({
    key: s, label: ROW_LABEL[s], online: data.totals.online[s], offline: data.totals.offline[s], money: false, cost: costFor(s, data),
    parts: {
      online: data.buckets.filter((b) => b.mode === "online").map((b) => ({ key: b.key, label: b.label, hint: b.hint, value: b[s] })),
      offline: data.buckets.filter((b) => b.mode === "offline").map((b) => ({ key: b.key, label: b.label, hint: b.hint, value: b[s] })),
    },
  })) : [];
  const note = data ? proofNote(data.proof) : null;
  const toggle = (k: RowKey) => setOpen((o) => (o === k ? null : k));

  return (
    <section className="sm-card" aria-labelledby={`${uid}-t`} aria-busy={loading || spend.loading}>
      <div className="sm-head">
        <div>
          <h2 id={`${uid}-t`} className="sm-title">Online vs Offline</h2>
          <p className="sm-sub">Spend, leads, paid applications and enrolments, side by side. Same students as the cards above; same date range or campaign.</p>
        </div>
      </div>

      <div className="sm-sides" aria-hidden="true">
        <div className="sm-side sm-sl"><b><i className="sm-dot sm-online" />Online</b><small>{ONLINE_LIST}</small></div>
        <div />
        <div className="sm-side sm-sr"><b>Offline<i className="sm-dot sm-offline" /></b><small>{OFFLINE_LIST}</small></div>
      </div>

      <div className="sm-rows">
        {spendRow ? (
          <Butterfly row={spendRow} open={open === "spend"} onToggle={() => toggle("spend")} id={`${uid}-spend`} />
        ) : (
          <div className="sm-row sm-msg" role={spend.err ? "alert" : undefined}>
            <span className="sm-ml">{ROW_LABEL.spend}</span>
            <span>{spendMsg}</span>
            {!spend.loading && <button type="button" className="mk-btn" onClick={onRetry}>Try again</button>}
          </div>
        )}

        {err ? (
          <div className="mk-err sd-err" role="alert">
            <span>{err}</span>
            <button className="mk-btn" onClick={() => setRetry((t) => t + 1)}>Try again</button>
          </div>
        ) : loading && !data ? (
          <div className="sm-mid"><span className="sd-spin" style={{ width: 16, height: 16 }} aria-hidden="true" />Loading online vs offline…</div>
        ) : (
          <div className={loading ? "sm-dim" : undefined}>
            {countRows.map((r) => (
              <Butterfly key={r.key} row={r} open={open === r.key} onToggle={() => toggle(r.key)} id={`${uid}-${r.key}`} />
            ))}
          </div>
        )}
      </div>

      <div className="sm-note" role="note">
        <p>Click a row to see its buckets. Each bar is compared only with the other side of the same row.</p>
        <p>Online spend = Paid Ads + Influencer Marketing (with Telegram) + Vedantu. Offline spend = Consultant + School Connect + Education Fair; the last two are filled by hand in School Connect → Spend and show ₹0 until someone fills them.</p>
        <p>CPL = that side&apos;s spend ÷ its leads; CPP = that side&apos;s spend ÷ its paid applications. Offline CPL / CPP look too low while School Connect / Education Fair spend is not filled in. &quot;—&quot; = no students on that side.</p>
        <p>Offline students = the source (UTM) is School Connect, Education Fair, Consultant or the offline brochure, or they paid with a BDM coupon / through Elevate. Everything else is Online.{note && <> {note}</>}</p>
      </div>
      <style>{SM_CSS}</style>
    </section>
  );
}

function Butterfly({ row, open, onToggle, id }: { row: Row; open: boolean; onToggle: () => void; id: string }) {
  const f = row.money ? fmtInr : fmt;
  const w = sideWidths(row.online, row.offline);
  const c = row.cost;
  const cost = (m: Mode) => (c ? `, ${c.full} ${c.text[m]}` : "");
  const label = `${row.label}: Online ${f(row.online)}${cost("online")}, Offline ${f(row.offline)}${cost("offline")}. ${open ? "Hide" : "Show"} buckets`;
  return (
    <div className="sm-row">
      <button type="button" className="sm-bf" aria-expanded={open} aria-controls={`${id}-p`} aria-label={label} onClick={onToggle}>
        <span className="sm-vl">{f(row.online)}{c && <small className="sm-cpx" title={`${c.full} = Online spend ÷ Online ${row.label.toLowerCase()}`}><b>{c.tag}</b>{c.text.online}</small>}</span>
        <span className="sm-trk sm-tl"><span className="sm-bar sm-online" style={{ width: `${w?.online ?? 0}%` }} /></span>
        <span className="sm-mid-l"><b>{row.label}</b><small>{open ? "Hide buckets ▴" : "Show buckets ▾"}</small></span>
        <span className="sm-trk sm-tr"><span className="sm-bar sm-offline" style={{ width: `${w?.offline ?? 0}%` }} /></span>
        <span className="sm-vr">{f(row.offline)}{c && <small className="sm-cpx" title={`${c.full} = Offline spend ÷ Offline ${row.label.toLowerCase()}`}><b>{c.tag}</b>{c.text.offline}</small>}</span>
      </button>
      {open && (
        <div className="sm-parts" id={`${id}-p`}>
          {(["online", "offline"] as const).map((m) => (
            <ul key={m} className={`sm-pl sm-p-${m}`} aria-label={`${row.label}, ${m === "online" ? "Online" : "Offline"} buckets`}>
              {row.parts[m].map((p) => (
                <li key={p.key} className={p.value === 0 ? "sm-zero" : undefined}>
                  <span>{p.label}{p.hint && <small>{p.hint}</small>}</span>
                  <b>{f(p.value)}</b>
                </li>
              ))}
            </ul>
          ))}
        </div>
      )}
    </div>
  );
}

const SM_CSS = `
.sm-card{display:flex;flex-direction:column;gap:16px;background:var(--panel);backdrop-filter:blur(12px);-webkit-backdrop-filter:blur(12px);border:1px solid var(--line);border-radius:16px;padding:16px;min-width:0}
.sm-head{display:flex;flex-wrap:wrap;align-items:flex-start;justify-content:space-between;gap:8px 16px}
.sm-title{margin:0;font-family:var(--mk-head);font-weight:700;font-size:18px;line-height:1.3;letter-spacing:-.01em;color:var(--ink)}
.sm-sub{margin:4px 0 0;font-size:12.5px;line-height:1.5;color:var(--mut)}
.sm-dot{display:inline-block;width:10px;height:10px;border-radius:3px;flex-shrink:0}
.sm-online{background:#60a5fa}
.sm-offline{background:#fb923c}
.sm-sides{display:grid;grid-template-columns:minmax(0,1fr) 96px minmax(0,1fr);gap:12px}
.sm-side{display:flex;flex-direction:column;gap:3px;min-width:0}
.sm-side b{display:inline-flex;align-items:center;gap:6px;font-size:12px;font-weight:700;letter-spacing:.12em;text-transform:uppercase;color:var(--ink)}
.sm-side small{font-size:11.5px;line-height:1.45;color:var(--mut2)}
.sm-sr{align-items:flex-end;text-align:right}
.sm-rows{display:flex;flex-direction:column;gap:6px}
.sm-row{border-bottom:1px solid var(--line);padding-bottom:6px}
.sm-row:last-child{border-bottom:0}
.sm-bf{display:grid;grid-template-columns:auto minmax(0,1fr) 96px minmax(0,1fr) auto;align-items:center;gap:12px;width:100%;padding:10px 4px;background:none;border:0;border-radius:10px;color:var(--ink);font:inherit;text-align:left;cursor:pointer}
.sm-bf:hover{background:rgba(130,150,255,.06)}
.sm-bf:focus-visible{outline:2px solid #b9a7ff;outline-offset:2px}
.sm-vl,.sm-vr{font-size:15px;font-weight:800;font-variant-numeric:tabular-nums;white-space:nowrap;min-width:64px}
.sm-vl{color:#60a5fa;text-align:right}
.sm-vr{color:#fb923c}
.sm-cpx{display:flex;align-items:baseline;gap:5px;margin-top:2px;font-size:12px;font-weight:700;color:var(--ink);font-variant-numeric:tabular-nums}
.sm-vl .sm-cpx{justify-content:flex-end}
.sm-cpx b{font-size:9.5px;font-weight:700;letter-spacing:.12em;color:var(--mut)}
.sm-trk{display:flex;height:24px;min-width:0}
.sm-tl{justify-content:flex-end}
.sm-bar{display:block;height:100%;min-width:0;transition:width .25s cubic-bezier(.4,0,.2,1)}
.sm-tl .sm-bar{border-radius:8px 2px 2px 8px}
.sm-tr .sm-bar{border-radius:2px 8px 8px 2px}
.sm-mid-l{display:flex;flex-direction:column;align-items:center;gap:2px;text-align:center}
.sm-mid-l b{font-size:13px;font-weight:700}
.sm-mid-l small{font-size:10.5px;color:var(--mut2);white-space:nowrap}
.sm-parts{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:8px 24px;padding:4px 4px 8px}
.sm-pl{list-style:none;margin:0;padding:10px 12px;border-radius:10px;background:rgba(130,150,255,.05);display:flex;flex-direction:column;gap:6px}
.sm-pl li{display:flex;justify-content:space-between;align-items:baseline;gap:12px;font-size:13px}
.sm-pl li span{min-width:0}
.sm-pl li small{display:block;font-size:11px;color:var(--mut2);line-height:1.4}
.sm-pl li b{font-variant-numeric:tabular-nums;white-space:nowrap}
.sm-p-online li b{color:#60a5fa}
.sm-p-offline li b{color:#fb923c}
.sm-zero,.sm-zero b{color:var(--mut2) !important}
.sm-msg{display:flex;flex-wrap:wrap;align-items:center;gap:8px 12px;padding:12px 4px;font-size:13px;color:var(--mut)}
.sm-ml{font-size:13px;font-weight:700;color:var(--ink)}
.sm-mid{display:flex;align-items:center;justify-content:center;gap:10px;min-height:120px;font-size:13px;color:var(--mut);text-align:center}
.sm-dim{opacity:.55;transition:opacity .15s}
.sm-note{display:flex;flex-direction:column;gap:4px;font-size:11.5px;line-height:1.5;color:var(--mut2)}
.sm-note p{margin:0}
@media (min-width:768px){.sm-card{padding:24px}.sm-sides,.sm-bf{column-gap:16px}.sm-vl,.sm-vr{font-size:17px;min-width:96px}}
@media (max-width:560px){
  .sm-sides{grid-template-columns:minmax(0,1fr) minmax(0,1fr)}
  .sm-sides>div:nth-child(2){display:none}
  .sm-bf{grid-template-columns:minmax(0,1fr) minmax(0,1fr);grid-template-areas:"m m" "vl vr" "tl tr";gap:4px 8px}
  .sm-mid-l{grid-area:m;flex-direction:row;justify-content:center;gap:8px}
  .sm-vl{grid-area:vl;min-width:0}.sm-vr{grid-area:vr;min-width:0;text-align:right}
  .sm-vr .sm-cpx{justify-content:flex-end}
  .sm-tl{grid-area:tl}.sm-tr{grid-area:tr}
  .sm-trk{height:18px}
  .sm-parts{grid-template-columns:minmax(0,1fr);gap:8px}
  .sm-pl{padding:8px 10px}
}
`;
