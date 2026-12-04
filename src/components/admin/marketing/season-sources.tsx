"use client";

import { useEffect, useRef, useState } from "react";
import type { createClient } from "@/lib/supabase/client";
import { buildCountsPayload, seasonError } from "@/lib/growth/season";
import { buildRanking, buildSlices, type Slice, type SourcesResult } from "@/lib/growth/season-sources";
import { rpc } from "./shared";

/**
 * Season Dashboard → "Leads by campaign source": a donut (top sources + Other + No source) and the full ranked list.
 * Data: growth_season_sources (migration 0196) — admin only, checked in the database, the same leads as the Total Leads
 * card, so the chart always adds up to the card. Clicking a source opens the Total Leads list filtered to it.
 * The donut is drawn inline (no chart package), the same way as the PeerPath admin donut.
 */

type Props = {
  sb: ReturnType<typeof createClient>;
  from: string;
  to: string;
  campaignId: string;
  off: boolean; // the filters are not valid yet (the panel shows why)
  tick: number; // the panel's "Try again"
  onPick: (source: string, label: string) => void;
  // optional: the panel shares hover with the "Paid by application source" bars; without these the donut keeps its own
  hover?: string | null;
  onHover?: (key: string | null) => void;
};

const fmt = (n: number) => n.toLocaleString("en-IN");

export function SeasonSources({ sb, from, to, campaignId, off, tick, onPick, hover: sharedHover, onHover }: Props) {
  const [data, setData] = useState<SourcesResult | null>(null);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState("");
  const [retry, setRetry] = useState(0);
  const [ownHover, setOwnHover] = useState<string | null>(null);
  const hover = sharedHover !== undefined ? sharedHover : ownHover;
  const setHover = onHover ?? setOwnHover;
  const seq = useRef(0);

  useEffect(() => {
    if (off) { setLoading(false); setErr(""); setData(null); return; }
    const id = ++seq.current;
    setLoading(true); setErr("");
    void rpc<SourcesResult>(sb, "growth_season_sources", buildCountsPayload({ from, to, campaignId })).then((r) => {
      if (id !== seq.current) return; // an older answer arrived late
      setLoading(false);
      if (r.error || !r.data) { setErr(seasonError(r.code)); setData(null); return; }
      setData(r.data);
    });
  }, [sb, from, to, campaignId, off, tick, retry]);

  if (off) return null;

  const slices = data ? buildSlices(data) : [];
  const ranking = data ? buildRanking(data) : [];
  const max = ranking.reduce((a, s) => Math.max(a, s.leads), 0);
  const named = data ? data.sources.filter((s) => s.source !== null).length + (data.rest?.sources ?? 0) : 0;

  return (
    <section className="ss-card" aria-labelledby="ss-title" aria-busy={loading}>
      <div className="ss-head">
        <div>
          <h2 id="ss-title" className="ss-title">Leads by campaign source</h2>
          <p className="ss-sub">The same leads as the Total Leads card, split by the list&apos;s campaign_source. Click a source to see its leads.</p>
        </div>
        {data && !loading && <span className="ss-pill">{fmt(named)} source{named === 1 ? "" : "s"}</span>}
      </div>

      {err ? (
        <div className="mk-err sd-err" role="alert">
          <span>{err}</span>
          <button className="mk-btn" onClick={() => setRetry((t) => t + 1)}>Try again</button>
        </div>
      ) : loading && !data ? (
        <div className="ss-mid"><span className="sd-spin" style={{ width: 16, height: 16 }} aria-hidden="true" />Loading sources…</div>
      ) : !data || data.total === 0 ? (
        <div className="ss-mid">No leads in this window.</div>
      ) : (
        <div className={`ss-body${loading ? " ss-dim" : ""}`}>
          <Donut slices={slices} total={data.total} hover={hover} setHover={setHover} onPick={onPick} />
          <ol className="ss-list" aria-label="Leads per campaign source, largest first">
            {ranking.map((s) => (
              <li key={s.key}>
                <Row s={s} max={max} hover={hover} setHover={setHover} onPick={onPick} />
              </li>
            ))}
          </ol>
        </div>
      )}
      <style>{SS_CSS}</style>
    </section>
  );
}

function tip(s: Slice): string {
  const raw = s.kind === "source" && s.source !== null && s.source !== s.label.toLowerCase() ? ` (campaign_source: ${s.source})` : "";
  return `${s.label}${raw}: ${fmt(s.leads)} leads · ${s.pct}%`;
}

function Donut({ slices, total, hover, setHover, onPick }: {
  slices: Slice[]; total: number; hover: string | null; setHover: (k: string | null) => void; onPick: Props["onPick"];
}) {
  const r = 70;
  const c = 2 * Math.PI * r;
  const gap = slices.length > 1 ? 2 : 0;
  let off = 0;
  const h = slices.find((s) => s.key === hover);
  return (
    <svg className="ss-donut" viewBox="0 0 180 180" role="img" aria-label={`Total leads ${fmt(total)}, split by campaign source`}>
      <circle r={r} cx="90" cy="90" fill="none" stroke="rgba(130,150,255,.08)" strokeWidth="24" />
      {slices.map((s) => {
        const len = (s.leads / total) * c;
        const el = (
          <circle
            key={s.key}
            className={`ss-seg${s.kind === "source" ? " ss-click" : ""}${hover && hover !== s.key ? " ss-fade" : ""}`}
            r={r} cx="90" cy="90" fill="none" stroke={s.color} strokeWidth={hover === s.key ? 28 : 24}
            strokeDasharray={`${Math.max(0, len - gap)} ${c}`} strokeDashoffset={-off} transform="rotate(-90 90 90)"
            onMouseEnter={() => setHover(s.key)} onMouseLeave={() => setHover(null)}
            onClick={s.kind === "source" && s.source !== null ? () => onPick(s.source as string, s.label) : undefined}
          >
            <title>{tip(s)}</title>
          </circle>
        );
        off += len;
        return el;
      })}
      <text x="90" y="86" textAnchor="middle" className="ss-cnum">{fmt(h ? h.leads : total)}</text>
      <text x="90" y="106" textAnchor="middle" className="ss-clbl">{h ? `${h.pct}% · ${h.label.length > 16 ? `${h.label.slice(0, 15)}…` : h.label}` : "leads"}</text>
    </svg>
  );
}

