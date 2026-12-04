"use client";

import { useEffect, useRef, useState } from "react";
import type { createClient } from "@/lib/supabase/client";
import { buildCountsPayload, seasonError } from "@/lib/growth/season";
import { barKeyFor, buildPaidBars, fmtShare, paidArcs, sourceNote, type PaidBar, type PaidResult } from "@/lib/growth/season-paid";
import { rpc } from "./shared";

/**
 * Season Dashboard → "Paid by application source": a donut and a list, one slice/row per leads-donut slice (same
 * sources, labels, colours and order as "Leads by campaign source"), showing paid applications and each source's share
 * of the Paid card. Sources with 0 paid stay in the list but get no slice.
 * No paid ÷ leads rate: the donut uses the lead's source, the Paid list the application's (see season-paid.ts).
 * Data: growth_season_source_paid (migration 0199) — admin only, checked in the database. All bars together = the
 * Paid Applications card; clicking a source opens the Paid Applications list filtered to it.
 * Hover is shared with the donut (the panel holds it). Drawn inline (no chart package), like the donut.
 */

type Props = {
  sb: ReturnType<typeof createClient>;
  from: string;
  to: string;
  campaignId: string;
  off: boolean; // the filters are not valid yet (the panel shows why)
  tick: number; // the panel's "Try again"
  hover: string | null;
  onHover: (key: string | null) => void;
  onPick: (source: string, label: string) => void;
};

const fmt = (n: number) => n.toLocaleString("en-IN");

export function SeasonPaid({ sb, from, to, campaignId, off, tick, hover, onHover, onPick }: Props) {
  const [data, setData] = useState<PaidResult | null>(null);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState("");
  const [retry, setRetry] = useState(0);
  const seq = useRef(0);

  useEffect(() => {
    if (off) { setLoading(false); setErr(""); setData(null); return; }
    const id = ++seq.current;
    setLoading(true); setErr("");
    void rpc<PaidResult>(sb, "growth_season_source_paid", buildCountsPayload({ from, to, campaignId })).then((r) => {
      if (id !== seq.current) return; // an older answer arrived late
      setLoading(false);
      if (r.error || !r.data) { setErr(seasonError(r.code)); setData(null); return; }
      setData(r.data);
    });
  }, [sb, from, to, campaignId, off, tick, retry]);

  if (off) return null;

  const bars = data ? buildPaidBars(data) : [];
  const max = bars.reduce((a, b) => Math.max(a, b.paid), 0);
  const on = barKeyFor(hover, bars);
  const note = data ? sourceNote(data) : null;

  return (
    <section className="sp-card" aria-labelledby="sp-title" aria-busy={loading}>
      <div className="sp-head">
        <div>
          <h2 id="sp-title" className="sp-title">Paid by application source</h2>
          <p className="sp-sub">Paid Applications split by the list&apos;s campaign_source, in the leads donut&apos;s colours. Share = part of the Paid Applications card. Click a source to see its paid list.</p>
        </div>
        {data && !loading && <span className="sp-pill">{fmt(data.total_paid)} paid</span>}
      </div>

      {err ? (
        <div className="mk-err sd-err" role="alert">
          <span>{err}</span>
          <button className="mk-btn" onClick={() => setRetry((t) => t + 1)}>Try again</button>
        </div>
      ) : loading && !data ? (
        <div className="sp-mid"><span className="sd-spin" style={{ width: 16, height: 16 }} aria-hidden="true" />Loading paid by source…</div>
      ) : !data || bars.length === 0 ? (
        <div className="sp-mid">No leads or paid applications in this window.</div>
      ) : (
        <>
          <div className={`sp-body${loading ? " sp-dim" : ""}`}>
            <Donut bars={bars} total={data.total_paid} on={on} onHover={onHover} onPick={onPick} />
            <ol className="sp-list" aria-label="Paid applications per campaign source, in the leads donut's order">
              {bars.map((b) => (
                <li key={b.key}>
                  <Bar b={b} max={max} on={on} onHover={onHover} onPick={onPick} />
                </li>
              ))}
            </ol>
          </div>
          {note && <p className="sp-note" role="note">{note}</p>}
        </>
      )}
      <style>{SP_CSS}</style>
    </section>
  );
}

