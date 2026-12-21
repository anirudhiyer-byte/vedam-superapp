"use client";

import { useEffect, useState } from "react";
import {
  REWARD_ACTION_LABEL, REWARD_STATUSES, REWARD_STATUS_LABEL, fmtInr, fmtInt, fmtWhen, referrerFlagNote, reviewBadges, rewardActions,
  type Reward, type RewardAction, type RewardList, type RewardStatus,
} from "@/lib/referral/admin";
import { rpc, type Client } from "./api";
import { Icon } from "../consultants/icons";
import { ErrBanner } from "../consultants/perf-ui";
import { ConfirmBox, OkBanner, Pill } from "./ui";

/**
 * Rewards Queue: rewards are created as Earned by the database when a friend pays / enrolls (0239). An admin approves,
 * then marks Sent after sending the voucher or gift (with a note such as the voucher id), or cancels. The allowed steps
 * are checked in the database (referral_admin_reward_set); sent and cancelled are final. Admin only.
 */

const PAGE = 100;
type Dlg = { w: Reward; to: RewardAction } | null;

export function ReferralRewards({ sb }: { sb: Client }) {
  const [tab, setTab] = useState<RewardStatus>("earned");
  const [page, setPage] = useState(0);
  const [data, setData] = useState<RewardList | null>(null);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState("");
  const [ok, setOk] = useState("");
  const [tick, setTick] = useState(0);
  const [dlg, setDlg] = useState<Dlg>(null);
  const [shownFor, setShownFor] = useState("");   // which tab + page the rows on screen belong to

  useEffect(() => setPage(0), [tab]);
  useEffect(() => {
    let on = true;
    setLoading(true);
    void rpc<RewardList>(sb, "referral_admin_rewards", { status: tab, limit: PAGE, offset: page * PAGE }).then((r) => {
      if (!on) return;
      setLoading(false);
      if (r.error || !r.data) { setErr(r.error ?? "Could not load the rewards."); return; }
      setErr(""); setData(r.data); setShownFor(`${tab}|${page}`);
    });
    return () => { on = false; };
  }, [sb, tab, page, tick]);
  useEffect(() => { if (!ok) return; const t = setTimeout(() => setOk(""), 4000); return () => clearTimeout(t); }, [ok]);

  // after a tab change, the old tab's rows are not shown (they would carry the wrong buttons) until the new ones arrive
  const fresh = shownFor === `${tab}|${page}`;
  const rows = fresh ? data?.rows ?? [] : [];
  const total = fresh ? data?.total ?? 0 : 0;
  const pages = Math.max(1, Math.ceil(total / PAGE));
  const first = !fresh && loading;
  const done = (msg: string) => { setDlg(null); setOk(msg); setTick((t) => t + 1); };

  return (
    <div className="vcn-page">
      <div className="vcn-head">
        <div>
          <h1 className="vcn-h1">Rewards Queue</h1>
          <p className="vcn-sub"><span>Rewards are earned automatically when a friend pays or enrolls. Approve them, send the reward, then mark them sent.</span></p>
        </div>
        <div className="vcn-tools">
          <button type="button" className="vcn-tb" onClick={() => setTick((t) => t + 1)} disabled={loading}><Icon n={loading ? "loader" : "refresh"} spin={loading} /> Refresh</button>
        </div>
      </div>

      <div className="vcn-tabs" role="tablist" aria-label="Reward status">
        {REWARD_STATUSES.map((s) => (
          <button key={s} type="button" role="tab" className="vcn-tab" aria-selected={tab === s} onClick={() => setTab(s)}>
            {REWARD_STATUS_LABEL[s]}{(data?.counts?.[s] ?? 0) > 0 && <span className="vcn-badge">{fmtInt(data!.counts[s])}</span>}
          </button>
        ))}
      </div>

      {err && <ErrBanner msg={err} onClose={() => setErr("")} />}
      {ok && <OkBanner msg={ok} onClose={() => setOk("")} />}

      <div className="vcn-card">
        <div className="vcn-scroll">
          <table className="vcn-t vrf-t" aria-label={`${REWARD_STATUS_LABEL[tab]} rewards`} aria-busy={loading}>
            <thead><tr>
              <th scope="col">Referrer</th><th scope="col">Contact (to send the reward)</th><th scope="col">Reward</th><th scope="col" className="r">Value</th>
              <th scope="col">For friend</th><th scope="col">Status</th><th scope="col">Earned</th>
              <th scope="col">{tab === "sent" ? "Sent" : tab === "cancelled" ? "Cancelled" : "Approved"}</th>
              <th scope="col">Note</th><th scope="col" className="r">Actions</th>
            </tr></thead>
            <tbody>
              {first && [0, 1, 2].map((i) => <tr key={i} className="vcn-skel" aria-hidden="true"><td colSpan={10}><i style={{ width: `${90 - i * 12}%` }} /></td></tr>)}
              {data && fresh && rows.length === 0 && (
                <tr><td className="msg" colSpan={10}><div className="vcn-empty"><b>No {REWARD_STATUS_LABEL[tab].toLowerCase()} rewards.</b>
                  <span>{tab === "earned" ? "New rewards appear here when a referred friend pays or enrolls." : "Nothing here yet."}</span></div></td></tr>
              )}
              {rows.map((w) => (
                <tr key={w.id}>
                  <td><div className="vrf-cell2"><b>{w.referrer_name || "—"}</b><span className="vrf-mut"><code>{w.referrer_code}</code>{w.referrer_kind ? ` · ${w.referrer_kind === "campus" ? "Campus" : "Applicant"}` : ""}</span>
                    {referrerFlagNote(w) && <span className="vrf-mut" title="Review hint: how many of this referrer's invites show the same device or network as the referrer.">{referrerFlagNote(w)}</span>}</div></td>
                  <td><div className="vrf-cell2"><span>{w.referrer_email || "—"}</span><span className="vrf-mut">{w.referrer_phone || ""}</span></div></td>
                  <td>{w.reward_label}</td>
                  <td className="r vcn-num">{fmtInr(w.reward_value)}</td>
                  <td><div className="vrf-cell2"><span>{w.friend_name || <span className="vrf-mut">Milestone</span>}</span>
                    {reviewBadges(w).length > 0 && <span className="vrf-row" style={{ gap: 4 }}>{reviewBadges(w).map((bd) => <span key={bd.key} title={bd.title}><Pill k={bd.tone}>{bd.label}</Pill></span>)}</span>}</div></td>
                  <td><Pill k={w.status}>{REWARD_STATUS_LABEL[w.status]}</Pill></td>
                  <td>{fmtWhen(w.earned_at)}</td>
                  <td>{fmtWhen(w.status === "sent" ? w.sent_at : w.status === "cancelled" ? w.cancelled_at : w.approved_at)}</td>
                  <td style={{ whiteSpace: "normal", maxWidth: 240 }}>{w.note || <span className="vrf-mut">—</span>}</td>
                  <td className="act">
                    <div className="vcn-acts">
                      {rewardActions(w.status).map((a) => (
                        <button key={a} type="button" className={`vcn-ab${a === "cancelled" ? " dan" : " res"}`} onClick={() => setDlg({ w, to: a })}
                          aria-label={`${REWARD_ACTION_LABEL[a]}: ${w.reward_label} for ${w.referrer_name || w.referrer_code}`}>
                          <Icon n={a === "cancelled" ? "x" : "check"} size="s" /> {REWARD_ACTION_LABEL[a]}
                        </button>
                      ))}
                      {rewardActions(w.status).length === 0 && <span className="vrf-mut">Final</span>}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {total > PAGE && (
          <div className="vcn-pg">
            <div className="vcn-pg-l"><span className="vcn-pg-n">Showing {page * PAGE + 1}–{Math.min((page + 1) * PAGE, total)} of {fmtInt(total)}</span></div>
            <div className="vcn-pg-r">
              <button type="button" className="vcn-pb" onClick={() => setPage((p) => Math.max(0, p - 1))} disabled={page === 0 || loading} aria-label="Previous page"><Icon n="left" size="s" /></button>
              <span className="vcn-pg-n">Page {page + 1} of {pages}</span>
              <button type="button" className="vcn-pb" onClick={() => setPage((p) => Math.min(pages - 1, p + 1))} disabled={page >= pages - 1 || loading} aria-label="Next page"><Icon n="right" size="s" /></button>
            </div>
          </div>
        )}
      </div>

      {dlg && (
        <ConfirmBox
          title={`${REWARD_ACTION_LABEL[dlg.to]}: ${dlg.w.reward_label}?`}
          confirm={dlg.to === "cancelled" ? "Cancel reward" : REWARD_ACTION_LABEL[dlg.to]} dismiss="Close" danger={dlg.to === "cancelled"} onClose={() => setDlg(null)}
          field={dlg.to === "sent" ? { label: "Note (e.g. voucher id, courier)", max: 500 }
            : dlg.to === "cancelled" ? { label: "Reason", required: true, max: 500 } : { label: "Note", max: 500 }}
          body={dlg.to === "approved" ? <>Approve <b>{dlg.w.reward_label}</b> ({fmtInr(dlg.w.reward_value)}) for <b>{dlg.w.referrer_name || dlg.w.referrer_code}</b>. Send it next, then mark it sent.</>
            : dlg.to === "sent" ? <>Mark <b>{dlg.w.reward_label}</b> as sent to <b>{dlg.w.referrer_name || dlg.w.referrer_code}</b> ({dlg.w.referrer_email || dlg.w.referrer_phone || "no contact"}). This is final.</>
            : <>Cancel <b>{dlg.w.reward_label}</b> for <b>{dlg.w.referrer_name || dlg.w.referrer_code}</b>. This is final and cannot be undone.</>}
          onConfirm={async (note) => {
            const r = await rpc(sb, "referral_admin_reward_set", { id: dlg.w.id, status: dlg.to, ...(note ? { note } : {}) });
            if (r.error) return r.error;
            done(dlg.to === "approved" ? "Reward approved." : dlg.to === "sent" ? "Reward marked sent." : "Reward cancelled.");
            return null;
          }} />
      )}
    </div>
  );
}
