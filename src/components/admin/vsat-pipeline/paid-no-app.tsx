"use client";
import { useEffect, useMemo, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { cx, vx } from "@/components/admin/ui/vx";
import { errorText } from "@/lib/vsat/pipeline";
import {
  PNA_CAMPUSES, PNA_CAMPUS_LABEL, PNA_VIAS, PNA_VIA_LABEL, pnaCsv, pnaDate, pnaOptions, pnaRequest,
  type PnaResult, type PnaRow,
} from "@/lib/vsat/paid-no-app";
import { FacetPick } from "./facet-pick";

/**
 * VSAT Applications → "Paid, no application" (0267). Students who paid the VSAT fee but never opened an application
 * (mostly Elevate / offline pushes), so they have no row on VSAT Applications. Admin / admissions only: the database
 * checks role and campus on every call (vsat_paid_no_app_list / vsat_paid_no_app_export); this page only shows it.
 * Read-only: nobody's data changes here. Export CSV writes one audit row, like every other export.
 */

const PAGE = 50;
const ghost = cx(vx.btn, vx.secondary);
const STICKY_BG = "bg-[#100d2a]";
const HEADS = ["Student", "Mobile", "Email", "City / State", "School", "BDM", "Campus", "Source", "Paid via", "Paid on", "Days"];

/** The count on the button that opens this view (one tiny request; null until it answers or when it fails). */
export function usePaidNoAppCount(on: boolean, reload: number): number | null {
  const supabase = useMemo(() => createClient(), []);
  const [n, setN] = useState<number | null>(null);
  useEffect(() => {
    if (!on) return;
    let live = true;
    void supabase.rpc("vsat_paid_no_app_list", { p: { limit: 1 } }).then(({ data, error }) => {
      if (live) setN(error ? null : ((data as PnaResult | null)?.total ?? null));
    });
    return () => { live = false; };
  }, [supabase, on, reload]);
  return n;
}

export function PaidNoApplication({ onBack }: { onBack: () => void }) {
  const supabase = useMemo(() => createClient(), []);
  const [search, setSearch] = useState("");
  const [query, setQuery] = useState("");
  const [campuses, setCampuses] = useState<string[]>([]);
  const [via, setVia] = useState<string[]>([]);
  const [offset, setOffset] = useState(0);
  const [reload, setReload] = useState(0);
  const [data, setData] = useState<PnaResult | null>(null);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState("");

  // typing waits 300 ms before it asks the database
  useEffect(() => {
    const t = setTimeout(() => { setQuery(search); setOffset(0); }, 300);
    return () => clearTimeout(t);
  }, [search]);

  useEffect(() => {
    let live = true;
    setLoading(true);
    void supabase.rpc("vsat_paid_no_app_list", { p: pnaRequest({ search: query, campuses, via, offset, limit: PAGE }) })
      .then(({ data: d, error }) => {
        if (!live) return;
        setLoading(false);
        if (error) { setNotice(errorText(error.message)); setData(null); return; }
        setNotice(""); setData(d as PnaResult);
      });
    return () => { live = false; };
  }, [supabase, query, campuses, via, offset, reload]);

  const campusOpts = useMemo(() => pnaOptions(PNA_CAMPUSES, PNA_CAMPUS_LABEL, data?.facets.campus, campuses), [data, campuses]);
  const viaOpts = useMemo(() => pnaOptions(PNA_VIAS, PNA_VIA_LABEL, data?.facets.via, via), [data, via]);
  const anyFilter = query.trim().length >= 2 || campuses.length > 0 || via.length > 0;
  const total = data?.total ?? 0;
  const rows: PnaRow[] = data?.rows ?? [];

  async function exportCsv() {
    setBusy(true); setNotice("");
    const { data: d, error } = await supabase.rpc("vsat_paid_no_app_export", { p: pnaRequest({ search: query, campuses, via }) });
    setBusy(false);
    if (error) { setNotice(errorText(error.message)); return; }
    const r = d as { total: number; rows: PnaRow[] };
    const blob = new Blob([pnaCsv(r.rows)], { type: "text/csv" });
    const a = document.createElement("a");
    a.href = URL.createObjectURL(blob); a.download = `vsat-paid-no-application-${new Date().toISOString().slice(0, 10)}.csv`; a.click(); URL.revokeObjectURL(a.href);
    setNotice(`Exported ${r.total} student${r.total === 1 ? "" : "s"}.`);
  }
  function clearFilters() { setSearch(""); setQuery(""); setCampuses([]); setVia([]); setOffset(0); }

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center gap-3">
        <button className={cx(vx.btn, vx.ghost, vx.sm)} onClick={onBack}>← Back to applications</button>
        <h2 className="text-lg font-semibold text-vx-ink">Paid, no application</h2>
        <span className="rounded-full border border-vx-line2 px-3 py-1 text-sm tabular-nums text-vx-mut">
          {loading && !data ? "…" : total.toLocaleString("en-IN")} student{total === 1 ? "" : "s"}{anyFilter ? " match" : ""}
        </span>
      </div>
      <p className="max-w-3xl text-sm text-vx-mut">
        These students paid the VSAT fee but never opened an application on Vedam One, so they are not on VSAT Applications.
        Most were added by Elevate (School Connect or an education fair). They can&apos;t book a VSAT until they sign in and start their application.
      </p>

      <div className="flex flex-wrap items-start gap-2">
        <input className={cx(vx.field, "h-10 w-64 sm:w-80")} placeholder="Search name, email or mobile" value={search}
          onChange={(e) => setSearch(e.target.value)} maxLength={100} aria-label="Search students" />
        <FacetPick title="Campus" options={campusOpts} value={campuses} onChange={(v) => { setCampuses(v); setOffset(0); }} />
        <FacetPick title="Paid via" options={viaOpts} value={via} onChange={(v) => { setVia(v); setOffset(0); }} />
        <button className={ghost} onClick={exportCsv} disabled={busy || loading || total === 0}>{busy ? "Exporting…" : "Export CSV"}</button>
        <button className={ghost} onClick={() => setReload((n) => n + 1)}>Refresh</button>
      </div>
      {(anyFilter || notice) && (
        <div className="flex flex-wrap items-center gap-x-4 gap-y-1 text-sm text-vx-mut">
          {anyFilter && <button className="text-xs text-vx-mut underline-offset-2 hover:text-vx-ink hover:underline" onClick={clearFilters}>Clear filters</button>}
          {notice && <span className="text-xs text-vx-mut" role="status">{notice}</span>}
        </div>
      )}

      <div className="overflow-auto rounded-[18px] border border-vx-line bg-white/[0.015] shadow-[inset_0_1px_0_rgba(255,255,255,0.04)]">
        <table className="w-full text-left text-sm">
          <thead className="sticky top-0 z-10 text-[12.5px] text-vx-faint">
            <tr>
              {HEADS.map((h, i) => (
                <th key={h} className={`whitespace-nowrap border-b border-vx-line px-4 py-3 font-medium ${STICKY_BG} ${i === 0 ? "sticky left-0 z-20" : ""}`}>{h}</th>
              ))}
            </tr>
          </thead>
          <tbody>
            {loading && !data && <tr><td colSpan={HEADS.length} className="px-4 py-10 text-center text-vx-faint">Loading…</td></tr>}
            {!loading && rows.length === 0 && (
              <tr><td colSpan={HEADS.length} className="px-4 py-10 text-center text-vx-faint">
                {anyFilter ? "No students match these filters." : "Everyone who paid has an application."}
              </td></tr>
            )}
            {rows.map((r) => (
              <tr key={r.lead_id} className="border-t border-vx-line-soft">
                <td className={`sticky left-0 z-[1] whitespace-nowrap px-4 py-3 font-medium text-vx-ink ${STICKY_BG}`}>{r.name || "—"}</td>
                <td className="whitespace-nowrap px-4 py-3 tabular-nums">{r.mobile || "—"}</td>
                <td className="whitespace-nowrap px-4 py-3">{r.email || "—"}</td>
                <td className="whitespace-nowrap px-4 py-3">{[r.city, r.state].filter(Boolean).join(", ") || "—"}</td>
                <td className="max-w-[16rem] truncate px-4 py-3" title={r.school ?? undefined}>{r.school || "—"}</td>
                <td className="whitespace-nowrap px-4 py-3">{r.bdm || "—"}</td>
                <td className="whitespace-nowrap px-4 py-3">{PNA_CAMPUS_LABEL[r.campus] ?? "—"}</td>
                <td className="whitespace-nowrap px-4 py-3">{r.source || "—"}</td>
                <td className="whitespace-nowrap px-4 py-3">{PNA_VIA_LABEL[r.via] ?? "—"}</td>
                <td className="whitespace-nowrap px-4 py-3">{pnaDate(r.paid_at) || "—"}</td>
                <td className="whitespace-nowrap px-4 py-3 tabular-nums">{r.days ?? "—"}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {data && data.total > PAGE && (
        <div className="flex items-center gap-3 text-sm text-vx-mut">
          <button className={cx(vx.btn, vx.ghost, vx.sm)} disabled={offset === 0} onClick={() => setOffset(Math.max(0, offset - PAGE))}>Previous</button>
          <span>{offset + 1}–{Math.min(offset + PAGE, data.total)} of {data.total}</span>
          <button className={cx(vx.btn, vx.secondary, vx.sm)} disabled={offset + PAGE >= data.total} onClick={() => setOffset(offset + PAGE)}>Next</button>
        </div>
      )}
    </div>
  );
}