// Drawn the same way as the leads donut (season-sources.tsx): one circle per slice, same size, gap and hover.
function Donut({ bars, total, on, onHover, onPick }: {
  bars: PaidBar[]; total: number; on: string | null; onHover: Props["onHover"]; onPick: Props["onPick"];
}) {
  const r = 70;
  const c = 2 * Math.PI * r;
  const arcs = paidArcs(bars);
  const gap = arcs.length > 1 ? 2 : 0;
  let off = 0;
  const h = bars.find((b) => b.key === on);
  return (
    <svg className="sp-donut" viewBox="0 0 180 180" role="img" aria-label={`Paid applications ${fmt(total)}, split by campaign source`}>
      <circle r={r} cx="90" cy="90" fill="none" stroke="rgba(130,150,255,.08)" strokeWidth="24" />
      {arcs.map((a) => {
        const len = a.part * c;
        const b = bars.find((x) => x.key === a.key) as PaidBar;
        const el = (
          <circle
            key={a.key}
            className={`sp-seg${a.clickable ? " sp-click" : ""}${on && on !== a.key ? " sp-sfade" : ""}`}
            r={r} cx="90" cy="90" fill="none" stroke={a.color} strokeWidth={on === a.key ? 28 : 24}
            strokeDasharray={`${Math.max(0, len - gap)} ${c}`} strokeDashoffset={-off} transform="rotate(-90 90 90)"
            onMouseEnter={() => onHover(a.key)} onMouseLeave={() => onHover(null)}
            onClick={a.clickable && b.source !== null ? () => onPick(b.source as string, b.label) : undefined}
          >
            <title>{`${b.label}: ${fmt(b.paid)} paid · ${fmtShare(b.share)} of the Paid Applications card`}</title>
          </circle>
        );
        off += len;
        return el;
      })}
      <text x="90" y="86" textAnchor="middle" className="sp-cnum">{fmt(h ? h.paid : total)}</text>
      <text x="90" y="106" textAnchor="middle" className="sp-clbl">{h ? `${fmtShare(h.share)} · ${h.label.length > 16 ? `${h.label.slice(0, 15)}…` : h.label}` : "paid"}</text>
    </svg>
  );
}

function Bar({ b, max, on, onHover, onPick }: {
  b: PaidBar; max: number; on: string | null; onHover: Props["onHover"]; onPick: Props["onPick"];
}) {
  const tip = `${b.label}: ${fmt(b.paid)} paid · ${fmtShare(b.share)} of the Paid Applications card`;
  const body = (
    <>
      <span className="sp-dot" style={{ background: b.color }} aria-hidden="true" />
      <span className="sp-name" title={b.source && b.source !== b.label.toLowerCase() ? `campaign_source: ${b.source}` : undefined}>{b.label}</span>
      <span className="sp-track" aria-hidden="true">
        <span className="sp-fill" style={{ width: `${max > 0 && b.paid > 0 ? Math.max(2, (b.paid / max) * 100) : 0}%`, background: b.color }} />
      </span>
      <span className="sp-n">{fmt(b.paid)}</span>
      <span className="sp-p">{fmtShare(b.share)}</span>
    </>
  );
  const common = {
    className: `sp-row${on === b.key ? " sp-on" : on ? " sp-fade" : ""}`,
    onMouseEnter: () => onHover(b.key),
    onMouseLeave: () => onHover(null),
  };
  return b.clickable && b.source !== null ? (
    <button type="button" {...common} title={`${tip}. Open the Paid Applications list.`} onFocus={() => onHover(b.key)} onBlur={() => onHover(null)}
      onClick={() => onPick(b.source as string, b.label)} aria-label={`${b.label}: ${fmt(b.paid)} paid, ${fmtShare(b.share)} of the Paid Applications card. Open the Paid Applications list.`}>
      {body}
    </button>
  ) : (
    <div {...common} title={`${tip}. ${b.why}`} aria-label={`${b.label}: ${fmt(b.paid)} paid, ${fmtShare(b.share)} of the Paid Applications card`}>{body}</div>
  );
}

