"use client";
import { useCallback, useEffect, useRef, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { cx, vx } from "@/components/admin/ui/vx";
import { canManage, errorText, type VsatRoles } from "@/lib/vsat/pipeline";
import { campusLabel } from "@/lib/vsat/leads-grid";
import { rupees } from "@/lib/vsat/counselling-evaluation";
import {
  LIST_CAP, STATE_LABEL, byCampusRows, byLastDate, byVsatRows, ddmmyyyy, pct1,
  type OfferRow, type OfferState, type OfferTracker as Data,
} from "@/lib/vsat/offer-tracker";
import { RefreshShimmer, useRefreshShimmer } from "@/components/admin/ui/refresh-shimmer";

/**
 * Offer Tracker (0270, owner's request 22 Dec 2026) — the counselling conversion tracker the team kept by hand: offers
 * rolled out, paid (accepted), rejected (lapsed + cancelled) and pending, per last date to accept, per VSAT and per
 * campus, with the ARPU. Read only: every number comes from vsat_offer_tracker (admins and admissions; an admissions
 * member's campus scope applies there).
 */

const STATE_TONE: Record<OfferState, string> = {
  paid: vx.tone.green, payment_started: vx.tone.orange, pending: vx.tone.neutral, lapsed: vx.tone.red, cancelled: vx.tone.red,
};
const HEADS = ["Offers", "Paid", "Accepted %", "Rejected", "Rejected %", "Pending", "Payment started", "ARPU (offers)", "ARPU (paid)"];

function Table({ id, title, note, first, rows, total }: { id: string; title: string; note: string; first: string; rows: OfferRow[]; total: OfferRow }) {
  const cells = (r: OfferRow, strong = false) => {
    const c = cx(vx.td, "text-right", strong && "font-semibold text-vx-ink");
    return (
      <>
        <td className={c}>{r.offers}</td>
        <td className={c}>{r.paid}</td>
        <td className={c}>{pct1(r.acceptPct)}</td>
        <td className={c} title={`Lapsed ${r.lapsed} · Cancelled ${r.cancelled}`}>{r.rejected}</td>
        <td className={c}>{pct1(r.rejectPct)}</td>
        <td className={c}>{r.pending}</td>
        <td className={c}>{r.started}</td>
        <td className={c}>{rupees(r.arpuOffers)}</td>
        <td className={c}>{rupees(r.arpuPaid)}</td>
      </>
    );
  };
  return (
    <section className={cx(vx.card, vx.pad)} aria-labelledby={id}>
      <h2 id={id} className={cx(vx.h2, "mb-1")}>{title}</h2>
      <p className={cx(vx.note, "mb-3")}>{note}</p>
      <div className="overflow-x-auto">
        <table className={cx(vx.table, "min-w-[980px]")}>
          <thead><tr>
            <th className={vx.th} scope="col">{first}</th>
            {HEADS.map((h) => <th key={h} className={cx(vx.th, "text-right")} scope="col">{h}</th>)}
          </tr></thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.key}>
                <th className={cx(vx.td, "font-normal")} scope="row">
                  <span className="text-vx-ink">{r.label}</span>{r.sub && <span className="block text-[12px] text-vx-faint">{r.sub}</span>}
                </th>
                {cells(r)}
              </tr>
            ))}
            <tr>
              <th className={cx(vx.td, "font-semibold text-vx-ink")} scope="row">{total.label}</th>
              {cells(total, true)}
            </tr>
          </tbody>
        </table>
      </div>
    </section>
  );
}

