"use client";

import { useEffect, useRef, useState, type CSSProperties } from "react";
import type { createClient } from "@/lib/supabase/client";
import { buildCountsPayload, seasonError } from "@/lib/growth/season";
import { funnelWidths, parseFunnel, stepPct, type FunnelStep } from "@/lib/growth/season-funnel";
import { fmtPct } from "@/lib/growth/season-spend";
import { rpc } from "./shared";

/**
 * Season Dashboard → "VSAT Funnel": Leads → Paid Applications for VSAT → … → Total Seat Blocked, Online and Offline
 * together. Leads and Paid are the two cards; every later step follows the same paid students, so the funnel only
 * narrows. Data: growth_season_funnel (migration 0229), admin only, checked in the database. Counts only.
 * Drawn inline (no chart package): one centred bar per step, each cut as a trapezoid down to the next step's width.
 */

type Props = {
  sb: ReturnType<typeof createClient>;
  from: string;
  to: string;
  campaignId: string;
  off: boolean; // the filters are not valid yet (the panel shows why)
  tick: number; // the panel's "Try again"
};

const fmt = (n: number) => n.toLocaleString("en-IN");
const val = (n: number | null) => (n === null ? "—" : fmt(n));

export function SeasonFunnel({ sb, from, to, campaignId, off, tick }: Props) {
  const [steps, setSteps] = useState<FunnelStep[] | null>(null);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState("");
  const [retry, setRetry] = useState(0);
  const seq = useRef(0);

  useEffect(() => {
    if (off) { setLoading(false); setErr(""); setSteps(null); return; }
    const id = ++seq.current;
    setLoading(true); setErr("");
    void rpc<unknown>(sb, "growth_season_funnel", buildCountsPayload({ from, to, campaignId })).then((r) => {
      if (id !== seq.current) return; // an older answer arrived late
      setLoading(false);
      const parsed = r.error ? null : parseFunnel(r.data);
      if (!parsed) { setErr(seasonError(r.code)); setSteps(null); return; }
      setSteps(parsed);
    });
  }, [sb, from, to, campaignId, off, tick, retry]);

  if (off) return null;

  const empty = !!steps && steps.every((s) => !s.n);
  const leads = steps?.[0].n ?? null;
  const paid = steps?.[1].n ?? null;
  const seats = steps?.find((s) => s.key === "seat_blocked")?.n ?? null;

  return (
    <div className="sf-wrap">
      <section className="sf-card" aria-labelledby="sf-title" aria-busy={loading}>
        <div className="sf-head">
          <h2 id="sf-title" className="sf-title">VSAT Funnel</h2>
          <p className="sf-sub">Online + Offline. From Paid on, the same paid students are followed down to their seat.</p>
        </div>

        {err ? (
          <div className="mk-err sd-err" role="alert">
            <span>{err}</span>
            <button className="mk-btn" onClick={() => setRetry((t) => t + 1)}>Try again</button>
          </div>
        ) : loading && !steps ? (
          <div className="sf-mid"><span className="sd-spin" style={{ width: 16, height: 16 }} aria-hidden="true" />Loading the funnel…</div>
        ) : !steps || empty ? (
          <div className="sf-mid">No leads or paid applications in this window.</div>
        ) : (
          <div className={loading ? "sf-dim" : undefined}>
            <Funnel steps={steps} />
            <div className="sf-sum">
              <span><b>{fmtPct(stepPct(seats, leads))}</b> Leads → Seat Blocked</span>
              <span><b>{fmtPct(stepPct(seats, paid))}</b> Paid → Seat Blocked</span>
            </div>
            <p className="sf-note" role="note">
              Each step shows its count and the share of the step above it. Layer widths use a square-root scale so small
              steps stay visible; the numbers are exact. Total Seat Blocked after Refund: refund data is not recorded in
              the system yet.
            </p>
          </div>
        )}
        <style>{SF_CSS}</style>
      </section>
    </div>
  );
}

// one colour per layer, in funnel order (identity only: every layer also has its number and label)
const LAYER_COLORS = ["#0d9488", "#0891b2", "#2563eb", "#4f46e5", "#7c3aed", "#9333ea", "#c026d3", "#db2777", "#e11d48"];