// Same tokens and look as the donut card (season-sources.tsx, ss-), scoped with sp- so nothing else changes.
const SP_CSS = `
.sp-card{display:flex;flex-direction:column;gap:16px;background:var(--panel);backdrop-filter:blur(12px);-webkit-backdrop-filter:blur(12px);border:1px solid var(--line);border-radius:16px;padding:16px;min-width:0}
.sp-head{display:flex;flex-wrap:wrap;align-items:flex-start;justify-content:space-between;gap:8px 16px}
.sp-title{margin:0;font-family:var(--mk-head);font-weight:700;font-size:18px;line-height:1.3;letter-spacing:-.01em;color:var(--ink)}
.sp-sub{margin:4px 0 0;font-size:12.5px;line-height:1.5;color:var(--mut)}
.sp-pill{font-size:11px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:#fb923c;border:1px solid rgba(251,146,60,.3);border-radius:999px;padding:4px 10px;white-space:nowrap}
.sp-mid{display:flex;align-items:center;justify-content:center;gap:10px;min-height:160px;font-size:13px;color:var(--mut)}
.sp-body{display:grid;grid-template-columns:minmax(0,1fr);gap:20px;align-items:center;transition:opacity .15s;min-width:0}
.sp-dim{opacity:.55}
.sp-donut{width:200px;height:200px;justify-self:center;overflow:visible}
.sp-seg{transition:stroke-width .15s,opacity .15s}
.sp-click{cursor:pointer}
.sp-sfade{opacity:.35}
.sp-cnum{fill:var(--ink);font-family:var(--mk-head);font-size:26px;font-weight:800;font-variant-numeric:tabular-nums}
.sp-clbl{fill:var(--mut);font-size:11px;font-weight:600}
.sp-list{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:2px;max-height:320px;overflow:auto;min-width:0}
.sp-row{display:grid;grid-template-columns:12px minmax(110px,1.2fr) minmax(60px,2fr) 44px 56px;align-items:center;gap:10px;width:100%;box-sizing:border-box;padding:7px 10px;border-radius:8px;border:0;background:none;color:var(--ink);font:inherit;font-size:13px;text-align:left;transition:opacity .15s,background .15s}
button.sp-row{cursor:pointer}
.sp-row.sp-on,button.sp-row:hover{background:rgba(130,150,255,.08)}
.sp-row.sp-fade{opacity:.45}
.sp-dot{width:10px;height:10px;border-radius:3px}
.sp-name{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-weight:600}
.sp-track{height:10px;border-radius:999px;background:rgba(130,150,255,.08);overflow:hidden}
.sp-fill{display:block;height:100%;border-radius:999px;opacity:.85}
.sp-n{font-variant-numeric:tabular-nums;font-weight:700;text-align:right}
.sp-p{font-variant-numeric:tabular-nums;color:var(--mut);text-align:right;font-size:12px}
.sp-note{margin:4px 0 0;font-size:11.5px;line-height:1.5;color:var(--mut2)}
@media (min-width:768px){.sp-card{padding:24px}.sp-body{grid-template-columns:220px minmax(0,1fr);gap:28px}}
@media (min-width:1280px){.sd-src2 .sp-body{grid-template-columns:minmax(0,1fr)}}
@media (max-width:480px){.sp-row{grid-template-columns:10px minmax(70px,1fr) 36px 48px;gap:8px}.sp-track{display:none}}
`;
