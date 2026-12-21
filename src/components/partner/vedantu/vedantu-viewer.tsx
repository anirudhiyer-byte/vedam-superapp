"use client";

import { useCallback, useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { parseViewerList, viewerError, type ViewerList } from "@/lib/growth/vedantu-viewer";
import { PERF_CSS } from "@/components/admin/marketing/consultants/perf-css";
import { VP_CSS } from "@/components/admin/marketing/vedantu/perf-css";
import { VD_CSS } from "@/components/admin/marketing/vedantu/vd-css";
import { Icon } from "@/components/admin/marketing/consultants/icons";
import { ViewerListing } from "./viewer-listing";
import { ViewerPerformance } from "./viewer-perf";

/**
 * The Vedantu dashboard at /partner/vedantu (migration 0264): Listing + Performance, view only, for the one Vedantu
 * person with the vedantu_viewer role (admins may open it too, to see what Vedantu sees).
 *
 * One call to growth_vd_viewer_list feeds both tabs (the cards are added up in the browser by the admin screens' own
 * helpers), so switching tabs costs nothing and every open is one log row. The database decides who may look and which
 * fields leave it; this page only draws them. Nothing here writes, downloads or opens a person's details.
 */
type Tab = "listing" | "perf";

const VVW_CSS = `
.vcn.vvw{height:auto;min-height:100vh;overflow:visible}
.vcn .vvw-top{position:sticky;top:0;z-index:5;display:flex;flex-wrap:wrap;align-items:center;gap:10px 16px;padding:12px 20px;
  background:#06031acc;backdrop-filter:blur(10px);border-bottom:1px solid var(--bd)}
.vcn .vvw-brand{display:flex;flex-direction:column;line-height:1.2;margin-right:auto}
.vcn .vvw-brand b{font-family:var(--h);font-size:17px;font-weight:600}
.vcn .vvw-brand small{font-size:12px;color:var(--fg60)}
.vcn .vvw-top .vcn-tabs{margin:0;border:0}
.vcn .vvw-acts{display:flex;gap:8px}
.vcn .vvw-err{margin:16px 20px 0}
`;

export function VedantuViewer() {
  const [sb] = useState(() => createClient());
  const [tab, setTab] = useState<Tab>("listing");
  const [data, setData] = useState<ViewerList | null>(null);
  const [err, setErr] = useState("");
  const [busy, setBusy] = useState(true);

  const load = useCallback(async () => {
    setBusy(true); setErr("");
    try {
      const { data: raw, error } = await sb.rpc("growth_vd_viewer_list", { p: {} });
      if (error) { setErr(viewerError(error.message)); return; }
      const v = parseViewerList(raw);
      if (!v) { setErr(viewerError(null)); return; }
      setData(v);
    } catch {
      setErr(viewerError("NETWORK"));
    } finally {
      setBusy(false);
    }
  }, [sb]);
  useEffect(() => { void load(); }, [load]);

  async function signOut() {
    await sb.auth.signOut();
    window.location.assign("/login");
  }

  return (
    <div className="vcn vvw">
      <style>{VD_CSS + PERF_CSS.replace(/#f97d03/gi, "#E80074") + VP_CSS + VVW_CSS}</style>
      <header className="vvw-top">
        <div className="vvw-brand"><b>Vedantu Dashboard</b><small>Vedam One · view only</small></div>
        <div className="vcn-tabs" role="tablist" aria-label="Vedantu dashboard">
          {(["listing", "perf"] as const).map((t) => (
            <button key={t} type="button" role="tab" className="vcn-tab" aria-selected={tab === t} onClick={() => setTab(t)}>
              {t === "listing" ? "Listing" : "Performance"}
            </button>
          ))}
        </div>
        <div className="vvw-acts">
          <button type="button" className="vcn-tb" onClick={() => void load()} disabled={busy}>
            <Icon n={busy ? "loader" : "refresh"} spin={busy} size="s" /> Refresh
          </button>
          <button type="button" className="vcn-tb" onClick={() => void signOut()}>Sign out</button>
        </div>
      </header>

      {err && (
        <div className="vcn-banner err vvw-err" role="alert"><Icon n="alert" /><div>{err}</div>
          <button type="button" className="vcn-sbtn" onClick={() => void load()} disabled={busy}><Icon n="refresh" size="s" /> Try again</button>
        </div>
      )}

      {tab === "perf"
        ? <ViewerPerformance rows={data?.rows ?? null} />
        : <ViewerListing rows={data?.rows ?? null} columns={data?.columns ?? []} loading={busy} />}
    </div>
  );
}
