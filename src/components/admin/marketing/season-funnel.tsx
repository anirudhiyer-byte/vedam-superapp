"use client";

import { useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import type { createClient } from "@/lib/supabase/client";
import { buildCountsPayload, seasonError } from "@/lib/growth/season";
import { parseFunnel, stepPct, type FunnelStep } from "@/lib/growth/season-funnel";
import { fmtPct } from "@/lib/growth/season-spend";
import { rpc } from "./shared";

/**
 * Season Dashboard → "VSAT Funnel" (Online + Offline together) and, beside it, "Online vs Offline Funnel" (the same
 * steps for each side). Leads and Paid are the cards; every later step follows the same paid students, so a funnel
 * only narrows. Online / Offline use the Online vs Offline card's rule, so Online + Offline = the total on every step.
 * Data: growth_season_funnel (migrations 0229, 0230; "mode" picks a side), admin only, checked in the database.
 * Counts only. Drawn inline (no chart package): one 3D layer per step, width on a square-root scale.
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

type Mode = "online" | "offline" | null;

// one funnel answer: the stale guard keeps only the latest request's answer
function useFunnel({ sb, from, to, campaignId, off, tick }: Props, mode: Mode) {
  const [steps, setSteps] = useState<FunnelStep[] | null>(null);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState("");
  const [retry, setRetry] = useState(0);
  const seq = useRef(0);

  useEffect(() => {
    if (off) { setLoading(false); setErr(""); setSteps(null); return; }
    const id = ++seq.current;
    setLoading(true); setErr("");
    const payload = { ...buildCountsPayload({ from, to, campaignId }), ...(mode ? { mode } : {}) };
    void rpc<unknown>(sb, "growth_season_funnel", payload).then((r) => {
      if (id !== seq.current) return; // an older answer arrived late
      setLoading(false);
      const parsed = r.error ? null : parseFunnel(r.data);
      if (!parsed) { setErr(seasonError(r.code)); setSteps(null); return; }
      setSteps(parsed);
    });
  }, [sb, from, to, campaignId, off, tick, retry, mode]);

  return { steps, loading, err, again: () => setRetry((t) => t + 1) };
}

type FunnelState = ReturnType<typeof useFunnel>;

const isEmpty = (steps: FunnelStep[] | null) => !!steps && steps.every((s) => !s.n);
const seatOf = (steps: FunnelStep[] | null) => steps?.find((s) => s.key === "seat_blocked")?.n ?? null;

export function SeasonFunnel(props: Props) {
  const all = useFunnel(props, null);
  const online = useFunnel(props, "online");
  const offline = useFunnel(props, "offline");
  const [tip, setTip] = useState<string | null>(null); // one tooltip across both cards: "a3" = VSAT Funnel row 3, "s3" = split row 3
  if (props.off) return null;

  const { steps, loading } = all;
  const leads = steps?.[0].n ?? null;
  const paid = steps?.[1].n ?? null;
  const seats = seatOf(steps);

  return (
    <div className="sf-wrap">
      <section className="sf-card" aria-labelledby="sf-title" aria-busy={loading}>
        <div className="sf-head">
          <h2 id="sf-title" className="sf-title">VSAT Funnel</h2>
          <p className="sf-sub">Online + Offline. From Paid on, the same paid students are followed down to their seat.</p>
        </div>

        <State f={all} big>
          <div className={loading ? "sf-dim" : undefined}>
            <Cone steps={steps ?? []} tip={tip} setTip={setTip} />
            <div className="sf-sum">
              <span><b>{fmtPct(stepPct(seats, leads))}</b> Leads → Seat Blocked</span>
              <span><b>{fmtPct(stepPct(seats, paid))}</b> Paid → Seat Blocked</span>
            </div>
            <p className="sf-note" role="note">
              Each step shows its count and the share of the step above it. The funnel&apos;s shape is fixed; the numbers
              are exact. Total Seat Blocked after Refund: refund data is not recorded in the system yet.
            </p>
          </div>
        </State>
      </section>

      <section className="sf-card" aria-labelledby="sf-sides-title" aria-busy={online.loading || offline.loading}>
        <div className="sf-head">
          <h2 id="sf-sides-title" className="sf-title">Online vs Offline Funnel</h2>
          <p className="sf-sub">Left half Online, right half Offline. Online + Offline = the funnel beside it.</p>
        </div>
        <SplitState online={online} offline={offline}>
          <div className={online.loading || offline.loading ? "sf-dim" : undefined}>
            <SplitCone on={online.steps ?? []} off={offline.steps ?? []} tip={tip} setTip={setTip} />
          </div>
        </SplitState>
        <p className="sf-note" role="note">
          Leads: the lead&apos;s source; Paid and below: the application&apos;s source. A BDM coupon or an Elevate payment
          always counts as Offline. The funnel&apos;s shape is fixed; the numbers are exact.
        </p>
      </section>
      <style>{SF_CSS}</style>
    </div>
  );
}

// error (with retry) / first load / empty / the content
function State({ f, big, children }: { f: FunnelState; big?: boolean; children: ReactNode }) {
  if (f.err) return <Err f={f} />;
  if (f.loading && !f.steps) return <Loading big={big} />;
  if (!f.steps || isEmpty(f.steps)) return <Empty big={big} />;
  return <>{children}</>;
}

// the same for the two sides together: empty only when both are empty
function SplitState({ online, offline, children }: { online: FunnelState; offline: FunnelState; children: ReactNode }) {
  if (online.err) return <Err f={online} />;
  if (offline.err) return <Err f={offline} />;
  if (!online.steps || !offline.steps) return online.loading || offline.loading ? <Loading big /> : <Empty big />;
  if (isEmpty(online.steps) && isEmpty(offline.steps)) return <Empty big />;
  return <>{children}</>;
}

function Err({ f }: { f: FunnelState }) {
  return (
    <div className="mk-err sd-err" role="alert">
      <span>{f.err}</span>
      <button className="mk-btn" onClick={f.again}>Try again</button>
    </div>
  );
}
const Loading = ({ big }: { big?: boolean }) => (
  <div className={`sf-mid${big ? "" : " sf-mid-s"}`}><span className="sd-spin" style={{ width: 16, height: 16 }} aria-hidden="true" />Loading…</div>
);
const Empty = ({ big }: { big?: boolean }) => (
  <div className={`sf-mid${big ? "" : " sf-mid-s"}`}>No leads or paid applications in this window.</div>
);

// one colour per band, in funnel order (identity only: every band also has its label and count)
const BAND_COLORS = ["#0d9488", "#0891b2", "#2563eb", "#4f46e5", "#7c3aed", "#9333ea", "#c026d3", "#db2777", "#e11d48"];

// the cone: a fixed shape, top width 100% narrowing to a point; band i runs from t(i) to t(i + 1)
const coneT = (i: number, n: number) => Math.max(0, 1 - i / n);
const pc = (x: number) => `${(x * 100).toFixed(2)}%`;

// "x% of above" or "not tracked"
const ofAbove = (steps: FunnelStep[], i: number) =>
  i === 0 ? "" : steps[i].n === null ? "not tracked" : fmtPct(stepPct(steps[i].n, steps[i - 1].n));

type Tip = { tip: string | null; setTip: (f: (t: string | null) => string | null) => void };

function Cone({ steps, tip, setTip }: { steps: FunnelStep[] } & Tip) {
  const act = tip?.startsWith("a") ? Number(tip.slice(1)) : null; // mouse and keyboard share it
  const setAct = (i: number) => setTip(() => `a${i}`);
  const leads = steps[0]?.n ?? null;
  const n = steps.length;
  return (
    <ol className="sf-cone">
      {steps.map((s, i) => {
        const t0 = coneT(i, n), t1 = coneT(i + 1, n);
        const edge = (1 - (t0 + t1) / 2) / 2; // where the band's left side is, half way down
        const ofLeads = i > 0 ? stepPct(s.n, leads) : null;
        const aria = s.n === null
          ? `${s.label}: not available. ${s.hint}`
          : `${s.label}: ${fmt(s.n)}${i > 0 ? `, ${fmtPct(stepPct(s.n, steps[i - 1].n))} of ${steps[i - 1].label}${i > 1 ? `, ${fmtPct(ofLeads)} of Leads` : ""}` : ""}. ${s.hint}`;
        const key = `a${i}`;
        const leave = () => setTip((t) => (t === key ? null : t));
        return (
          <li
            key={s.key}
            className={`sf-crow${s.n === null ? " sf-na" : ""}${s.n === 0 ? " sf-zero" : ""}${act === i ? " sf-on" : ""}`}
            style={{ "--c": BAND_COLORS[i % BAND_COLORS.length], "--e": pc(edge) } as CSSProperties}
            tabIndex={0}
            aria-label={aria}
            onMouseEnter={() => setAct(i)}
            onMouseLeave={leave}
            onFocus={() => setAct(i)}
            onBlur={leave}
          >
            <span className="sf-ctext" aria-hidden="true">
              <span className="sf-clab">{s.label}</span>
              <b className="sf-cnum">{val(s.n)}</b>
              <small title={i > 0 ? "of the step above" : undefined}>{ofAbove(steps, i)}</small>
            </span>
            <span className="sf-lead" aria-hidden="true" />
            <span className="sf-bcell sf-bl" aria-hidden="true">
              <span className="sf-band" style={{ clipPath: `polygon(${pc((1 - t0) / 2)} 0,${pc((1 + t0) / 2)} 0,${pc((1 + t1) / 2)} 100%,${pc((1 - t1) / 2)} 100%)` }} />
              {i === 0 && <span className="sf-cap" />}
            </span>
            {act === i && (
              <span className="sf-tip" aria-hidden="true">
                <b>{s.label}</b>
                <span className="sf-tv">{val(s.n)}</span>
                {i > 0 && s.n !== null && (
                  <>
                    <span>{fmtPct(stepPct(s.n, steps[i - 1].n))} of {steps[i - 1].label}</span>
                    {i > 1 && <span>{fmtPct(ofLeads)} of Leads</span>}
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

const GAP = 0.025; // half of the gap between the Online and Offline halves, as a share of the cone's width

function SplitCone({ on, off, tip, setTip }: { on: FunnelStep[]; off: FunnelStep[] } & Tip) {
  const act = tip?.startsWith("s") ? Number(tip.slice(1)) : null;
  const setAct = (i: number) => setTip(() => `s${i}`);
  const n = Math.min(on.length, off.length);
  const onLeads = on[0]?.n ?? null, offLeads = off[0]?.n ?? null;
  const side = (name: string, st: FunnelStep[], i: number, leads: number | null) =>
    st[i].n === null ? `${name} not available` :
    `${name} ${fmt(st[i].n as number)}${i > 0 ? `, ${fmtPct(stepPct(st[i].n, st[i - 1].n))} of above${i > 1 ? `, ${fmtPct(stepPct(st[i].n, leads))} of ${name} Leads` : ""}` : ""}`;
  return (
    <div className="sf-split">
      <div className="sf-shead" aria-hidden="true"><span /><span /><span className="sf-shc"><b>Online</b><b>Offline</b></span></div>
      <ol className="sf-cone">
        {on.slice(0, n).map((s, i) => {
          const t0 = coneT(i, n), t1 = coneT(i + 1, n);
          const edge = (1 - (t0 + t1) / 2) / 2;
          const inL = (t: number) => pc(Math.min((1 - t) / 2, 0.5 - GAP));
          const inR = (t: number) => pc(Math.max((1 + t) / 2, 0.5 + GAP));
          const o = off[i];
          const key = `s${i}`;
          const leave = () => setTip((t) => (t === key ? null : t));
          return (
            <li
              key={s.key}
              className={`sf-crow sf-srow${s.n === null ? " sf-na" : ""}${act === i ? " sf-on" : ""}`}
              style={{ "--c": BAND_COLORS[i % BAND_COLORS.length], "--e": pc(edge) } as CSSProperties}
              tabIndex={0}
              aria-label={`${s.label}: ${side("Online", on, i, onLeads)}; ${side("Offline", off, i, offLeads)}.`}
              onMouseEnter={() => setAct(i)}
              onMouseLeave={leave}
              onFocus={() => setAct(i)}
              onBlur={leave}
            >
              <span className="sf-ctext" aria-hidden="true">
                <span className="sf-clab">{s.label}</span>
                <b className={`sf-cnum${s.n === 0 ? " sf-z" : ""}`}>{val(s.n)}</b>
              </span>
              <span className="sf-lead" aria-hidden="true" />
              <span className="sf-bcell sf-bl sf-br" aria-hidden="true">
                {s.n === null && o.n === null ? (
                  <span className="sf-band" style={{ clipPath: `polygon(${pc((1 - t0) / 2)} 0,${pc((1 + t0) / 2)} 0,${pc((1 + t1) / 2)} 100%,${pc((1 - t1) / 2)} 100%)` }} />
                ) : (<>
                <span className={`sf-band${s.n === 0 ? " sf-zb" : ""}`}
                  style={{ clipPath: `polygon(${pc((1 - t0) / 2)} 0,${pc(0.5 - GAP)} 0,${pc(0.5 - GAP)} 100%,${inL(t1)} 100%)` }} />
                <span className={`sf-band${o.n === 0 ? " sf-zb" : ""}`}
                  style={{ clipPath: `polygon(${pc(0.5 + GAP)} 0,${pc((1 + t0) / 2)} 0,${inR(t1)} 100%,${pc(0.5 + GAP)} 100%)` }} />
                </>)}
                {i === 0 && <><span className="sf-cap sf-capl" /><span className="sf-cap sf-capr" /></>}
              </span>
              <span className="sf-lead" aria-hidden="true" />
              <span className="sf-ctext sf-cright" aria-hidden="true">
                <b className={`sf-cnum${o.n === 0 ? " sf-z" : ""}`}>{val(o.n)}</b>
              </span>
              {act === i && (
                <span className="sf-tip" aria-hidden="true">
                  <b>{s.label}</b>
                  <span>Online: <strong>{val(s.n)}</strong>{i > 0 && s.n !== null && ` · ${fmtPct(stepPct(s.n, on[i - 1].n))} of above${i > 1 ? ` · ${fmtPct(stepPct(s.n, onLeads))} of Online Leads` : ""}`}</span>
                  <span>Offline: <strong>{val(o.n)}</strong>{i > 0 && o.n !== null && ` · ${fmtPct(stepPct(o.n, off[i - 1].n))} of above${i > 1 ? ` · ${fmtPct(stepPct(o.n, offLeads))} of Offline Leads` : ""}`}</span>
                  <em>{s.hint}</em>
                </span>
              )}
            </li>
          );
        })}
      </ol>
    </div>
  );
}

const SF_CSS = `
.sf-wrap{width:100%;min-width:0;display:grid;grid-template-columns:minmax(0,1fr);align-items:stretch;gap:16px}
@media (min-width:1280px){.sf-wrap{grid-template-columns:minmax(0,1fr) minmax(0,1fr)}}
.sf-card{display:flex;flex-direction:column;gap:14px;background:var(--panel);backdrop-filter:blur(12px);-webkit-backdrop-filter:blur(12px);border:1px solid var(--line);border-radius:16px;padding:16px;min-width:0}
.sf-head{display:flex;flex-direction:column;gap:4px}
.sf-title{margin:0;font-family:var(--mk-head);font-weight:700;font-size:18px;line-height:1.3;letter-spacing:-.01em;color:var(--ink)}
.sf-sub{margin:0;font-size:12.5px;line-height:1.5;color:var(--mut)}
.sf-mid{display:flex;align-items:center;justify-content:center;gap:10px;min-height:200px;font-size:13px;color:var(--mut);text-align:center}
.sf-mid-s{min-height:120px;font-size:12px}
.sf-dim{opacity:.55;transition:opacity .15s}
.sf-cone{list-style:none;margin:0;padding:8px 0 0;display:flex;flex-direction:column;gap:3px}
.sf-crow{position:relative;display:grid;grid-template-columns:minmax(0,1fr) 18px minmax(0,46%);align-items:center;min-height:42px;border-radius:10px;outline:none;cursor:default}
.sf-srow{grid-template-columns:minmax(0,1fr) 12px minmax(0,44%) 12px minmax(0,62px)}
.sf-on{background:rgba(130,150,255,.06)}
.sf-crow:focus-visible{box-shadow:0 0 0 2px rgba(129,140,248,.6)}
.sf-ctext{display:grid;grid-template-columns:minmax(0,1fr) auto minmax(44px,auto);align-items:baseline;column-gap:8px;min-width:0;padding-left:4px;text-align:right}
.sf-srow .sf-ctext{grid-template-columns:minmax(0,1fr) auto}
.sf-clab{font-size:12.5px;font-weight:600;line-height:1.3;color:var(--ink)}
.sf-cnum{font-size:15px;font-weight:800;color:var(--ink);font-variant-numeric:tabular-nums}
.sf-ctext small{font-size:11px;font-weight:600;color:var(--mut);font-variant-numeric:tabular-nums;text-align:left;white-space:nowrap}
.sf-srow .sf-cright{grid-template-columns:auto;justify-content:start;text-align:left;padding:0 4px 0 0}
.sf-na .sf-clab,.sf-na .sf-cnum,.sf-cnum.sf-z{color:var(--mut)}
.sf-lead{height:0;border-top:1.5px dashed var(--line2,rgba(170,160,255,.22))}
.sf-bcell{position:relative;align-self:stretch;min-height:42px}
.sf-bl::before{content:"";position:absolute;left:0;top:50%;width:var(--e);border-top:1.5px dashed var(--line2,rgba(170,160,255,.22))}
.sf-br::after{content:"";position:absolute;right:0;top:50%;width:var(--e);border-top:1.5px dashed var(--line2,rgba(170,160,255,.22))}
.sf-band{position:absolute;inset:0;background:linear-gradient(90deg,color-mix(in srgb,var(--c) 70%,#000),var(--c) 30%,color-mix(in srgb,var(--c) 80%,#fff) 55%,var(--c) 80%,color-mix(in srgb,var(--c) 70%,#000));transition:filter .15s}
.sf-on .sf-band{filter:brightness(1.18)}
.sf-na .sf-band{background:transparent;outline:none;background-image:repeating-linear-gradient(135deg,rgba(170,160,255,.5) 0 2px,transparent 2px 6px)}
.sf-zero .sf-band,.sf-zb{opacity:.3}
.sf-cap{position:absolute;left:0;right:0;top:-7px;height:14px;border-radius:50%;background:radial-gradient(ellipse at 50% 40%,color-mix(in srgb,var(--c) 25%,#f1f5f9),color-mix(in srgb,var(--c) 45%,#cbd5e1));box-shadow:inset 0 -1px 2px rgba(0,0,0,.2)}
.sf-capl{right:calc(50% + 2.5%);border-radius:100% 0 0 100%/50% 0 0 50%}
.sf-capr{left:calc(50% + 2.5%);border-radius:0 100% 100% 0/0 50% 50% 0}
.sf-shead{display:grid;grid-template-columns:minmax(0,1fr) 12px minmax(0,44%) 12px minmax(0,62px);align-items:end;margin-bottom:6px}
.sf-shc{display:grid;grid-template-columns:1fr 1fr;column-gap:5%;text-align:center}
.sf-shc b{font-size:12px;font-weight:800;letter-spacing:.04em;text-transform:uppercase;color:var(--mut)}
.sf-tip{display:flex;position:absolute;z-index:5;right:6px;top:calc(100% + 4px);width:min(300px,92%);flex-direction:column;gap:3px;padding:10px 12px;border-radius:10px;background:var(--bg2);border:1px solid rgba(130,150,255,.3);box-shadow:0 8px 24px rgba(0,0,0,.35);font-size:12px;line-height:1.45;color:var(--mut);pointer-events:none;text-align:left}
.sf-tip b{color:var(--ink);font-size:12.5px}
.sf-tip strong{color:var(--ink);font-variant-numeric:tabular-nums}
.sf-tip .sf-tv{font-size:18px;font-weight:800;color:var(--ink);font-variant-numeric:tabular-nums}
.sf-tip em{font-style:normal;color:var(--mut2);font-size:11.5px;margin-top:2px}
.sf-sum{display:flex;flex-wrap:wrap;gap:8px 18px;margin-top:12px;padding-top:12px;border-top:1px solid var(--line);font-size:12.5px;color:var(--mut)}
.sf-sum b{font-size:15px;font-weight:800;color:var(--ink);margin-right:4px;font-variant-numeric:tabular-nums}
.sf-note{margin:8px 0 0;font-size:11.5px;line-height:1.5;color:var(--mut2)}
@media (prefers-reduced-motion:reduce){.sf-band{transition:none}}
@media (max-width:480px){.sf-crow{grid-template-columns:minmax(0,1fr) 10px minmax(0,40%)}.sf-ctext{grid-template-columns:minmax(0,1fr) auto minmax(34px,auto);column-gap:5px}.sf-srow,.sf-shead{grid-template-columns:minmax(0,1fr) 6px minmax(0,40%) 6px minmax(0,48px)}.sf-clab{font-size:11.5px}.sf-cnum{font-size:13.5px}.sf-shc b{font-size:10.5px;letter-spacing:0}}
`;
