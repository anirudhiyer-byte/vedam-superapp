import { isLive, rewardLabel, statusLabel, timeLeft, type InviteRow, type MyInvites } from "@/lib/referral/view";
import { CARD, H2, pill } from "@/components/referral/styles";

/**
 * Referral · "My referrals" + "My rewards" lists (presentation only: no data access).
 * Every value is rendered as plain text (React escapes it); nothing is rendered as HTML.
 */

export function Referrals({ list, now }: { list: MyInvites | null; now: number }) {
  if (!list) {
    return <section className={CARD} role="alert"><p className="text-sm text-[#5f5778]">We couldn&apos;t load your referrals just now. Please refresh.</p></section>;
  }
  const { totals, invites, rewards } = list;
  return (
    <>
      <section className={CARD} aria-labelledby="my-referrals-title">
        <h2 id="my-referrals-title" className={H2}>My referrals</h2>
        <dl className="my-[18px] grid grid-cols-3">
          <Total label="Referred" value={totals.referred} />
          <Total label="Paid" value={totals.paid} good />
          <Total label="Enrolled" value={totals.enrolled} />
        </dl>
        {invites.length === 0 ? (
          <div className="border-t border-[#ece8f4] px-3.5 pb-2 pt-8 text-center text-[14px] text-[#5f5778]">No referrals yet. Friends you invite will show up here.</div>
        ) : (
          <ul>{invites.map((r) => <Row key={r.id} row={r} now={now} />)}</ul>
        )}
      </section>

      {rewards.length > 0 && (
        <section className={CARD} aria-labelledby="my-rewards-title">
          <h2 id="my-rewards-title" className={H2}>My rewards</h2>
          <ul className="mt-3.5">
            {rewards.map((w, i) => (
              <li key={`${w.label}-${w.earnedAt ?? i}-${i}`} className="flex items-center gap-3 border-t border-[#ece8f4] py-3.5 last:pb-0.5">
                <span className="min-w-0 flex-1 font-display text-[15px] font-semibold">{w.label}</span>
                <span className={pill(w.status === "sent" ? "good" : "wait")}>{rewardLabel(w.status)}</span>
              </li>
            ))}
          </ul>
        </section>
      )}
    </>
  );
}

function Total({ label, value, good }: { label: string; value: number; good?: boolean }) {
  return (
    <div className="flex flex-col-reverse border-l border-[#ece8f4] pl-4 first:border-l-0 first:pl-1">
      <dt className="mt-1 text-[13px] font-bold text-[#5f5778]">{label}</dt>
      <dd className={`font-display text-[28px] font-bold leading-none tabular-nums ${good && value > 0 ? "text-[#136339]" : ""}`}>{value.toLocaleString("en-IN")}</dd>
    </div>
  );
}

function Row({ row, now }: { row: InviteRow; now: number }) {
  // the database marks an invite expired only when it is read; between reads the clock here does it
  const left = isLive(row.status) ? timeLeft(row.expiresAt, now) : null;
  const status = isLive(row.status) && row.expiresAt && !left ? "expired" : row.status;
  const label = statusLabel(status);
  return (
    <li className="flex items-center gap-3 border-t border-[#ece8f4] py-3.5 last:pb-0.5">
      <div className="min-w-0 flex-1">
        <div className="truncate font-display text-[15px] font-semibold">{row.friendName}</div>
        <div className="mt-0.5 truncate text-[13px] text-[#5f5778]">{row.contact}{left ? ` · ${left}` : ""}</div>
      </div>
      <span className={pill(label.tone)}>{label.text}</span>
    </li>
  );
}