function Funnel({ steps }: { steps: FunnelStep[] }) {
  // one tooltip at a time: mouse and keyboard share this state
  const [act, setAct] = useState<number | null>(null);
  const widths = funnelWidths(steps.map((s) => s.n), 10);
  const leads = steps[0].n;
  return (
    <ol className="sf-list">
      {steps.map((s, i) => {
        const w = widths[i];
        const prev = i > 0 ? steps[i - 1].n : null;
        const ofPrev = i > 0 ? stepPct(s.n, prev) : null;
        const ofLeads = i > 0 ? stepPct(s.n, leads) : null;
        const prevLabel = i > 0 ? steps[i - 1].label : "";
        const color = LAYER_COLORS[i % LAYER_COLORS.length];
        const aria = s.n === null
          ? `${s.label}: not available. ${s.hint}`
          : `${s.label}: ${fmt(s.n)}${i > 0 ? `, ${fmtPct(ofPrev)} of ${prevLabel}, ${fmtPct(ofLeads)} of Leads` : ""}. ${s.hint}`;
        const leave = () => setAct((a) => (a === i ? null : a));
        return (
          <li
            key={s.key}
            className={`sf-row${s.n === null ? " sf-na" : ""}${act === i ? " sf-on" : ""}`}
            style={{ "--c": color } as CSSProperties}
            tabIndex={0}
            aria-label={aria}
            onMouseEnter={() => setAct(i)}
            onMouseLeave={leave}
            onFocus={() => setAct(i)}
            onBlur={leave}
          >
            <span className="sf-stage" aria-hidden="true">
              {s.n === null || w === null ? (
                <span className="sf-disc sf-ghost" style={{ width: "34%" }} />
              ) : w === 0 ? (
                <span className="sf-disc sf-ghost sf-flat" style={{ width: "16%" }} />
              ) : (
                <span className="sf-disc" style={{ width: `${w}%`, "--h": `${Math.round(26 + (14 * w) / 100)}px` } as CSSProperties}>
                  <span className="sf-cyl" />
                  <span className="sf-top" />
                </span>
              )}
            </span>
            <span className="sf-no" aria-hidden="true">{String(i + 1).padStart(2, "0")}</span>
            <span className="sf-txt" aria-hidden="true">
              <span className="sf-lab">{s.label}</span>
              <span className="sf-val">
                <b>{val(s.n)}</b>
                {i > 0 && <small>{s.n === null ? "not tracked" : `${fmtPct(ofPrev)} of above`}</small>}
              </span>
            </span>
            {act === i && (
              <span className="sf-tip" aria-hidden="true">
                <b>{s.label}</b>
                <span className="sf-tv">{val(s.n)}</span>
                {i > 0 && s.n !== null && (
                  <>
                    <span>{fmtPct(ofPrev)} of {prevLabel}</span>
                    <span>{fmtPct(ofLeads)} of Leads</span>
                  </>
                )}
                <em>{s.hint}</em>
              </span>
            )}
          </li>
        );
      })}
    </ol>
  );
}

