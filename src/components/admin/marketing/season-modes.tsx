"use client";

import { Fragment, useEffect, useRef, useState } from "react";
import type { createClient } from "@/lib/supabase/client";
import { buildCountsPayload, seasonError } from "@/lib/growth/season";
import { MODE_LABEL, STAGES, STAGE_LABEL, barWidths, parseModes, proofNote, sharePct, type Mode, type SeasonModes as Data, type Stage } from "@/lib/growth/season-modes";
import { fmtPct } from "@/lib/growth/season-spend";
import { rpc } from "./shared";

/**
 * Season Dashboard → "Online vs Offline": for Total Leads, Paid Applications and Enrolments, how many came from online
 * channels (Influencer Marketing, Paid Ads, Other Products, Organic) and how many from offline ones (School Connect,
 * Education Fair, Consultant, Other Offline), with the split per channel under it.
 * Data: growth_season_modes (migration 0226) — admin only, checked in the database, the same students as the three
 * cards, so each stage adds up to its card. Offline = an offline source (UTM), or a BDM coupon / Elevate payment.
 * Drawn inline (no chart package), like the donuts above it.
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
const MODES: Mode[] = ["online", "offline"];
const SHORT: Record<Stage, string> = { leads: "Leads", paid: "Paid", enrolled: "Enrolments" };

export function SeasonModes({ sb, from, to, campaignId, off, tick }: Props) {
  const [data, setData] = useState<Data | null>(null);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState("");
  const [retry, setRetry] = useState(0);
  const seq = useRef(0);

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

  const note = data ? proofNote(data.proof) : null;
  const empty = !!data && STAGES.every((s) => data.totals.all[s] === 0);

  return (
    <section className="sm-card" aria-labelledby="sm-title" aria-busy={loading}>
      <div className="sm-head">
        <div>
          <h2 id="sm-title" className="sm-title">Online vs Offline</h2>
          <p className="sm-sub">Leads, paid applications and enrolments from online and offline channels. Each row adds up to its card above.</p>
        </div>
        <div className="sm-legend" aria-hidden="true">
          <span><i className="sm-dot sm-online" />Online</span>
          <span><i className="sm-dot sm-offline" />Offline</span>
        </div>
      </div>

      {err ? (
        <div className="mk-err sd-err" role="alert">
          <span>{err}</span>
          <button className="mk-btn" onClick={() => setRetry((t) => t + 1)}>Try again</button>
        </div>
      ) : loading && !data ? (
        <div className="sm-mid"><span className="sd-spin" style={{ width: 16, height: 16 }} aria-hidden="true" />Loading online vs offline…</div>
      ) : !data || empty ? (
        <div className="sm-mid">No leads, paid applications or enrolments in this window.</div>
      ) : (
        <div className={loading ? "sm-dim" : undefined}>
          <div className="sm-bars">
            {STAGES.map((s) => <StageBar key={s} stage={s} data={data} />)}
          </div>

          <div className="sm-scroll">
            <table className="sm-table">
              <caption className="sm-cap">Channels inside Online and Offline</caption>
              <thead>
                <tr>
                  <th scope="col">Channel</th>
                  {STAGES.map((s) => <th key={s} scope="col" className="sm-num">{SHORT[s]}</th>)}
                </tr>
              </thead>
              <tbody>
                {MODES.map((m) => (
                  <Fragment key={m}>
                    <tr className="sm-group">
                      <th scope="row"><span className="sm-gl"><i className={`sm-dot sm-${m}`} />{MODE_LABEL[m]}</span></th>
                      {STAGES.map((s) => (
                        <td key={s} className="sm-num">
                          {fmt(data.totals[m][s])}<small>{fmtPct(sharePct(data.totals[m][s], data.totals.all[s]))}</small>
                        </td>
                      ))}
                    </tr>
                    {data.buckets.filter((b) => b.mode === m).map((b) => (
                      <tr key={b.key}>
                        <th scope="row" className="sm-ch" title={b.hint}>{b.label}{b.hint && <small>{b.hint}</small>}</th>
                        {STAGES.map((s) => <td key={s} className={`sm-num${b[s] === 0 ? " sm-zero" : ""}`}>{fmt(b[s])}</td>)}
                      </tr>
                    ))}
                  </Fragment>
                ))}
              </tbody>
            </table>
          </div>

          <p className="sm-note" role="note">
            Offline = the student&apos;s source (UTM) is School Connect, Education Fair, Consultant or the offline brochure, or they paid with a BDM coupon / through Elevate. Everything else is Online.
            {note && <> {note}</>}
          </p>
        </div>
      )}
      <style>{SM_CSS}</style>
    </section>
  );
}

function StageBar({ stage, data }: { stage: Stage; data: Data }) {
  const on = data.totals.online[stage];
  const offl = data.totals.offline[stage];
  const total = data.totals.all[stage];
  const w = barWidths(on, offl);
  const label = `${STAGE_LABEL[stage]}: ${fmt(total)}. Online ${fmt(on)} (${fmtPct(sharePct(on, total))}), Offline ${fmt(offl)} (${fmtPct(sharePct(offl, total))})`;
  return (
    <div className="sm-stage" role="img" aria-label={label}>
      <div className="sm-sl"><span>{STAGE_LABEL[stage]}</span><b>{fmt(total)}</b></div>
      <div className="sm-vals">
        <span className="sm-v sm-von"><b>{fmt(on)}</b> online · {fmtPct(sharePct(on, total))}</span>
        <span className="sm-v sm-voff">{fmtPct(sharePct(offl, total))} · offline <b>{fmt(offl)}</b></span>
      </div>
      <div className="sm-track">
        {w && w.online > 0 && <span className="sm-seg sm-online" style={{ width: `${w.online}%` }} title={`Online: ${fmt(on)}`} />}
        {w && w.offline > 0 && <span className="sm-seg sm-offline" style={{ width: `${w.offline}%` }} title={`Offline: ${fmt(offl)}`} />}
      </div>
    </div>
  );
}

const SM_CSS = `
.sm-card{display:flex;flex-direction:column;gap:16px;background:var(--panel);backdrop-filter:blur(12px);-webkit-backdrop-filter:blur(12px);border:1px solid var(--line);border-radius:16px;padding:16px;min-width:0}
.sm-head{display:flex;flex-wrap:wrap;align-items:flex-start;justify-content:space-between;gap:8px 16px}
.sm-title{margin:0;font-family:var(--mk-head);font-weight:700;font-size:18px;line-height:1.3;letter-spacing:-.01em;color:var(--ink)}
.sm-sub{margin:4px 0 0;font-size:12.5px;line-height:1.5;color:var(--mut)}
.sm-legend{display:flex;gap:14px;font-size:12px;font-weight:600;color:var(--mut);white-space:nowrap}
.sm-legend span{display:inline-flex;align-items:center;gap:6px}
.sm-dot{display:inline-block;width:10px;height:10px;border-radius:3px;flex-shrink:0}
.sm-online{background:#60a5fa}
.sm-offline{background:#fb923c}
.sm-mid{display:flex;align-items:center;justify-content:center;gap:10px;min-height:160px;font-size:13px;color:var(--mut);text-align:center}
.sm-dim{opacity:.55;transition:opacity .15s}
.sm-bars{display:flex;flex-direction:column;gap:18px}
.sm-stage{display:grid;grid-template-columns:minmax(0,1fr);gap:6px;min-width:0}
.sm-sl{display:flex;align-items:baseline;gap:8px;font-size:11px;font-weight:700;letter-spacing:.12em;text-transform:uppercase;color:var(--mut)}
.sm-sl b{font-size:14px;letter-spacing:0;color:var(--ink);font-variant-numeric:tabular-nums}
.sm-vals{display:flex;justify-content:space-between;gap:12px;font-size:12.5px;color:var(--mut);font-variant-numeric:tabular-nums}
.sm-v b{font-size:15px;font-weight:800}
.sm-von b{color:#60a5fa}
.sm-voff{text-align:right}
.sm-voff b{color:#fb923c}
.sm-track{display:flex;gap:3px;height:16px;border-radius:999px;background:rgba(130,150,255,.08);overflow:hidden}
.sm-seg{display:block;height:100%;min-width:0;transition:width .25s cubic-bezier(.4,0,.2,1)}
.sm-scroll{overflow-x:auto;margin-top:20px}
.sm-table{width:100%;border-collapse:collapse;font-size:13px;color:var(--ink)}
.sm-cap{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);white-space:nowrap}
.sm-table th,.sm-table td{padding:8px 10px;text-align:left;border-bottom:1px solid var(--line);font-weight:500}
.sm-table thead th{font-size:10.5px;font-weight:700;letter-spacing:.12em;text-transform:uppercase;color:var(--mut)}
.sm-table .sm-num{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}
.sm-group th,.sm-group td{font-weight:800;background:rgba(130,150,255,.05)}
.sm-gl{display:inline-flex;align-items:center;gap:8px}
.sm-group td small{margin-left:8px;font-size:11.5px;font-weight:600;color:var(--mut)}
.sm-ch{padding-left:28px !important}
.sm-ch small{display:block;font-size:11px;font-weight:500;color:var(--mut2);line-height:1.4}
.sm-zero{color:var(--mut2)}
.sm-note{margin:14px 0 0;font-size:11.5px;line-height:1.5;color:var(--mut2)}
@media (min-width:768px){.sm-card{padding:24px}.sm-stage{grid-template-columns:190px minmax(0,1fr);grid-template-areas:"l v" "l t";column-gap:20px;align-items:center}.sm-sl{grid-area:l;flex-direction:column;align-items:flex-start;gap:2px}.sm-sl b{font-size:22px}.sm-vals{grid-area:v}.sm-track{grid-area:t}}
@media (max-width:480px){.sm-table th,.sm-table td{padding:7px 6px}.sm-ch{padding-left:18px !important}.sm-group td small{display:block;margin-left:0}}
`;
