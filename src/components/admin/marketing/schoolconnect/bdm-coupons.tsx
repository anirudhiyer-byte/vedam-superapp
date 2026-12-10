"use client";

import { useCallback, useEffect, useMemo, useState, type CSSProperties } from "react";
import {
  bdmTotals, codeValue, conversion, fmtDay, normaliseReport, stageLabel, studentsOf, type BdmReport, type BdmRow,
} from "@/lib/growth/schoolconnect-bdm";
import { fmtCount } from "@/lib/growth/schoolconnect-perf";
import { call, type Client } from "./api";
import { Card } from "./perf";
import { Icon } from "../consultants/icons";
import { Loading, Modal, ModalHead } from "../consultants/perf-ui";

/**
 * Growth → Marketing Channels → School Connect → BDM Coupons. Admin only, read only.
 *
 * One line per BDM: the BDM's coupons from VSAT → Exam Center → Coupons (note "Offline Connect - <BDM name>"), how many
 * students paid the VSAT fee with them, and how many of those enrolled. Every number comes from growth_sc_bdm_coupons
 * (migration 0223), where the rules live; a click on a BDM (or a card) opens the students behind the number.
 */
const GR = "#0CA678", BL = "#1C7ED6", PK = "#E80074", LV = "#8A18FF";

export const BDM_CSS = `
.vbd-codes{display:flex;flex-wrap:wrap;gap:6px}
.vbd-code{display:inline-flex;align-items:center;gap:6px;padding:3px 8px;border-radius:8px;border:1px solid var(--bd);background:var(--inp);
  font-size:12px;line-height:18px;color:var(--fg80);white-space:nowrap}
.vbd-code b{font-weight:700;color:var(--fg);letter-spacing:.02em}
.vbd-code .n{font-variant-numeric:tabular-nums;color:${GR};font-weight:700}
.vbd-code.off{opacity:.55}
.vbd-num{font-variant-numeric:tabular-nums;font-weight:700;font-size:15px}
.vbd-row{cursor:pointer}
.vbd-row:focus-visible{outline:2px solid ${GR};outline-offset:-2px}
.vbd-open{display:inline-flex;align-items:center;gap:4px;font-size:12px;font-weight:700;color:var(--fg50)}
.vbd-row:hover .vbd-open,.vbd-row:focus-visible .vbd-open{color:${GR}}
.vbd-help{margin:0 0 16px;font-size:13px;color:var(--fg60)}
.vbd-help b{color:var(--fg80)}
.vbd-yes{color:${GR};font-weight:700}
`;

type Open = { key: string | null; label: string; color: string; enrolledOnly: boolean };

export function SchoolConnectBdmCoupons({ sb }: { sb: Client }) {
  const [data, setData] = useState<BdmReport | null>(null);
  const [err, setErr] = useState("");
  const [open, setOpen] = useState<Open | null>(null);

  const load = useCallback(async () => {
    setErr("");
    const r = await call<unknown>(sb, "growth_sc_bdm_coupons", {});
    if (r.error) { setErr(r.error); return; }
    setData(normaliseReport(r.data));
  }, [sb]);
  useEffect(() => { void load(); }, [load]);

  const ld = data === null && !err;
  const bdms = useMemo(() => data?.bdms ?? [], [data]);
  const t = useMemo(() => bdmTotals(bdms), [bdms]);

  return (
    <div className="vcn-page">
      <style>{BDM_CSS}</style>
      <div className="vcn-head">
        <div>
          <h1 className="vcn-h1 vvp-h1">BDM Coupons</h1>
          <p className="vcn-sub">{ld ? "Loading…" : `${fmtCount(t.bdms)} BDMs · ${fmtCount(t.codes)} coupon codes · paid VSAT fee and enrolments · click a BDM to see the students`}</p>
        </div>
        <div className="vcn-acts">
          <button type="button" className="vcn-sbtn" onClick={() => { setData(null); void load(); }} disabled={ld}>
            <Icon n="refresh" size="s" /> Refresh
          </button>
        </div>
      </div>

      <p className="vbd-help">
        Coupons come from <b>VSAT → Exam Center → Coupons</b> with the note <b>“Offline Connect - BDM name”</b>.
        A student counts once, when they pay the VSAT fee with the coupon; <b>Enrolled</b> = their enrolment is approved.
        Staff and test accounts are left out.
      </p>

      {err && (
        <div className="vcn-banner err" role="alert"><Icon n="alert" /><div>{err}</div>
          <button type="button" className="vcn-sbtn" onClick={() => void load()}><Icon n="refresh" size="s" /> Try again</button>
        </div>
      )}

      <div className="vvp-k4" aria-busy={ld}>
        <Card label="BDMs" sub={ld ? undefined : `${fmtCount(t.codes)} coupon codes`} v={ld ? null : fmtCount(t.bdms)} color={GR} icon="users" />
        <Card label="Paid students" sub="VSAT fee with a BDM coupon" v={ld ? null : fmtCount(t.paid)} color={BL} icon="card"
          onClick={!ld && t.paid > 0 ? () => setOpen({ key: null, label: "All BDMs · paid students", color: BL, enrolledOnly: false }) : undefined} />
        <Card label="Enrolled" sub="Enrolment approved" v={ld ? null : fmtCount(t.enrolled)} color={PK} icon="grad"
          onClick={!ld && t.enrolled > 0 ? () => setOpen({ key: null, label: "All BDMs · enrolled", color: PK, enrolledOnly: true }) : undefined} />
        <Card label="Paid → Enrolled" sub="All BDMs" v={ld ? null : conversion(t.paid, t.enrolled)} color={LV} icon="trend" />
      </div>

      {ld ? (
        <Loading text="Loading BDM coupons…" color={GR} />
      ) : data && bdms.length === 0 ? (
        <div className="vvp-empty">
          No BDM coupons yet.
          <span>Create one in VSAT → Exam Center → Coupons with the note “Offline Connect - BDM name”.</span>
        </div>
      ) : data ? (
        <div className="vcn-card">
          <div className="vcn-scroll">
            <table className="vcn-t" aria-label="BDM coupons">
              <thead>
                <tr>
                  <th scope="col">BDM</th>
                  <th scope="col">Coupon codes · paid</th>
                  <th scope="col">Paid students</th>
                  <th scope="col">Enrolled</th>
                  <th scope="col">Paid → Enrolled</th>
                  <th scope="col"><span className="vcn-sr">Open</span></th>
                </tr>
              </thead>
              <tbody>
                {bdms.map((b) => (
                  <BdmLine key={b.key} b={b} onOpen={() => setOpen({ key: b.key, label: b.bdm, color: GR, enrolledOnly: false })} />
                ))}
              </tbody>
            </table>
          </div>
        </div>
      ) : null}

      {open && data && <StudentsDialog data={data} t={open} onClose={() => setOpen(null)} />}
    </div>
  );
}

