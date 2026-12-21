"use client";

import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import {
  anyFilter, cellText, comparison, filterRows, fmtInr, fmtInt, kpis, nextSort, NO_FILTERS, optionsOf, serialsOf, sortRows, valueOf,
  VIEW_COMPARISON, type Filters, type Sort, type VdColumn, type VdRow,
} from "@/lib/growth/vedantu";
import { Icon } from "@/components/admin/marketing/consultants/icons";
import { useFitText } from "@/components/admin/marketing/vedantu/fit-text";

/**
 * Vedantu dashboard → Listing, READ ONLY (migration 0264). The same table, filters and cards as the admin Vedantu
 * Listing, worked out by the same helpers (lib/growth/vedantu.ts), without anything that changes data: no Add Row,
 * no CSV upload or download, no column menu, no drag, no row selection, no Edit / Delete, no Trash.
 * Rows and columns come from growth_vd_viewer_list (no Notes, no added columns).
 */
const SIZES = [10, 50, 100] as const;

export function ViewerListing({ rows, columns, loading }: { rows: VdRow[] | null; columns: VdColumn[]; loading: boolean }) {
  const [f, setF] = useState<Filters>(NO_FILTERS);
  const [sort, setSort] = useState<Sort>(null);
  const [size, setSize] = useState<(typeof SIZES)[number]>(50);
  const [page, setPage] = useState(0);

  const all = useMemo(() => rows ?? [], [rows]);
  const serials = useMemo(() => serialsOf(all), [all]);
  const filtered = useMemo(() => sortRows(filterRows(all, f), sort, serials), [all, f, serials, sort]);
  const k = useMemo(() => kpis(filtered), [filtered]);
  // View Comparison: worked out on screen, right after Actual Views (as the admin Listing)
  const shown = useMemo(() => {
    const vc: VdColumn = { key: VIEW_COMPARISON, label: "View Comparison", type: "computed", required: false, standard: true, hidden: false };
    const i = columns.findIndex((c) => c.key === "actual_views");
    return i < 0 ? columns : [...columns.slice(0, i + 1), vc, ...columns.slice(i + 1)];
  }, [columns]);
  const pages = Math.max(1, Math.ceil(filtered.length / size));
  const safePage = Math.min(page, pages - 1);
  const pageRows = filtered.slice(safePage * size, (safePage + 1) * size);
  const campaignOpts = useMemo(() => optionsOf(all, "campaign"), [all]);
  const channelOpts = useMemo(() => optionsOf(all, "channel"), [all]);
  useEffect(() => setPage(0), [f, sort, size]);
  const first = rows === null && loading;
  const span = shown.length || 18;

  return (
    <div className="vcn-page">
      <div className="vcn-head">
        <div>
          <h1 className="vcn-h1">Vedantu Listing</h1>
          <p className="vcn-sub">{columns.length} columns · {filtered.length} {filtered.length === 1 ? "row" : "rows"} · view only</p>
        </div>
      </div>

      <div className="vcn-top">
        <div className="vcn-filters vvd-filters" role="search">
          <div className="vcn-search">
            <Icon n="search" />
            <input className="vcn-in" type="search" placeholder="Search channel, campaign, UTM, live link… (comma for multiple)" aria-label="Search channel, campaign, UTM, live link"
              value={f.q} onChange={(e) => setF((x) => ({ ...x, q: e.target.value }))} maxLength={500} />
          </div>
          {campaignOpts.length > 0 && (
            <select className="vcn-sel" aria-label="Campaign" value={f.campaign} onChange={(e) => setF((x) => ({ ...x, campaign: e.target.value }))}>
              <option value="">All campaigns</option>{campaignOpts.map((o) => <option key={o} value={o}>{o}</option>)}
            </select>
          )}
          {channelOpts.length > 0 && (
            <select className="vcn-sel" aria-label="Channel" value={f.channel} onChange={(e) => setF((x) => ({ ...x, channel: e.target.value }))}>
              <option value="">All channels</option>{channelOpts.map((o) => <option key={o} value={o}>{o}</option>)}
            </select>
          )}
          {anyFilter(f) && <button type="button" className="vcn-sbtn" onClick={() => setF(NO_FILTERS)}><Icon n="x" size="s" /> Clear</button>}
        </div>

        <div className="vcn-kpis vvd-kpis" aria-busy={first}>
          <Kpi label="Posts live" color="var(--a)" v={first ? null : fmtInt(k.postsLive)} />
          <Kpi label="Total spend" color="var(--pink)" v={first ? null : fmtInr(k.totalSpend)} />
          <Kpi label="Video spend" color="var(--cy)" v={first ? null : fmtInr(k.videoSpend)} />
          <Kpi label="Total CPA spend" color="#f97d03" v={first ? null : fmtInr(k.totalCpaSpend)} />
          <Kpi label="Total views" color="var(--lv)" v={first ? null : fmtInt(k.totalViews)} />
        </div>
      </div>

      <div className="vcn-card">
        <div className="vcn-scroll">
          <table className="vcn-t" aria-label="Vedantu rows" aria-busy={loading}>
            <thead>
              <tr>
                {shown.map((c) => <HeadCell key={c.key} c={c} sort={sort} onSort={() => setSort((s) => nextSort(s, c.key))} />)}
              </tr>
            </thead>
            <tbody>
              {first && [0, 1, 2, 3, 4].map((i) => (
                <tr key={i} className="vcn-skel" aria-hidden="true"><td colSpan={span}><i style={{ width: `${90 - i * 9}%` }} /></td></tr>
              ))}
              {rows !== null && all.length === 0 && (
                <tr><td className="msg" colSpan={span}><div className="vcn-empty"><b>No Vedantu videos yet.</b><span>They appear here as soon as Vedam adds them.</span></div></td></tr>
              )}
              {rows !== null && all.length > 0 && filtered.length === 0 && (
                <tr><td className="msg" colSpan={span}>
                  <div className="vcn-empty"><b>No rows match these filters.</b><span>Change the search or the filters, or clear them.</span>
                    <button type="button" className="vcn-b" style={{ marginTop: 14 }} onClick={() => setF(NO_FILTERS)}><Icon n="x" size="s" /> Clear filters</button></div>
                </td></tr>
              )}
              {pageRows.map((r) => (
                <tr key={r.id}>
                  {shown.map((c) => <td key={c.key}><Cell c={c} r={r} serial={serials.get(r.id)} /></td>)}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {filtered.length > 0 && (
          <div className="vcn-pg">
            <div className="vcn-pg-l">
              <label htmlFor="vvw-ps">Rows per page:</label>
              <select id="vvw-ps" className="vcn-sel" value={size} onChange={(e) => setSize(Number(e.target.value) as (typeof SIZES)[number])}>
                {SIZES.map((s) => <option key={s} value={s}>{s}</option>)}
              </select>
              <span className="vcn-pg-n">Showing {safePage * size + 1}–{Math.min((safePage + 1) * size, filtered.length)} of {filtered.length.toLocaleString("en-IN")}</span>
            </div>
            <div className="vcn-pg-r">
              <button type="button" className="vcn-pb" onClick={() => setPage(0)} disabled={safePage === 0} aria-label="First page"><Icon n="first" size="s" /></button>
              <button type="button" className="vcn-pb" onClick={() => setPage(Math.max(0, safePage - 1))} disabled={safePage === 0} aria-label="Previous page"><Icon n="left" size="s" /></button>
              <span className="vcn-pg-n">Page {safePage + 1} of {pages}</span>
              <button type="button" className="vcn-pb" onClick={() => setPage(Math.min(pages - 1, safePage + 1))} disabled={safePage >= pages - 1} aria-label="Next page"><Icon n="right" size="s" /></button>
              <button type="button" className="vcn-pb" onClick={() => setPage(pages - 1)} disabled={safePage >= pages - 1} aria-label="Last page"><Icon n="last" size="s" /></button>
            </div>
          </div>
        )}
      </div>
    </div>
  );
}

function Kpi({ label, v, color }: { label: string; v: string | null; color: string }) {
  const ref = useRef<HTMLDivElement>(null);
  useFitText(ref, v);
  return (
    <div className="vcn-kpi" style={{ ["--k" as string]: color }}>
      <div className="vcn-kpi-l">{label}</div>
      <div ref={ref} className={`vcn-kpi-v${v === null ? " ld" : ""}`} title={v ?? undefined}>{v ?? "…"}</div>
    </div>
  );
}

/** Header: the label and a sort button (none → ascending → descending → none). No menu, no drag. */
function HeadCell({ c, sort, onSort }: { c: VdColumn; sort: Sort; onSort: () => void }) {
  const on = sort?.key === c.key;
  const title = on ? (sort!.dir === "asc" ? "Sorted ascending — click for descending" : "Sorted descending — click to clear sort") : "Click to sort ascending";
  return (
    <th scope="col" aria-sort={on ? (sort!.dir === "asc" ? "ascending" : "descending") : "none"}>
      <div className="vcn-th">
        <span>{c.label}</span>
        <button type="button" className={`vcn-hb${on ? " on" : ""}`} onClick={onSort} title={title} aria-label={`${c.label}: ${title}`}>
          <Icon n={on ? (sort!.dir === "asc" ? "up" : "down") : "updown"} size={on ? "s" : "xs"} />
        </button>
      </div>
    </th>
  );
}

const safeHref = (v: string) => (/^https?:\/\//i.test(v) ? v : null);

function Cell({ c, r, serial }: { c: VdColumn; r: VdRow; serial?: number }): ReactNode {
  if (c.key === VIEW_COMPARISON) return <ViewComparison r={r} />;
  const v = valueOf(r, c.key, serial);
  if (c.key === "leads" || c.key === "payments" || c.key === "enrollments") {
    if (r.utm_link?.trim()) return <span className="vcn-via"><span className="vcn-num">{Number(v ?? 0).toLocaleString("en-IN")}</span><small>via UTM</small></span>;
  }
  if (v === null || v === "") return <span className="vcn-dash">—</span>;
  if (c.key === "utm_link") return <span className="vcn-utm">{String(v)}</span>;
  if (c.type === "url") {
    const href = safeHref(String(v));
    if (!href) return <span>{String(v)}</span>;
    return <a className="vcn-url" href={href} target="_blank" rel="noopener noreferrer nofollow" title={href}><span>{href}</span><Icon n="ext" size="xs" /></a>;
  }
  if (c.type === "number" || c.type === "computed") return <span className="vcn-num">{cellText(c, v)}</span>;
  return <span>{cellText(c, v)}</span>;
}

/** Nothing expected or nothing counted yet → "—" (the admin hint "fill expected" is for the Vedam team); else the % and the difference. */
function ViewComparison({ r }: { r: VdRow }) {
  const c = comparison(r);
  if (c.kind !== "ok") return <span className="vcn-dash">—</span>;
  const up = c.abs >= 0;
  const abs = `${up ? "+" : "−"}${Math.abs(Math.round(c.abs)).toLocaleString("en-IN")}`;
  return (
    <span className={`vvd-vc ${up ? "up" : "dn"}`} title={`${abs} views against expected`}>
      <b>{up ? "▲" : "▼"} {Math.abs(c.pct).toFixed(1)}%</b><small>{abs}</small>
    </span>
  );
}
