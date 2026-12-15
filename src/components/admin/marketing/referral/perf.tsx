"use client";

import { useEffect, useMemo, useState } from "react";
import { ALL_TIME, type DateRange } from "@/lib/growth/consultants-perf";
import {
  attemptLabel, fmtInr, fmtInt, funnelSteps, pct, perfKpis, rate, weekLabel, type Perf,
} from "@/lib/referral/admin";
import { rpc, type Client } from "./api";
import { Icon } from "../consultants/icons";
import { ErrBanner, Kpi, Loading, PeriodBar } from "../consultants/perf-ui";

/**
 * Referral Performance: the roadmap's measures ("How we measure"), worked out in the database
 * (referral_admin_performance, 0240) for a period in IST days (none = all time). Staff and test accounts are left out
 * there. Invites are counted by the day they were made; payments by the day they were paid. Admin only.
 */

export function ReferralPerformance({ sb }: { sb: Client }) {
  const [range, setRange] = useState<DateRange>(ALL_TIME);
  const [tick, setTick] = useState(0);
  const [st, setSt] = useState<{ key: string; data: Perf | null; err: string }>({ key: "", data: null, err: "" });
  const key = `${range.start ?? ""}|${range.end ?? ""}#${tick}`;
  useEffect(() => {
    let on = true;
    const p: Record<string, string> = {};
    if (range.start) p.from = range.start;
    if (range.end) p.to = range.end;
    void rpc<Perf>(sb, "referral_admin_performance", p).then((r) => {
      if (!on) return;
      setSt((cur) => ({ key, data: r.data ?? cur.data, err: r.error ?? "" }));
    });
    return () => { on = false; };
  }, [sb, key, range.start, range.end]);
  const loading = st.key !== key;
  const d = st.data;
  const k = useMemo(() => (d ? perfKpis(d) : null), [d]);
  const steps = useMemo(() => (d ? funnelSteps(d.funnel) : []), [d]);
  const weeks = useMemo(() => (d ? [...d.weekly].reverse() : []), [d]);       // newest first
  const payWeeks = useMemo(() => (d ? [...d.payments.weekly].reverse() : []), [d]);
  const L = loading && !d;

  return (
    <div className="vcn-page">
      <div className="vcn-head">
        <div>
          <h1 className="vcn-h1">Referral Performance</h1>
          <p className="vcn-sub"><span>How referral invites turn into paid and enrolled students, and how referral compares with all VSAT payments. Staff and test accounts are left out.</span></p>
        </div>
        <div className="vcn-tools">
          <button type="button" className="vcn-tb" onClick={() => setTick((t) => t + 1)} disabled={loading}><Icon n={loading ? "loader" : "refresh"} spin={loading} /> Refresh</button>
        </div>
      </div>
      <PeriodBar value={range} onChange={setRange} />
      {st.err && <ErrBanner msg={st.err} />}
      {!d && !st.err && <Loading text="Working out the numbers…" />}

      {d && k && <>
        <div className="vcn-kpis vcp-kpis" style={{ marginBottom: 20 }}>
          <Kpi label="Invite-to-paid" color="var(--a)" hl loading={L} value={pct(k.inviteToPaid)} sub={`${fmtInt(d.funnel.paid)} paid of ${fmtInt(d.funnel.sent)} sent`} />
          <Kpi label="Referral share of VSAT payments" color="var(--cy)" loading={L} value={pct(k.referralShare)} sub={`${fmtInt(d.payments.referral_paid)} of ${fmtInt(d.payments.all_paid)} payments`} />
          <Kpi label="Enrollments from referrals" color="var(--pink)" loading={L} value={fmtInt(d.funnel.enrolled)} sub="invites made in the period" />
          <Kpi label="Invites that expired unused" color="var(--lv)" loading={L} value={pct(k.expiredShare)} sub={`${fmtInt(d.funnel.expired)} of ${fmtInt(d.funnel.invites)} invites`} />
          <Kpi label="Reward cost per paid friend" color="var(--gr)" loading={L} value={k.costPerPaid === null ? "—" : fmtInr(k.costPerPaid)}
            sub={`${fmtInr(d.rewards.cost)} approved + sent · ${fmtInt(d.rewards.paid_friends)} paid friends`} />
          <Kpi label="Reward cost per enrollment" color="var(--gr)" loading={L} value={k.costPerEnrolled === null ? "—" : fmtInr(k.costPerEnrolled)}
            sub={`${fmtInt(d.rewards.enrolled_friends)} enrolled friends`} />
        </div>

        <div className="vrf-grid two" style={{ marginBottom: 16 }}>
          <section className="vrf-box" aria-labelledby="vrf-funnel">
            <h2 id="vrf-funnel">Invite funnel</h2>
            <p>Invites made in the period and how far each one got.</p>
            <table className="vcn-t vrf-t" style={{ minWidth: 0 }} aria-label="Invite funnel">
              <thead><tr><th scope="col">Step</th><th scope="col" className="r">Invites</th><th scope="col" className="r">Of all invites</th><th scope="col" className="r">Of the step before</th><th scope="col" /></tr></thead>
              <tbody>
                {steps.map((s) => (
                  <tr key={s.key}>
                    <td>{s.label}</td><td className="r vcn-num"><b>{fmtInt(s.n)}</b></td>
                    <td className="r vcn-num">{s.ofInvites === null ? "—" : pct(s.ofInvites)}</td>
                    <td className="r vcn-num">{s.ofPrev === null ? "—" : pct(s.ofPrev)}</td>
                    <td><div className="vrf-bar" aria-hidden="true"><i style={{ width: `${Math.round((s.ofInvites ?? (s.n > 0 ? 1 : 0)) * 100)}%` }} /></div></td>
                  </tr>
                ))}
                <tr><td className="vrf-mut">Expired unused</td><td className="r vcn-num">{fmtInt(d.funnel.expired)}</td><td className="r vcn-num">{pct(rate(d.funnel.expired, d.funnel.invites))}</td><td /><td /></tr>
                <tr><td className="vrf-mut">Not sent (no contact reachable)</td><td className="r vcn-num">{fmtInt(d.funnel.not_sent)}</td><td className="r vcn-num">{pct(rate(d.funnel.not_sent, d.funnel.invites))}</td><td /><td /></tr>
                <tr><td className="vrf-mut">Cancelled (e.g. referrer blocked)</td><td className="r vcn-num">{fmtInt(d.funnel.cancelled)}</td><td className="r vcn-num">{pct(rate(d.funnel.cancelled, d.funnel.invites))}</td><td /><td /></tr>
              </tbody>
            </table>
          </section>

          <section className="vrf-box" aria-labelledby="vrf-ltp">
            <h2 id="vrf-ltp">Lead-to-paid: people who referred vs who did not</h2>
            <p>Leads registered in the period, and how many of them paid the VSAT fee. Target lead-to-paid: 4%.</p>
            <table className="vcn-t vrf-t" style={{ minWidth: 0 }} aria-label="Lead-to-paid">
              <thead><tr><th scope="col">Group</th><th scope="col" className="r">Leads</th><th scope="col" className="r">Paid</th><th scope="col" className="r">Lead-to-paid</th></tr></thead>
              <tbody>
                <tr><td>Referred at least one friend</td><td className="r vcn-num">{fmtInt(d.lead_to_paid.referrers.leads)}</td><td className="r vcn-num">{fmtInt(d.lead_to_paid.referrers.paid)}</td><td className="r vcn-num"><b>{pct(k.leadToPaidReferrers)}</b></td></tr>
                <tr><td>Did not refer</td><td className="r vcn-num">{fmtInt(d.lead_to_paid.others.leads)}</td><td className="r vcn-num">{fmtInt(d.lead_to_paid.others.paid)}</td><td className="r vcn-num"><b>{pct(k.leadToPaidOthers)}</b></td></tr>
                <tr><td><b>All leads</b></td><td className="r vcn-num">{fmtInt(d.lead_to_paid.referrers.leads + d.lead_to_paid.others.leads)}</td>
                  <td className="r vcn-num">{fmtInt(d.lead_to_paid.referrers.paid + d.lead_to_paid.others.paid)}</td><td className="r vcn-num"><b>{pct(k.leadToPaidAll)}</b></td></tr>
              </tbody>
            </table>
            <p className="vrf-mut" style={{ marginTop: 12 }}>Most referrers must pay before they can refer, so their rate is high by design; read it as a trend, not proof.</p>
          </section>
        </div>

        <div className="vrf-grid two" style={{ marginBottom: 16 }}>
          <section className="vrf-box" aria-labelledby="vrf-weeks">
            <h2 id="vrf-weeks">Invites by week</h2>
            <p>By the week the invite was made (Monday to Sunday, IST).</p>
            {weeks.length === 0 ? <div className="vcn-empty"><b>No invites in this period.</b></div> : (
              <div className="vcn-scroll">
                <table className="vcn-t vrf-t" style={{ minWidth: 560 }} aria-label="Invites by week">
                  <thead><tr><th scope="col">Week</th><th scope="col" className="r">Invites</th><th scope="col" className="r">Sent</th><th scope="col" className="r">Opened</th>
                    <th scope="col" className="r">Signed up</th><th scope="col" className="r">Paid</th><th scope="col" className="r">Enrolled</th><th scope="col" className="r">Expired</th></tr></thead>
                  <tbody>
                    {weeks.map((w) => (
                      <tr key={w.week}><td>{weekLabel(w.week)}</td><td className="r vcn-num">{fmtInt(w.invites)}</td><td className="r vcn-num">{fmtInt(w.sent)}</td>
                        <td className="r vcn-num">{fmtInt(w.opened)}</td><td className="r vcn-num">{fmtInt(w.signed_up)}</td><td className="r vcn-num"><b>{fmtInt(w.paid)}</b></td>
                        <td className="r vcn-num">{fmtInt(w.enrolled)}</td><td className="r vcn-num">{fmtInt(w.expired)}</td></tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>

          <section className="vrf-box" aria-labelledby="vrf-pay">
            <h2 id="vrf-pay">VSAT payments by week: referral vs all</h2>
            <p>By the week of payment. Referral = a referred friend who paid (with the code, or while the invite was open).</p>
            {payWeeks.length === 0 ? <div className="vcn-empty"><b>No VSAT payments in this period.</b></div> : (
              <div className="vcn-scroll">
                <table className="vcn-t vrf-t" style={{ minWidth: 420 }} aria-label="VSAT payments by week">
                  <thead><tr><th scope="col">Week</th><th scope="col" className="r">All payments</th><th scope="col" className="r">From referral</th><th scope="col" className="r">Share</th></tr></thead>
                  <tbody>
                    {payWeeks.map((w) => (
                      <tr key={w.week}><td>{weekLabel(w.week)}</td><td className="r vcn-num">{fmtInt(w.all_paid)}</td><td className="r vcn-num"><b>{fmtInt(w.referral_paid)}</b></td>
                        <td className="r vcn-num">{pct(rate(w.referral_paid, w.all_paid))}</td></tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        </div>

        <div className="vrf-grid two">
          <section className="vrf-box" aria-labelledby="vrf-rw">
            <h2 id="vrf-rw">Rewards earned in the period</h2>
            <p>Cost counts approved and sent rewards only.</p>
            <dl className="vrf-kv">
              <dt>Earned (waiting for approval)</dt><dd>{fmtInt(d.rewards.earned)}</dd>
              <dt>Approved (to send)</dt><dd>{fmtInt(d.rewards.approved)}</dd>
              <dt>Sent</dt><dd>{fmtInt(d.rewards.sent)}</dd>
              <dt>Cancelled</dt><dd>{fmtInt(d.rewards.cancelled)}</dd>
              <dt>Cost (approved + sent)</dt><dd>{fmtInr(d.rewards.cost)}</dd>
            </dl>
          </section>

          <section className="vrf-box" aria-labelledby="vrf-att">
            <h2 id="vrf-att">Refused attempts and flagged payments</h2>
            <p>Which limits and checks people actually hit, by reason (successful invites and payments are not listed).</p>
            {d.attempts.length === 0 ? <div className="vcn-empty"><b>Nothing refused or flagged in this period.</b></div> : (
              <table className="vcn-t vrf-t" style={{ minWidth: 0 }} aria-label="Refused attempts and flagged payments">
                <thead><tr><th scope="col">Reason</th><th scope="col">Code</th><th scope="col" className="r">Times</th></tr></thead>
                <tbody>{d.attempts.map((a) => <tr key={a.code}><td>{attemptLabel(a.code)}</td><td><code>{a.code}</code></td><td className="r vcn-num">{fmtInt(a.n)}</td></tr>)}</tbody>
              </table>
            )}
          </section>
        </div>
      </>}
    </div>
  );
}