function BdmLine({ b, onOpen }: { b: BdmRow; onOpen: () => void }) {
  return (
    <tr className="vbd-row" tabIndex={0} onClick={onOpen}
      onKeyDown={(e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); onOpen(); } }}
      aria-label={`${b.bdm}: ${b.paid} paid, ${b.enrolled} enrolled. Open the students`}>
      <td><b>{b.bdm}</b></td>
      <td>
        <div className="vbd-codes">
          {b.codes.map((c) => (
            <span key={c.code} className={`vbd-code${c.active === false ? " off" : ""}`}
              title={`${c.code}: ${codeValue(c)}${c.active === false ? " · off" : ""} · ${c.paid} paid · ${c.enrolled} enrolled · Coupon Maker used count ${c.used_count}`}>
              <b>{c.code}</b>{codeValue(c)}<span className="n">{fmtCount(c.paid)}</span>
            </span>
          ))}
        </div>
      </td>
      <td><span className="vbd-num" style={{ color: BL }}>{fmtCount(b.paid)}</span></td>
      <td><span className="vbd-num" style={{ color: PK }}>{fmtCount(b.enrolled)}</span></td>
      <td><span className="vbd-num" style={{ color: LV }}>{conversion(b.paid, b.enrolled)}</span></td>
      <td><span className="vbd-open">Students <Icon n="right" size="xs" /></span></td>
    </tr>
  );
}

function StudentsDialog({ data, t, onClose }: { data: BdmReport; t: Open; onClose: () => void }) {
  const [q, setQ] = useState("");
  const base = useMemo(() => {
    const list = studentsOf(data.students, t.key, "");
    return t.enrolledOnly ? list.filter((s) => s.enrolled) : list;
  }, [data, t]);
  const shown = useMemo(() => studentsOf(base, null, q), [base, q]);
  const sub = `${fmtCount(base.length)} students${shown.length !== base.length ? ` · ${fmtCount(shown.length)} after search` : ""}`;

  return (
    <Modal label={t.label} onClose={onClose}>
      <div className="vvp-md" style={{ display: "contents", ["--k" as string]: t.color } as CSSProperties}>
        <ModalHead eyebrow="BDM Coupons" title={t.label} sub={sub} color={t.color} onClose={onClose} />
        <div className="vvp-tools" style={{ ["--k" as string]: t.color } as CSSProperties}>
          <div className="vcn-search">
            <Icon n="search" />
            <input className="vcn-in" type="search" placeholder="Search name, email, phone, coupon, application…" aria-label="Search the students"
              value={q} onChange={(e) => setQ(e.target.value)} maxLength={200} />
          </div>
        </div>
        <div className="vcp-mb">
          {base.length === 0 ? (
            <div className="vvp-nomatch">No students with this BDM&apos;s coupons yet.</div>
          ) : shown.length === 0 ? (
            <div className="vvp-nomatch">No students match the search.</div>
          ) : (
            <table className="vvp-dt" aria-label={`${t.label} · students`}>
              <thead>
                <tr>
                  <th scope="col">Student</th>
                  <th scope="col">Email</th>
                  <th scope="col">Phone</th>
                  {t.key === null && <th scope="col">BDM</th>}
                  <th scope="col">Coupon</th>
                  <th scope="col">Paid on</th>
                  <th scope="col">Amount paid</th>
                  <th scope="col">Application</th>
                  <th scope="col">Enrolment</th>
                </tr>
              </thead>
              <tbody>
                {shown.map((s, i) => (
                  <tr key={`${s.user_id ?? ""}-${s.coupon}-${i}`}>
                    <td title={s.user_id ?? undefined}>{s.full_name || "—"}{s.user_id ? <small style={{ marginLeft: 6, opacity: .6 }}>{s.user_id}</small> : null}</td>
                    <td title={s.email ?? undefined}>{s.email || "—"}</td>
                    <td>{s.phone || "—"}</td>
                    {t.key === null && <td>{s.bdm}</td>}
                    <td>{s.coupon}</td>
                    <td>{fmtDay(s.paid_on)}</td>
                    <td>{s.amount === null ? "—" : `₹${s.amount.toLocaleString("en-IN")}`}</td>
                    <td>{s.application_no || "—"}</td>
                    <td className={s.enrolled ? "vbd-yes" : undefined}>{stageLabel(s)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      </div>
    </Modal>
  );
}