export function OfferTracker({ roles }: { roles: VsatRoles }) {
  const [supabase] = useState(() => createClient());
  const manager = canManage(roles);
  const [campus, setCampus] = useState<"" | "pune" | "gurugram">("");
  const [data, setData] = useState<Data | null>(null);
  const [loading, setLoading] = useState(false);
  const [err, setErr] = useState("");
  const [reload, setReload] = useState(0);

  const fetchData = useCallback(async () => {
    setLoading(true); setErr("");
    const { data: d, error } = await supabase.rpc("vsat_offer_tracker", { p: campus ? { campus } : {} });
    setLoading(false);
    if (error) { setErr(errorText(error.message)); return null; }
    return d as Data;
  }, [supabase, campus]);

  // Refresh keeps the page on screen (blurred) until the new numbers are in; a new campus starts empty
  const shimmer = useRefreshShimmer(loading);
  const keepData = useRef(false);
  useEffect(() => {
    let on = true;
    if (!keepData.current) setData(null);
    void fetchData().then((d) => { if (!on) return; keepData.current = false; setData(d); });
    return () => { on = false; };
  }, [fetchData, reload]);

  if (!manager) return <div className={vx.page}><p className={vx.error}>Only admins and admissions can open the Offer Tracker.</p></div>;
  const cells = data?.cells ?? [];
  const where = data?.campus ? ` · ${campusLabel(data.campus)}` : "";

  return (
    <div className={vx.page}>
      <div className={vx.head}>
        <div>
          <h1 className={vx.h1}>Offer Tracker</h1>
          <p className={vx.sub}>Offers rolled out, paid, rejected and pending for every VSAT, by last date to accept, VSAT and campus, with the ARPU.</p>
        </div>
        <div className="flex flex-wrap items-end gap-2">
          <div>
            <label className={vx.label} htmlFor="ot-campus">Campus</label>
            <select id="ot-campus" className={cx(vx.field, "min-w-[8rem]")} value={campus} onChange={(e) => setCampus(e.target.value as typeof campus)}>
              <option value="">Both</option><option value="pune">Pune</option><option value="gurugram">Gurugram</option>
            </select>
          </div>
          <button className={cx(vx.btn, vx.ghost)} onClick={() => { keepData.current = true; shimmer.start(); setReload((k) => k + 1); }} disabled={loading}>Refresh</button>
        </div>
      </div>

      {err && <p className={cx(vx.error, "mb-4")} role="alert">{err}</p>}
      {loading && !data && <p className={vx.note}>Loading…</p>}
      {data && cells.length === 0 && <p className={vx.note}>No offer has been released yet{where}.</p>}

      {data && cells.length > 0 && (
        <RefreshShimmer on={shimmer.on} className="rounded-[18px]">
          <div className="space-y-5">
            <p className={vx.note}>
              Paid = seat fee paid. Rejected = the offer lapsed (last date passed without payment) or was cancelled. Pending = still open;
              &quot;Payment started&quot; = pending, but the student has started paying. ARPU = campus programme fee − scholarship, averaged
              over the offers (or over the paid ones).
            </p>
            {(() => { const t = byLastDate(cells); return <Table id="ot-date" title={`By last date to accept${where}`} note="One row per last date, VSAT and campus." first="Last date to accept" rows={t.rows} total={t.total} />; })()}
            {(() => { const t = byVsatRows(cells); return <Table id="ot-vsat" title={`By VSAT${where}`} note="Every VSAT that has offers." first="VSAT" rows={t.rows} total={t.total} />; })()}
            {(() => { const t = byCampusRows(cells); return <Table id="ot-campus-t" title={`By campus${where}`} note="All VSATs together." first="Campus" rows={t.rows} total={t.total} />; })()}

            <section className={cx(vx.card, vx.pad)} aria-labelledby="ot-list">
              <h2 id="ot-list" className={cx(vx.h2, "mb-1")}>Students with an offer{where}</h2>
              <p className={cx(vx.note, "mb-3")}>{data.list.length} student{data.list.length === 1 ? "" : "s"}{data.list.length >= LIST_CAP ? ` (first ${LIST_CAP})` : ""}, earliest last date first.</p>
              <div className="overflow-x-auto">
                <table className={cx(vx.table, "min-w-[980px]")}>
                  <thead><tr>
                    {["Student", "VSAT", "Campus", "Scholarship", "Fee after scholarship", "Offer released", "Last date to accept", "State"].map((h, i) =>
                      <th key={h} className={cx(vx.th, i >= 3 && i <= 4 && "text-right")} scope="col">{h}</th>)}
                  </tr></thead>
                  <tbody>
                    {data.list.map((s) => (
                      <tr key={s.application_id}>
                        <th className={cx(vx.td, "font-normal")} scope="row">
                          <span className="text-vx-ink">{s.name ?? "—"}</span><span className="block text-[12px] text-vx-faint">{s.application_no ?? s.application_id}</span>
                        </th>
                        <td className={vx.td}>{s.vsat ?? "—"}</td>
                        <td className={vx.td}>{campusLabel(s.campus)}</td>
                        <td className={cx(vx.td, "text-right")}>{s.scholarship_pct === null ? "—" : `${Number(s.scholarship_pct)}%`}</td>
                        <td className={cx(vx.td, "text-right")}>{rupees(s.net_fee)}</td>
                        <td className={vx.td}>{ddmmyyyy(s.released_at ? new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(new Date(s.released_at)) : null)}</td>
                        <td className={vx.td}>{ddmmyyyy(s.last_date)}</td>
                        <td className={vx.td}><span className={cx(vx.badge, STATE_TONE[s.state])}>{STATE_LABEL[s.state] ?? s.state}</span></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </section>
          </div>
        </RefreshShimmer>
      )}
    </div>
  );
}
