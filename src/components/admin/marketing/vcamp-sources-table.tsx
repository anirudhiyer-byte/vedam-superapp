"use client";

import { useEffect, useState } from "react";
import { buildReportPayload, vcampError } from "@/lib/growth/vcamp";
import { parseSources, rowCells, totalCells, windowLine, SOURCE_COLUMNS, type SourceCells, type Sources } from "@/lib/growth/vcamp-sources";
import { rpc } from "./shared";

/**
 * Growth → Overview → VSAT Online Acq Report → "Source-wise performance (online)" (migration 0265).
 * The ONLINE students the report above counts, split into one source row each, with the spend the app already stores.
 * Every number comes from growth_vcamp_sources (admin / growth only, checked in the database; counts and amounts only).
 * This file only asks for the same campaign as the report, divides (lib/growth/vcamp-sources.ts) and draws.
 * It uses the report's own look (vcr- classes, staging palette); the table scrolls inside its box and the first
 * column stays in view, so the page never scrolls sideways (375px).
 */
type Client = Parameters<typeof rpc>[0];

const CELLS: (keyof SourceCells)[] = ["totalLeads", "mql", "leads", "paid", "l2p", "enrolled", "spend", "cpl", "cpp", "cac"];

export function VcampSourcesTable({ sb, campaignId, reload }: { sb: Client; campaignId: string; reload: number }) {
  const [data, setData] = useState<Sources | null>(null);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState("");
  const [tick, setTick] = useState(0);

  // same campaign as the report (no id → the database's default campaign); old numbers stay, dimmed, until the new ones arrive
  useEffect(() => {
    let on = true;
    setLoading(true);
    setErr("");
    void rpc<unknown>(sb, "growth_vcamp_sources", buildReportPayload(campaignId)).then((r) => {
      if (!on) return;
      setLoading(false);
      if (r.error) { setErr(vcampError(r.code)); return; }
      const parsed = parseSources(r.data);
      if (!parsed) { setErr(vcampError(null)); return; }
      setData(parsed);
    });
    return () => { on = false; };
  }, [sb, campaignId, reload, tick]);

  const w = data?.window ?? null;
  const rows = data?.rows ?? [];

  return (
    <section className="vcr-mx vcr-src" aria-label="Source-wise performance (online)">
      <style>{SRC_CSS}</style>
      <span className="vcr-mline" aria-hidden="true" />
      <div className="vcr-mh">
        <h2 className="vcr-mn">Source-wise performance (online)</h2>
        <p className="vcr-md">
          {w ? windowLine(w) : loading && !data ? "Loading…" : "—"}
          {loading && data && <span className="vcr-src-busy" role="status"><span className="vcr-spin" aria-hidden="true" />Loading…</span>}
        </p>
      </div>

      {err && (
        <div className="mk-err vcr-err vcr-src-err" role="alert">
          <span>{err}</span>
          <button className="mk-btn" onClick={() => setTick((t) => t + 1)}>Try again</button>
        </div>
      )}

      {!data && loading ? (
        <div className="vcr-src-msg" role="status"><span className="vcr-spin" aria-hidden="true" /> Loading the source table…</div>
      ) : !data ? null : !w ? (
        <div className="vcr-src-msg"><p>This campaign has no dates, so there is no source table.</p></div>
      ) : !w.open ? (
        <div className="vcr-src-msg"><p>This campaign has not started yet.</p></div>
      ) : rows.length === 0 || !data.total ? (
        <div className="vcr-src-msg"><p>No sources to show for this campaign.</p></div>
      ) : (
        <div className={loading ? "vcr-dim" : undefined} aria-busy={loading}>
          <div className="vcr-scroll">
            <table className="vcr-st">
              <thead>
                <tr>{SOURCE_COLUMNS.map((c) => <th key={c} scope="col">{c}</th>)}</tr>
              </thead>
              <tbody>
                {rows.map((r) => <Line key={r.key} c={rowCells(r)} />)}
              </tbody>
              <tfoot>
                <Line c={totalCells(data.total)} />
              </tfoot>
            </table>
          </div>
          <p className="vcr-src-note">
            Online students only. Leads are placed by the lead&apos;s source, Paid and Enrolled by the application&apos;s source, so a
            row&apos;s L2P% is not a strict conversion. “—” under Spend means the app stores no spend for that source. The Total
            row&apos;s CPL / CPP / CAC use only the rows that have a spend. Total Leads / MQL Leads are product sign-ups in the window.
          </p>
        </div>
      )}
    </section>
  );
}

function Line({ c }: { c: SourceCells }) {
  return (
    <tr>
      <th scope="row">{c.source}</th>
      {CELLS.map((k) => <td key={k}>{c[k]}</td>)}
    </tr>
  );
}

// the report's own tokens (see VCR_CSS in vcamp-panel.tsx); only the compact 11-column table is new
const SRC_CSS = `
.vcr-src .vcr-md{display:flex;flex-wrap:wrap;align-items:center;gap:6px 12px}
.vcr-src-busy{display:inline-flex;align-items:center;gap:8px;font-size:12px}
.vcr-src-err{margin:16px 20px 0}
.vcr-src-msg{display:flex;align-items:center;justify-content:center;gap:10px;padding:28px 20px;text-align:center;color:var(--mut);font-size:15px;font-weight:600}
.vcr-src-msg p{margin:0}
.vcr-st{width:100%;border-collapse:separate;border-spacing:0;font-variant-numeric:tabular-nums}
.vcr-st th,.vcr-st td{padding:10px 14px;text-align:right;white-space:nowrap;border-bottom:1px solid rgba(130,150,255,.16)}
.vcr-st thead th{font-size:11px;font-weight:700;letter-spacing:.1em;text-transform:uppercase;color:var(--mut);background:var(--bg2,#0b0823)}
.vcr-st td{font-size:14px;font-weight:500;color:var(--mk-soft)}
.vcr-st tbody th,.vcr-st tfoot th{font-size:14px;font-weight:600;color:var(--ink)}
/* first column: left aligned and kept in view while the table scrolls sideways (needs a solid background) */
.vcr-st th:first-child{position:sticky;left:0;z-index:1;text-align:left;padding-left:20px;background:var(--bg2,#0b0823);box-shadow:1px 0 0 rgba(130,150,255,.16)}
.vcr-st td:last-child,.vcr-st thead th:last-child{padding-right:20px}
.vcr-st tbody tr:hover td{color:var(--ink)}
.vcr-st tfoot th,.vcr-st tfoot td{border-bottom:0;border-top:1px solid rgba(251,146,60,.45);font-weight:800;color:var(--ink);background:rgba(251,146,60,.16)}
.vcr-st tfoot th:first-child{background:linear-gradient(rgba(251,146,60,.16),rgba(251,146,60,.16)),var(--bg2,#0b0823)}
.vcr-src-note{margin:0;padding:12px 20px 16px;font-size:12px;line-height:1.6;color:var(--mut);border-top:1px solid rgba(130,150,255,.16)}
@media (max-width:760px){.vcr-st th,.vcr-st td{padding:9px 10px;font-size:13px}.vcr-st th:first-child{padding-left:16px;max-width:150px;white-space:normal}.vcr-src-note{padding:12px 16px 14px}}
`;
