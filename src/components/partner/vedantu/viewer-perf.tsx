"use client";

import { useMemo, useRef, useState, type CSSProperties } from "react";
import type { VdRow } from "@/lib/growth/vedantu";
import {
  anyPerfFilter, filterPerfRows, fmtCount, fmtPct, fmtShortInr, NO_PERF_FILTER, perfKpis, perfOptions, rangeError, type PerfFilter,
} from "@/lib/growth/vedantu-perf";
import { Icon, type IconName } from "@/components/admin/marketing/consultants/icons";
import { useFitText } from "@/components/admin/marketing/vedantu/fit-text";

/**
 * Vedantu dashboard → Performance, READ ONLY (migration 0264). The same cards and filters as the admin Vedantu
 * Performance, worked out by the same helpers (lib/growth/vedantu-perf.ts) from the same rows as the Listing.
 * No drill: the cards show counts only, never the people behind them (no names, emails or phones), and no download.
 */
const OR = "#F97D03", PK = "#E80074", CY = "#00CFE5", LV = "#8A18FF";

export function ViewerPerformance({ rows }: { rows: VdRow[] | null }) {
  const [f, setF] = useState<PerfFilter>(NO_PERF_FILTER);
  const all = useMemo(() => rows ?? [], [rows]);
  const badRange = rangeError(f);
  const filtered = useMemo(() => (badRange ? [] : filterPerfRows(all, f)), [all, f, badRange]);
  const k = useMemo(() => perfKpis(filtered), [filtered]);
  const campaigns = useMemo(() => perfOptions(all, "campaign"), [all]);
  const channels = useMemo(() => perfOptions(all, "channel"), [all]);
  const ld = rows === null;
  const set = (patch: Partial<PerfFilter>) => setF((x) => ({ ...x, ...patch }));

  return (
    <div className="vcn-page">
      <div className="vcn-head">
        <div>
          <h1 className="vcn-h1 vvp-h1">Vedantu Performance</h1>
          <p className="vcn-sub">{ld ? "Loading…" : `${all.length.toLocaleString("en-IN")} videos · UTM-attributed · view only`}</p>
        </div>
      </div>

      <div className="vvp-bar" role="search">
        <div className="vvp-bar-in">
          <div className="vvp-f">
            <label htmlFor="vvw-from">From</label>
            <div className="vvp-date"><Icon n="calendar" size="s" />
              <input id="vvw-from" className="vcn-in" type="date" value={f.from} max={f.to || undefined} onChange={(e) => set({ from: e.target.value })} />
            </div>
          </div>
          <div className="vvp-f">
            <label htmlFor="vvw-to">To</label>
            <div className="vvp-date"><Icon n="calendar" size="s" />
              <input id="vvw-to" className="vcn-in" type="date" value={f.to} min={f.from || undefined} onChange={(e) => set({ to: e.target.value })} />
            </div>
          </div>
          <div className="vvp-f">
            <label htmlFor="vvw-cp">Campaign</label>
            <select id="vvw-cp" className="vcn-sel cp" value={f.campaign} onChange={(e) => set({ campaign: e.target.value })}>
              <option value="">All campaigns</option>{campaigns.map((c) => <option key={c} value={c}>{c}</option>)}
            </select>
          </div>
          <div className="vvp-f">
            <label htmlFor="vvw-ch">Channel</label>
            <select id="vvw-ch" className="vcn-sel ch" value={f.channel} onChange={(e) => set({ channel: e.target.value })}>
              <option value="">All channels</option>{channels.map((c) => <option key={c} value={c}>{c}</option>)}
            </select>
          </div>
          {anyPerfFilter(f) && <button type="button" className="vcn-sbtn" onClick={() => setF(NO_PERF_FILTER)}><Icon n="x" size="s" /> Clear</button>}
          <div className="vvp-n" aria-live="polite">{ld ? "…" : `${filtered.length.toLocaleString("en-IN")} of ${all.length.toLocaleString("en-IN")} videos`}</div>
          {badRange && <p className="vvp-rerr" role="alert">{badRange}</p>}
        </div>
      </div>

      <div className="vvp-k6" aria-busy={ld}>
        <Card label="Total unique videos" v={ld ? null : fmtCount(k.uniqueVideos)} color={OR} icon="video" />
        <Card label="Total UTM" v={ld ? null : fmtCount(k.uniqueUtms)} color={PK} icon="link" />
        <Card label="Total views" v={ld ? null : fmtCount(k.totalViews)} color={CY} icon="eye" />
        <Card label="Total spend" sub="Video Spend + CPA × Payments, till today" v={ld ? null : fmtShortInr(k.totalSpend)} color={LV} icon="wallet" />
        <Card label="CPL" sub="Cost per lead" v={ld ? null : fmtShortInr(k.cpl)} color={PK} />
        <Card label="CPP" sub="Cost per payment" v={ld ? null : fmtShortInr(k.cpp)} color={LV} />
      </div>

      <div className="vvp-k4" aria-busy={ld}>
        <Dual label="Leads" icon="users"
          left={{ sub: "In window", v: ld ? null : fmtCount(k.leadsWin), color: OR }}
          right={{ sub: "All time", v: ld ? null : fmtCount(k.leadsAll), color: PK }} />
        <Dual label="Payments" icon="card"
          left={{ sub: "In window", v: ld ? null : fmtCount(k.payWin), color: LV }}
          right={{ sub: "All time", v: ld ? null : fmtCount(k.payAll), color: CY }} />
        <Card label="Enrolments" sub="All time" v={ld ? null : fmtCount(k.enrollments)} color={PK} icon="grad" />
        <Card label="L2P" sub="Lead to payment" v={ld ? null : fmtPct(k.l2p)} color={OR} icon="trend" />
      </div>

      {!ld && filtered.length === 0 && !badRange && (
        <div className="vvp-empty">
          {all.length === 0 ? "No Vedantu videos yet." : "No videos match current filters."}
          <span>{all.length === 0 ? "They appear here as soon as Vedam adds them." : "Adjust the filters above."}</span>
        </div>
      )}
    </div>
  );
}

function Value({ v, color }: { v: string | null; color: string }) {
  const ref = useRef<HTMLDivElement>(null);
  useFitText(ref, v);
  return <div ref={ref} className={`vvp-v${v === null ? " ld" : ""}`} style={{ color: v === null ? undefined : color }} title={v ?? undefined}>{v ?? "…"}</div>;
}

function Card({ label, sub, v, color, icon }: { label: string; sub?: string; v: string | null; color: string; icon?: IconName }) {
  return (
    <div className="vvp-c" style={{ ["--k" as string]: color } as CSSProperties}>
      <div className="vvp-h"><span className="vvp-l">{label}</span>{icon && <Icon n={icon} size="s" />}</div>
      <Value v={v} color={color} />
      {sub && <div className="vvp-s">{sub}</div>}
    </div>
  );
}

type Side = { sub: string; v: string | null; color: string };
function Dual({ label, icon, left, right }: { label: string; icon: IconName; left: Side; right: Side }) {
  return (
    <div className="vvp-c" style={{ ["--k" as string]: left.color, ["--k2" as string]: right.color } as CSSProperties}>
      <div className="vvp-h"><span className="vvp-l">{label}</span><Icon n={icon} size="s" /></div>
      <div className="vvp-two">
        {[left, right].map((s) => (
          <div key={s.sub} className="vvp-half"><div className="vvp-sl">{s.sub}</div><Value v={s.v} color={s.color} /></div>
        ))}
      </div>
    </div>
  );
}