const SF_CSS = `
.sf-wrap{width:100%;min-width:0}
@media (min-width:1280px){.sf-wrap{width:calc(50% - 8px)}}
.sf-card{display:flex;flex-direction:column;gap:14px;background:var(--panel);backdrop-filter:blur(12px);-webkit-backdrop-filter:blur(12px);border:1px solid var(--line);border-radius:16px;padding:16px;min-width:0}
.sf-head{display:flex;flex-direction:column;gap:4px}
.sf-title{margin:0;font-family:var(--mk-head);font-weight:700;font-size:18px;line-height:1.3;letter-spacing:-.01em;color:var(--ink)}
.sf-sub{margin:0;font-size:12.5px;line-height:1.5;color:var(--mut)}
.sf-mid{display:flex;align-items:center;justify-content:center;gap:10px;min-height:200px;font-size:13px;color:var(--mut);text-align:center}
.sf-dim{opacity:.55;transition:opacity .15s}
.sf-list{list-style:none;margin:0;padding:0;display:flex;flex-direction:column;gap:2px}
.sf-row{position:relative;display:grid;grid-template-columns:minmax(0,46%) 34px minmax(0,1fr);align-items:center;gap:10px;min-height:50px;padding:3px 6px;border-radius:12px;outline:none;cursor:default;transition:background .15s}
.sf-on{background:rgba(130,150,255,.07)}
.sf-row:focus-visible{box-shadow:0 0 0 2px rgba(129,140,248,.6)}
.sf-stage{display:flex;justify-content:center;align-items:center;height:44px;min-width:0}
.sf-disc{position:relative;display:block;height:var(--h,40px);transition:width .35s cubic-bezier(.4,0,.2,1),transform .2s}
.sf-cyl{position:absolute;left:0;right:0;top:calc(var(--h,40px)*.25);bottom:0;border-radius:0 0 50% 50%/0 0 calc(var(--h,40px)*.25) calc(var(--h,40px)*.25);
  background:linear-gradient(90deg,color-mix(in srgb,var(--c) 62%,#000) 0%,var(--c) 22%,color-mix(in srgb,var(--c) 72%,#fff) 48%,var(--c) 74%,color-mix(in srgb,var(--c) 62%,#000) 100%);
  box-shadow:0 6px 14px -6px color-mix(in srgb,var(--c) 70%,transparent)}
.sf-top{position:absolute;left:0;right:0;top:0;height:calc(var(--h,40px)*.5);border-radius:50%;
  background:radial-gradient(ellipse at 50% 40%,color-mix(in srgb,var(--c) 22%,#f1f5f9) 0%,color-mix(in srgb,var(--c) 40%,#cbd5e1) 100%);
  box-shadow:inset 0 -1px 2px rgba(0,0,0,.18)}
.sf-on .sf-disc{transform:translateY(-2px)}
.sf-on .sf-cyl{filter:brightness(1.12)}
.sf-ghost{height:30px;border:1.5px dashed var(--mut2);border-radius:50%/15px;background:transparent}
.sf-flat{height:12px;border-radius:50%}
.sf-no{font-family:var(--mk-head);font-size:22px;font-weight:800;font-style:italic;letter-spacing:-.02em;line-height:1;color:color-mix(in srgb,var(--c) 70%,#fff);font-variant-numeric:tabular-nums;text-align:right}
.sf-na .sf-no{color:var(--mut2)}
.sf-txt{position:relative;display:flex;flex-direction:column;gap:2px;min-width:0;padding:2px 14px 6px 0;border-bottom:1.5px dashed var(--line)}
.sf-txt::after{content:"";position:absolute;right:0;bottom:-4.5px;width:7px;height:7px;border-radius:50%;border:1.5px solid var(--mut2);background:var(--panel)}
.sf-on .sf-txt::after{border-color:var(--c);background:var(--c)}
.sf-lab{font-size:12.5px;font-weight:700;line-height:1.3;color:var(--ink)}
.sf-val{display:flex;align-items:baseline;flex-wrap:wrap;gap:2px 8px;font-variant-numeric:tabular-nums}
.sf-val b{font-size:15px;font-weight:800;color:var(--ink)}
.sf-val small{font-size:11px;font-weight:600;color:var(--mut)}
.sf-na .sf-lab,.sf-na .sf-val b{color:var(--mut)}
.sf-tip{display:flex;position:absolute;z-index:5;right:6px;top:calc(100% + 4px);width:min(280px,90%);flex-direction:column;gap:3px;padding:10px 12px;border-radius:10px;background:var(--bg2);border:1px solid rgba(130,150,255,.3);box-shadow:0 8px 24px rgba(0,0,0,.35);font-size:12px;line-height:1.45;color:var(--mut);pointer-events:none}
.sf-tip b{color:var(--ink);font-size:12.5px}
.sf-tip .sf-tv{font-size:18px;font-weight:800;color:var(--ink);font-variant-numeric:tabular-nums}
.sf-tip em{font-style:normal;color:var(--mut2);font-size:11.5px;margin-top:2px}
.sf-sum{display:flex;flex-wrap:wrap;gap:8px 18px;margin-top:12px;padding-top:12px;border-top:1px solid var(--line);font-size:12.5px;color:var(--mut)}
.sf-sum b{font-size:15px;font-weight:800;color:var(--ink);margin-right:4px;font-variant-numeric:tabular-nums}
.sf-note{margin:8px 0 0;font-size:11.5px;line-height:1.5;color:var(--mut2)}
@media (prefers-reduced-motion:reduce){.sf-disc{transition:none}.sf-on .sf-disc{transform:none}}
@media (max-width:480px){.sf-row{grid-template-columns:minmax(0,38%) 28px minmax(0,1fr);gap:8px;padding:3px 2px}.sf-no{font-size:18px}.sf-lab{font-size:12px}.sf-val b{font-size:14px}}
`;
