"use client";

import { useEffect, useState } from "react";
import {
  fmtInr, fmtInt, fmtWhen, inviteStatusLabel, type AdminInvite, type InviteList, type Referrer, type ReferrerList,
} from "@/lib/referral/admin";
import { rpc, type Client } from "./api";
import { Icon } from "../consultants/icons";
import { ErrBanner, Loading, Modal, ModalHead } from "../consultants/perf-ui";
import { ConfirmBox, OkBanner, Pill } from "./ui";

/**
 * Referral Listing: one row per referrer with live counts (referral_admin_referrers, 0231), their invites
 * (referral_admin_invites) and Block / Unblock (referral_admin_set_referrer: blocking also cancels their open invites
 * and switches off those coupons, in the database). Search, filters and paging run in the database. Admin only.
 */

const PAGE = 100;
type Dlg = { k: "invites"; r: Referrer } | { k: "block"; r: Referrer } | { k: "unblock"; r: Referrer } | null;

export function ReferralListing({ sb }: { sb: Client }) {
  const [q, setQ] = useState("");
  const [search, setSearch] = useState("");
  const [kind, setKind] = useState("");
  const [status, setStatus] = useState("");
  const [page, setPage] = useState(0);
  const [data, setData] = useState<ReferrerList | null>(null);
  const [loading, setLoading] = useState(true);
  const [err, setErr] = useState("");
  const [ok, setOk] = useState("");
  const [tick, setTick] = useState(0);
  const [dlg, setDlg] = useState<Dlg>(null);

  // search runs 300 ms after typing stops
  useEffect(() => { const t = setTimeout(() => setSearch(q.trim()), 300); return () => clearTimeout(t); }, [q]);
  useEffect(() => setPage(0), [search, kind, status]);
  useEffect(() => {
    let on = true;
    setLoading(true);
    void rpc<ReferrerList>(sb, "referral_admin_referrers", { search, kind, status, limit: PAGE, offset: page * PAGE }).then((r) => {
      if (!on) return;
      setLoading(false);
      if (r.error || !r.data) { setErr(r.error ?? "Could not load the referrers."); return; }
      setErr(""); setData(r.data);
    });
    return () => { on = false; };
  }, [sb, search, kind, status, page, tick]);
  useEffect(() => { if (!ok) return; const t = setTimeout(() => setOk(""), 4000); return () => clearTimeout(t); }, [ok]);

  const rows = data?.rows ?? [];
  const total = data?.total ?? 0;
  const pages = Math.max(1, Math.ceil(total / PAGE));
  const first = data === null && loading;
  const anyFilter = !!(search || kind || status);
  const done = (msg: string) => { setDlg(null); setOk(msg); setTick((t) => t + 1); };

  return (
    <div className="vcn-page">
      <div className="vcn-head">
        <div>
          <h1 className="vcn-h1">Referral Listing</h1>
          <p className="vcn-sub"><span>One row per referrer: invites, friends who signed up, paid and enrolled, and rewards.{data ? ` ${fmtInt(total)} ${total === 1 ? "referrer" : "referrers"}.` : ""}</span></p>
        </div>
        <div className="vcn-tools">
          <button type="button" className="vcn-tb" onClick={() => setTick((t) => t + 1)} disabled={loading}><Icon n={loading ? "loader" : "refresh"} spin={loading} /> Refresh</button>
        </div>
      </div>

      <div className="vcn-top">
        <div className="vcn-filters" role="search">
          <div className="vcn-search">
            <Icon n="search" />
            <input className="vcn-in" type="search" placeholder="Search name, e-mail or referral code" aria-label="Search name, e-mail or referral code"
              value={q} onChange={(e) => setQ(e.target.value)} maxLength={120} />
          </div>
          <select className="vcn-sel" aria-label="Type" value={kind} onChange={(e) => setKind(e.target.value)}>
            <option value="">All types</option><option value="campus">Campus student</option><option value="applicant">Applicant</option>
          </select>
          <select className="vcn-sel" aria-label="Status" value={status} onChange={(e) => setStatus(e.target.value)}>
            <option value="">Active and blocked</option><option value="active">Active</option><option value="blocked">Blocked</option>
          </select>
        </div>
      </div>

      {err && <ErrBanner msg={err} onClose={() => setErr("")} />}
      {ok && <OkBanner msg={ok} onClose={() => setOk("")} />}
      <div className="vcn-tip">Counts include every invite as it stands now. Staff (@vedam.org) friends are left out only on Referral Performance.</div>

      <div className="vcn-card">
        <div className="vcn-scroll">
          <table className="vcn-t vrf-t" aria-label="Referrers" aria-busy={loading}>
            <thead>
              <tr>
                <th scope="col">Referrer</th><th scope="col">Type</th><th scope="col">Code</th><th scope="col">Status</th>
                <th scope="col" className="r">Invites</th><th scope="col" className="r">Open</th><th scope="col" className="r">Signed up</th>
                <th scope="col" className="r">Paid</th><th scope="col" className="r">Enrolled</th><th scope="col" className="r">Expired</th>
                <th scope="col" className="r">Rewards (earned · approved · sent)</th><th scope="col" className="r">Reward cost</th>
                <th scope="col">Last invite</th><th scope="col" className="r">Actions</th>
              </tr>
            </thead>
            <tbody>
              {first && [0, 1, 2, 3].map((i) => <tr key={i} className="vcn-skel" aria-hidden="true"><td colSpan={14}><i style={{ width: `${90 - i * 10}%` }} /></td></tr>)}
              {data && rows.length === 0 && (
                <tr><td className="msg" colSpan={14}>
                  <div className="vcn-empty">
                    <b>{anyFilter ? "No referrers match these filters." : "No referrers yet."}</b>
                    <span>{anyFilter ? "Change the search or filters." : "A referrer appears here after their first visit to Refer a friend."}</span>
                  </div>
                </td></tr>
              )}
              {rows.map((r) => (
                <tr key={r.user_id}>
                  <td><div className="vrf-cell2"><b>{r.full_name || "—"}</b><span className="vrf-mut">{r.email || "—"}{r.phone ? ` · ${r.phone}` : ""}</span></div></td>
                  <td><Pill k={r.kind}>{r.kind === "campus" ? "Campus student" : "Applicant"}</Pill></td>
                  <td><code>{r.code}</code></td>
                  <td>
                    <div className="vrf-cell2"><Pill k={r.status}>{r.status === "active" ? "Active" : "Blocked"}</Pill>
                      {r.status === "blocked" && r.status_reason && <span className="vrf-mut" title={r.status_reason}>{r.status_reason.slice(0, 40)}</span>}</div>
                  </td>
                  <td className="r vcn-num">{fmtInt(r.invites)}</td><td className="r vcn-num">{fmtInt(r.live)}</td>
                  <td className="r vcn-num">{fmtInt(r.signed_up)}</td><td className="r vcn-num"><b>{fmtInt(r.paid)}</b></td>
                  <td className="r vcn-num">{fmtInt(r.enrolled)}</td><td className="r vcn-num">{fmtInt(r.expired)}</td>
                  <td className="r vcn-num">{fmtInt(r.rewards_earned)} · {fmtInt(r.rewards_approved)} · {fmtInt(r.rewards_sent)}</td>
                  <td className="r vcn-num">{fmtInr(r.reward_cost)}</td>
                  <td>{fmtWhen(r.last_invite_at)}</td>
                  <td className="act">
                    <div className="vcn-acts">
                      <button type="button" className="vcn-ab" onClick={() => setDlg({ k: "invites", r })} aria-label={`Invites of ${r.full_name || r.code}`}><Icon n="eye" size="s" /> Invites</button>
                      {r.status === "active"
                        ? <button type="button" className="vcn-ab dan" onClick={() => setDlg({ k: "block", r })} aria-label={`Block ${r.full_name || r.code}`}><Icon n="x" size="s" /> Block</button>
                        : <button type="button" className="vcn-ab res" onClick={() => setDlg({ k: "unblock", r })} aria-label={`Unblock ${r.full_name || r.code}`}><Icon n="restore" size="s" /> Unblock</button>}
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

      {dlg?.k === "invites" && <InvitesModal sb={sb} r={dlg.r} onClose={() => setDlg(null)} />}
      {dlg?.k === "block" && (
        <ConfirmBox title={`Block ${dlg.r.full_name || dlg.r.code}?`} confirm="Block referrer" danger onClose={() => setDlg(null)}
          field={{ label: "Reason", placeholder: "e.g. invited own second number", max: 300 }}
          body={<>They can no longer send invites. Their <b>{fmtInt(dlg.r.live)} open {dlg.r.live === 1 ? "invite is" : "invites are"}</b> cancelled and those codes stop working.
            Friends who already paid stay paid but earn no new reward. You can unblock later; cancelled invites do not come back.</>}
          onConfirm={async (reason) => {
            const r = await rpc<{ cancelled_invites: number }>(sb, "referral_admin_set_referrer", { user_id: dlg.r.user_id, status: "blocked", reason });
            if (r.error) return r.error;
            done(`Blocked. ${fmtInt(r.data?.cancelled_invites ?? 0)} open ${r.data?.cancelled_invites === 1 ? "invite" : "invites"} cancelled.`);
            return null;
          }} />
      )}
      {dlg?.k === "unblock" && (
        <ConfirmBox title={`Unblock ${dlg.r.full_name || dlg.r.code}?`} confirm="Unblock" onClose={() => setDlg(null)}
          field={{ label: "Reason", max: 300 }}
          body="They can send invites again (if they are still allowed to refer). Invites cancelled when they were blocked stay cancelled."
          onConfirm={async (reason) => {
            const r = await rpc(sb, "referral_admin_set_referrer", { user_id: dlg.r.user_id, status: "active", reason });
            if (r.error) return r.error;
            done("Unblocked.");
            return null;
          }} />
      )}
    </div>
  );
}

function InvitesModal({ sb, r, onClose }: { sb: Client; r: Referrer; onClose: () => void }) {
  const [data, setData] = useState<InviteList | null>(null);
  const [err, setErr] = useState("");
  useEffect(() => {
    let on = true;
    void rpc<InviteList>(sb, "referral_admin_invites", { referrer_id: r.user_id, limit: 500 }).then((x) => {
      if (!on) return;
      if (x.error || !x.data) setErr(x.error ?? "Could not load the invites."); else setData(x.data);
    });
    return () => { on = false; };
  }, [sb, r.user_id]);
  const rows: AdminInvite[] = data?.rows ?? [];
  return (
    <Modal label={`Invites of ${r.full_name || r.code}`} onClose={onClose}>
      <ModalHead eyebrow="Invites" title={r.full_name || r.code} sub={data ? `${fmtInt(data.total)} ${data.total === 1 ? "invite" : "invites"}${data.total > rows.length ? ` · showing the latest ${rows.length}` : ""}` : undefined} onClose={onClose} />
      <div className="vcp-mb">
        {err && <div className="vrf-pad"><ErrBanner msg={err} /></div>}
        {!data && !err && <Loading text="Loading invites…" />}
        {data && rows.length === 0 && <div className="vcn-empty"><b>No invites yet.</b></div>}
        {rows.length > 0 && (
          <div className="vcn-scroll">
            <table className="vcn-t vrf-t" aria-label="Invites">
              <thead><tr>
                <th scope="col">Friend</th><th scope="col">Phone</th><th scope="col">E-mail</th><th scope="col">Code</th><th scope="col">Status</th>
                <th scope="col">Message</th><th scope="col">Made</th><th scope="col">Ends</th><th scope="col">Opened</th><th scope="col">Paid</th>
              </tr></thead>
              <tbody>
                {rows.map((i) => {
                  const st = i.status === "cancelled" && i.cancel_reason === "not_sent" ? "not_sent" : i.status;
                  return (
                    <tr key={i.id}>
                      <td><b>{i.friend_name}</b></td><td>{i.friend_phone || "—"}</td><td>{i.friend_email || "—"}</td><td><code>{i.coupon_code}</code></td>
                      <td><Pill k={st}>{inviteStatusLabel(i.status, i.cancel_reason)}</Pill></td>
                      <td>{i.send_status === "sent" ? "Sent" : i.send_status === "failed" ? "Failed" : "Waiting"}</td>
                      <td>{fmtWhen(i.created_at)}</td><td>{fmtWhen(i.expires_at)}</td><td>{fmtWhen(i.opened_at)}</td><td>{fmtWhen(i.paid_at)}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </div>
    </Modal>
  );
}