function Row({ s, max, hover, setHover, onPick }: {
  s: Slice; max: number; hover: string | null; setHover: (k: string | null) => void; onPick: Props["onPick"];
}) {
  const can = s.kind === "source" && s.source !== null;
  const why = s.kind === "none"
    ? "Leads without a campaign source. Search the list for them instead."
    : s.kind === "other" ? "Too many small sources to list here." : `Open the Total Leads list for ${s.label}`;
  const body = (
    <>
      <span className="ss-dot" style={{ background: s.color }} aria-hidden="true" />
      <span className="ss-name" title={s.source && s.source !== s.label.toLowerCase() ? `campaign_source: ${s.source}` : undefined}>{s.label}</span>
      <span className="ss-track" aria-hidden="true"><span className="ss-fill" style={{ width: `${max > 0 ? Math.max(2, (s.leads / max) * 100) : 0}%`, background: s.color }} /></span>
      <span className="ss-n">{fmt(s.leads)}</span>
      <span className="ss-p">{s.pct}%</span>
    </>
  );
  const common = {
    className: `ss-row${hover === s.key ? " ss-on" : ""}`,
    onMouseEnter: () => setHover(s.key),
    onMouseLeave: () => setHover(null),
    title: why,
  };
  return can ? (
    <button type="button" {...common} onFocus={() => setHover(s.key)} onBlur={() => setHover(null)}
      onClick={() => onPick(s.source as string, s.label)} aria-label={`${s.label}: ${fmt(s.leads)} leads, ${s.pct}%. Open the list.`}>
      {body}
    </button>
  ) : (
    <div {...common} aria-label={`${s.label}: ${fmt(s.leads)} leads, ${s.pct}%`}>{body}</div>
  );
}

// Same tokens as the Season Dashboard (--panel, --line, --ink, --mut, --mut2), scoped with ss- so nothing else changes.
const SS_CSS = `
.ss-card{display:flex;flex-direction:column;gap:16px;background:var(--panel);backdrop-filter:blur(12px);-webkit-backdrop-filter:blur(12px);border:1px solid var(--line);border-radius:16px;padding:16px}
.ss-head{display:flex;flex-wrap:wrap;align-items:flex-start;justify-content:space-between;gap:8px 16px}
.ss-title{margin:0;font-family:var(--mk-head);font-weight:700;font-size:18px;line-height:1.3;letter-spacing:-.01em;color:var(--ink)}
.ss-sub{margin:4px 0 0;font-size:12.5px;line-height:1.5;color:var(--mut)}
.ss-pill{font-size:11px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:var(--mut);border:1px solid var(--line);border-radius:999px;padding:4px 10px;white-space:nowrap}
.ss-mid{display:flex;align-items:center;justify-content:center;gap:10px;min-height:160px;font-size:13px;color:var(--mut)}
.ss-body{display:grid;grid-template-columns:1fr;gap:20px;align-items:center;transition:opacity .15s}
.ss-dim{opacity:.55}
.ss-donut{width:200px;height:200px;justify-self:center;overflow:visible}
.ss-seg{transition:stroke-width .15s,opacity .15s}
.ss-click{cursor:pointer}
.ss-fade{opacity:.35}
.ss-cnum{fill:var(--ink);font-family:var(--mk-head);font-size:26px;font-weight:800;font-variant-numeric:tabular-nums}
.ss-clbl{fill:var(--mut);font-size:11px;font-weight:600}
.ss-list{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:2px;max-height:320px;overflow:auto;min-width:0}
.ss-row{display:grid;grid-template-columns:12px minmax(110px,1.2fr) minmax(60px,2fr) auto 52px;align-items:center;gap:10px;width:100%;box-sizing:border-box;padding:7px 10px;border-radius:8px;border:0;background:none;color:var(--ink);font:inherit;font-size:13px;text-align:left}
button.ss-row{cursor:pointer}
.ss-row.ss-on,button.ss-row:hover{background:rgba(130,150,255,.08)}
.ss-dot{width:10px;height:10px;border-radius:3px}
.ss-name{overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-weight:600}
.ss-track{height:8px;border-radius:999px;background:rgba(130,150,255,.08);overflow:hidden}
.ss-fill{display:block;height:100%;border-radius:999px;opacity:.85}
.ss-n{font-variant-numeric:tabular-nums;font-weight:700;text-align:right}
.ss-p{font-variant-numeric:tabular-nums;color:var(--mut);text-align:right;font-size:12px}
@media (min-width:768px){.ss-card{padding:24px}.ss-body{grid-template-columns:220px minmax(0,1fr);gap:28px}}
@media (max-width:480px){.ss-row{grid-template-columns:10px minmax(70px,1fr) auto 46px;gap:8px}.ss-track{display:none}}
`;
