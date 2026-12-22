"use client";
import { useCallback, useEffect, useRef, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { cx, vx } from "@/components/admin/ui/vx";
import { canManage, errorText, type VsatRoles } from "@/lib/vsat/pipeline";
import { campusLabel } from "@/lib/vsat/leads-grid";
import { rupees } from "@/lib/vsat/counselling-evaluation";
import { ddmmyyyy, pct1 } from "@/lib/vsat/offer-tracker";
import {
  REPORT_LIST_CAP, REPORT_MIN_DATE, REPORT_STATE_LABEL, parseRefundAmount, refundActions, refundRequest, reportByCampus, reportByVsat,
  sumReport, todayIndia, validAsOn,
  type OfferReport as Data, type RefundAction, type ReportRow, type ReportState, type ReportStudent,
} from "@/lib/vsat/offer-report";
import { RefreshShimmer, useRefreshShimmer } from "@/components/admin/ui/refresh-shimmer";
import { Dialog } from "./exam-tools";

/**
 * Offer Tracker (0270, reworked in 0271 on the owner's request of 22 Dec 2026) — one collective report "as on" a chosen
 * date: OLs sent, payments received, refunds, rejected (lapsed + cancelled) and pending, with ARPU (OL) and ARPU (Paid),
 * overall, VSAT-wise and campus-wise. Every number comes from vsat_offer_report (admins and admissions; an admissions
 * member's campus scope applies there). Paid students get a Refund button → vsat_offer_refund (same people; the
 * database checks the campus and the rules again).
 */

const STATE_TONE: Record<ReportState, string> = {
  paid: vx.tone.green, refund_requested: vx.tone.orange, refunded: vx.tone.violet, payment_started: vx.tone.orange,
  pending: vx.tone.neutral, lapsed: vx.tone.red, cancelled: vx.tone.red,
};
const HEADS = ["OLs sent", "Payments received", "Accepted %", "Refund requested", "Refunded", "Rejected", "Rejected %", "Pending", "ARPU (OL)", "ARPU (Paid)"];

/** "2026-12-22T09:15:00Z" → "22-12-2026" (India date). */
const indiaDay = (iso: string | null) =>
  ddmmyyyy(iso ? new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Kolkata" }).format(new Date(iso)) : null);

function Table({ id, title, note, first, rows, total }: { id: string; title: string; note: string; first: string; rows: ReportRow[]; total: ReportRow }) {
  const cells = (r: ReportRow, strong = false) => {
    const c = cx(vx.td, "text-right", strong && "font-semibold text-vx-ink");
    return (
      <>
        <td className={c}>{r.offers}</td>
        <td className={c}>{r.paid}</td>
        <td className={c}>{pct1(r.acceptPct)}</td>
        <td className={c}>{r.refundRequested}</td>
        <td className={c} title={r.refundAmount ? `Refunded ${rupees(r.refundAmount)}` : undefined}>{r.refunded}</td>
        <td className={c} title={`Lapsed ${r.lapsed} · Cancelled ${r.cancelled}`}>{r.rejected}</td>
        <td className={c}>{pct1(r.rejectPct)}</td>
        <td className={c} title={r.started ? `Payment started ${r.started}` : undefined}>{r.pending}</td>
        <td className={c}>{rupees(r.arpuOl)}</td>
        <td className={c}>{rupees(r.arpuPaid)}</td>
      </>
    );
  };
  return (
    <section className={cx(vx.card, vx.pad)} aria-labelledby={id}>
      <h2 id={id} className={cx(vx.h2, "mb-1")}>{title}</h2>
      <p className={cx(vx.note, "mb-3")}>{note}</p>
      <div className="overflow-x-auto">
        <table className={cx(vx.table, "min-w-[1040px]")}>
          <thead><tr>
            <th className={vx.th} scope="col">{first}</th>
            {HEADS.map((h) => <th key={h} className={cx(vx.th, "text-right")} scope="col">{h}</th>)}
          </tr></thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.key}>
                <th className={cx(vx.td, "font-normal text-vx-ink")} scope="row">{r.label}</th>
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

/** The collective numbers for the chosen date, read in one line each. */
function Summary({ t, asOn, isToday, where }: { t: ReportRow; asOn: string; isToday: boolean; where: string }) {
  const items: { label: string; value: string; detail?: string }[] = [
    { label: "OLs sent", value: String(t.offers) },
    { label: "Payments received", value: String(t.paid), detail: `${pct1(t.acceptPct)} of OLs sent` },
    { label: "Refunds", value: `${t.refunded} refunded`, detail: `${t.refundRequested} requested${t.refundAmount ? ` · ${rupees(t.refundAmount)} paid back` : ""}` },
    { label: "Seats after refund", value: String(t.seatsAfterRefund) },
    { label: "Rejected", value: String(t.rejected), detail: `${pct1(t.rejectPct)} · lapsed ${t.lapsed}, cancelled ${t.cancelled}` },
    { label: "Pending", value: String(t.pending), detail: isToday && t.started ? `payment started ${t.started}` : undefined },
    { label: "ARPU (OL)", value: rupees(t.arpuOl), detail: "over the OLs sent" },
    { label: "ARPU (Paid)", value: rupees(t.arpuPaid), detail: "over the payments received, refunded seats left out" },
  ];
  return (
    <section className={cx(vx.card, vx.pad)} aria-labelledby="ot-sum">
      <h2 id="ot-sum" className={cx(vx.h2, "mb-4")}>As on {ddmmyyyy(asOn)}{where}</h2>
      <dl className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        {items.map((it) => (
          <div key={it.label} className={cx(vx.well, "px-4 py-3")}>
            <dt className="text-[12.5px] text-vx-faint">{it.label}</dt>
            <dd className="mt-1 text-[20px] font-semibold tabular-nums text-vx-ink">{it.value}</dd>
            {it.detail && <dd className="mt-0.5 text-[12px] text-vx-faint">{it.detail}</dd>}
          </div>
        ))}
      </dl>
    </section>
  );
}

const ACTION_LABEL: Record<RefundAction, string> = { request: "Request refund", complete: "Mark refunded", withdraw: "Withdraw request" };

function RefundDialog({ s, onClose, onDone }: { s: ReportStudent; onClose: () => void; onDone: () => void }) {
  const [supabase] = useState(() => createClient());
  const actions = refundActions(s);
  const [action, setAction] = useState<RefundAction>(actions[0] ?? "request");
  const [amount, setAmount] = useState("");
  const [note, setNote] = useState("");
  const [sure, setSure] = useState(false);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const seatFee = s.seat_fee === null ? null : Number(s.seat_fee);

  const submit = async () => {
    setErr("");
    let value: number | null = null;
    if (action === "complete") {
      const a = parseRefundAmount(amount, seatFee);
      if (!a.ok) { setErr(a.error); return; }
      value = a.value;
      if (!sure) { setErr("Tick the box to confirm the money has been sent back."); return; }
    }
    setBusy(true);
    const { error } = await supabase.rpc("vsat_offer_refund", { p: refundRequest(s.application_id, action, value, note) });
    setBusy(false);
    if (error) { setErr(errorText(error.message)); return; }
    onDone();
  };

  return (
    <Dialog title="Refund" sub={<>{s.name ?? "—"} · {s.application_no ?? s.application_id}</>} onClose={onClose}>
      <p className={cx(vx.note, "mb-3")}>
        Seat fee paid: {rupees(seatFee)}{s.paid_at ? ` on ${indiaDay(s.paid_at)}` : ""}.
        {s.refund_status === "requested" && s.refund_requested_at ? ` Refund requested on ${indiaDay(s.refund_requested_at)}.` : ""}
        {" "}A refund does not change the student&apos;s stage.
      </p>
      {actions.length === 0 ? (
        <p className={vx.note}>{s.refund_status === "completed" ? "The refund is done." : "This student has not paid the seat fee."}</p>
      ) : (
        <div className="space-y-4">
          {actions.length > 1 && (
            <fieldset>
              <legend className={vx.label}>What to do</legend>
              <div className="flex flex-wrap gap-2">
                {actions.map((a) => (
                  <label key={a} className={cx(vx.chip, "cursor-pointer", action === a && "border-vx-violet text-vx-ink")}>
                    <input type="radio" name="refund-action" className="sr-only" checked={action === a} onChange={() => { setAction(a); setErr(""); }} />
                    {ACTION_LABEL[a]}
                  </label>
                ))}
              </div>
            </fieldset>
          )}
          {action === "complete" && (
            <div>
              <label className={vx.label} htmlFor="rf-amount">Amount refunded (₹)</label>
              <input id="rf-amount" className={vx.input} inputMode="decimal" value={amount} onChange={(e) => setAmount(e.target.value)}
                     placeholder={seatFee !== null ? `${seatFee} (the seat fee paid)` : "Amount"} />
              <p className={cx(vx.note, "mt-1")}>Leave empty for the full seat fee. A done refund can&apos;t be undone.</p>
            </div>
          )}
          <div>
            <label className={vx.label} htmlFor="rf-note">Note (optional)</label>
            <textarea id="rf-note" className={vx.textarea} rows={2} maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} />
          </div>
          {action === "complete" && (
            <label className="flex items-start gap-2 text-[13px] text-vx-mut">
              <input type="checkbox" className={cx(vx.check, "mt-0.5")} checked={sure} onChange={(e) => setSure(e.target.checked)} />
              The money has been sent back to the student.
            </label>
          )}
          {err && <p className={vx.error} role="alert">{err}</p>}
          <div className="flex justify-end gap-2">
            <button className={cx(vx.btn, vx.ghost)} onClick={onClose} disabled={busy}>Close</button>
            <button className={cx(vx.btn, action === "withdraw" ? vx.danger : vx.primary)} onClick={submit} disabled={busy}>
              {busy ? "Saving…" : ACTION_LABEL[action]}
            </button>
          </div>
        </div>
      )}
    </Dialog>
  );
}

export function OfferTracker({ roles }: { roles: VsatRoles }) {
  const [supabase] = useState(() => createClient());
  const manager = canManage(roles);
  const [today] = useState(() => todayIndia());
  const [asOn, setAsOn] = useState(today);
  const [campus, setCampus] = useState<"" | "pune" | "gurugram">("");
  const [data, setData] = useState<Data | null>(null);
  const [loading, setLoading] = useState(false);
  const [err, setErr] = useState("");
  const [reload, setReload] = useState(0);
  const [refundFor, setRefundFor] = useState<ReportStudent | null>(null);
  const dateOk = validAsOn(asOn, today);

  const fetchData = useCallback(async () => {
    if (!validAsOn(asOn, today)) return null;
    setLoading(true); setErr("");
    const p: Record<string, string> = { as_on: asOn };
    if (campus) p.campus = campus;
    const { data: d, error } = await supabase.rpc("vsat_offer_report", { p });
    setLoading(false);
    if (error) { setErr(errorText(error.message)); return null; }
    return d as Data;
  }, [supabase, campus, asOn, today]);

  // Refresh keeps the page on screen (blurred) until the new numbers are in; a new date or campus starts empty
  const shimmer = useRefreshShimmer(loading);
  const keepData = useRef(false);
  useEffect(() => {
    let on = true;
    if (!keepData.current) setData(null);
    void fetchData().then((d) => { if (!on) return; keepData.current = false; setData(d); });
    return () => { on = false; };
  }, [fetchData, reload]);

  const refresh = () => { keepData.current = true; shimmer.start(); setReload((k) => k + 1); };

  if (!manager) return <div className={vx.page}><p className={vx.error}>Only admins and admissions can open the Offer Tracker.</p></div>;
  const cells = data?.cells ?? [];
  const where = data?.campus ? ` · ${campusLabel(data.campus)}` : "";
  const isToday = data?.as_on === data?.today;

  return (
    <div className={vx.page}>
      <div className={vx.head}>
        <div>
          <h1 className={vx.h1}>Offer Tracker</h1>
          <p className={vx.sub}>Offer letters sent, payments received, refunds, rejected and pending as on one date, with ARPU for the OLs and for the paid seats, VSAT-wise and campus-wise.</p>
        </div>
        <div className="flex flex-wrap items-end gap-2">
          <div>
            <label className={vx.label} htmlFor="ot-date">As on</label>
            <input id="ot-date" type="date" className={cx(vx.field, "min-w-[10rem]")} value={asOn} min={REPORT_MIN_DATE} max={today}
                   onChange={(e) => setAsOn(e.target.value)} aria-invalid={!dateOk} />
          </div>
          <div>
            <label className={vx.label} htmlFor="ot-campus">Campus</label>
            <select id="ot-campus" className={cx(vx.field, "min-w-[8rem]")} value={campus} onChange={(e) => setCampus(e.target.value as typeof campus)}>
              <option value="">Both</option><option value="pune">Pune</option><option value="gurugram">Gurugram</option>
            </select>
          </div>
          <button className={cx(vx.btn, vx.ghost)} onClick={refresh} disabled={loading || !dateOk}>Refresh</button>
        </div>
      </div>

      {!dateOk && <p className={cx(vx.error, "mb-4")} role="alert">Pick a date between {ddmmyyyy(REPORT_MIN_DATE)} and today.</p>}
      {err && <p className={cx(vx.error, "mb-4")} role="alert">{err}</p>}
      {loading && !data && <p className={vx.note}>Loading…</p>}
      {data && cells.length === 0 && <p className={vx.note}>No offer letter had been sent by {ddmmyyyy(data.as_on)}{where}.</p>}

      {data && cells.length > 0 && (
        <RefreshShimmer on={shimmer.on} className="rounded-[18px]">
          <div className="space-y-5">
            <p className={vx.note}>
              Counted as it stood at the end of the chosen day (India time). Payments received = seat fee paid by then; a refunded seat
              still counts as received but is left out of ARPU (Paid) and of &quot;Seats after refund&quot;. Rejected = the offer lapsed
              (last date passed without payment) or was cancelled. ARPU = campus programme fee − scholarship, averaged.
              {data.undated > 0 && ` ${data.undated} offer${data.undated === 1 ? " has" : "s have"} no release date anywhere and ${data.undated === 1 ? "is" : "are"} not counted.`}
            </p>
            <Summary t={sumReport("total", "Total", cells)} asOn={data.as_on} isToday={isToday} where={where} />
            {(() => { const t = reportByVsat(cells); return <Table id="ot-vsat" title={`By VSAT${where}`} note="Every VSAT that had OLs sent by this date." first="VSAT" rows={t.rows} total={t.total} />; })()}
            {(() => { const t = reportByCampus(cells); return <Table id="ot-campus-t" title={`By campus${where}`} note="All VSATs together." first="Campus" rows={t.rows} total={t.total} />; })()}

            <section className={cx(vx.card, vx.pad)} aria-labelledby="ot-list">
              <h2 id="ot-list" className={cx(vx.h2, "mb-1")}>Students with an offer letter{where}</h2>
              <p className={cx(vx.note, "mb-3")}>
                {data.list.length} student{data.list.length === 1 ? "" : "s"}{data.list.length >= REPORT_LIST_CAP ? ` (first ${REPORT_LIST_CAP})` : ""}, earliest last date first.
                State is as on {ddmmyyyy(data.as_on)}; the Refund button works on today&apos;s status.
              </p>
              <div className="overflow-x-auto">
                <table className={cx(vx.table, "min-w-[1100px]")}>
                  <thead><tr>
                    {["Student", "VSAT", "Campus", "Scholarship", "Fee after scholarship", "OL sent", "Last date to accept", "Paid on", "State", "Refund"].map((h, i) =>
                      <th key={h} className={cx(vx.th, i >= 3 && i <= 4 && "text-right")} scope="col">{h}</th>)}
                  </tr></thead>
                  <tbody>
                    {data.list.map((s) => {
                      const can = refundActions(s).length > 0;
                      return (
                        <tr key={s.application_id}>
                          <th className={cx(vx.td, "font-normal")} scope="row">
                            <span className="text-vx-ink">{s.name ?? "—"}</span><span className="block text-[12px] text-vx-faint">{s.application_no ?? s.application_id}</span>
                          </th>
                          <td className={vx.td}>{s.vsat ?? "—"}</td>
                          <td className={vx.td}>{campusLabel(s.campus)}</td>
                          <td className={cx(vx.td, "text-right")}>{s.scholarship_pct === null ? "—" : `${Number(s.scholarship_pct)}%`}</td>
                          <td className={cx(vx.td, "text-right")}>{rupees(s.net_fee)}</td>
                          <td className={vx.td}>{indiaDay(s.released_at)}</td>
                          <td className={vx.td}>{ddmmyyyy(s.last_date)}</td>
                          <td className={vx.td}>{s.state === "paid" || s.state === "refund_requested" || s.state === "refunded" ? indiaDay(s.paid_at) : "—"}</td>
                          <td className={vx.td}><span className={cx(vx.badge, STATE_TONE[s.state])}>{REPORT_STATE_LABEL[s.state] ?? s.state}</span></td>
                          <td className={vx.td}>
                            {s.refund_status === "completed"
                              ? <span className="text-[12.5px] text-vx-mut">{rupees(s.refund_amount)} on {indiaDay(s.refunded_at)}</span>
                              : can
                                ? <button className={cx(vx.btn, vx.secondary, vx.sm)} onClick={() => setRefundFor(s)}>{s.refund_status === "requested" ? "Requested…" : "Refund"}</button>
                                : <span className="text-vx-faint">—</span>}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            </section>
          </div>
        </RefreshShimmer>
      )}

      {refundFor && (
        <RefundDialog s={refundFor} onClose={() => setRefundFor(null)} onDone={() => { setRefundFor(null); refresh(); }} />
      )}
    </div>
  );
}
