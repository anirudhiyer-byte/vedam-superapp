import { Award } from "@/components/vsat/icons";
import { isLive, rewardLabel, statusLabel, timeLeft, type InviteRow, type MyInvites, type Tone } from "@/lib/referral/view";

/**
 * Referral · "My referrals" + "My rewards" lists (presentation only: no data access).
 * Every value is rendered as plain text (React escapes it); nothing is rendered as HTML.
 */

const card = "rounded-2xl border border-[#e9e4f2] bg-white p-5 shadow-[0_10px_30px_-22px_rgba(43,19,92,0.38)]";
const PILL: Record<Tone, string> = {
  wait: "bg-[#fff3e6] text-[#b26a00]",
  good: "bg-[#e9f8f0] text-[#177a46]",
  muted: "bg-[#f1eef6] text-[#7a7291]",
};

export function Referrals({ list, now }: { list: MyInvites | null; now: number }) {
  if (!list) {
    return <section className={`${card} mt-4`} role="alert"><p className="text-sm text-[#6c6485]">We couldn&apos;t load your referrals just now. Please refresh.</p></section>;
  }
  const { totals, invites, rewards } = list;
  return (
    <>
      <section className={`${card} mt-4`} aria-labelledby="my-referrals-title">
        <h2 id="my-referrals-title" className="font-display text-[17px] font-extrabold">My referrals</h2>
        <dl className="mt-3 grid grid-cols-3 gap-2.5">
          <Total label="Referred" value={totals.referred} />
          <Total label="Paid" value={totals.paid} />
          <Total label="Enrolled" value={totals.enrolled} />
        </dl>
        <div className="mt-4 flex flex-col gap-2.5">
          {invites.length === 0 ? (
            <div className="rounded-xl border border-dashed border-[#e9e4f2] px-3.5 py-8 text-center text-[13px] text-[#a79fbd]">No referrals yet. Friends you invite will show up here.</div>
          ) : (
            <ul className="flex flex-col gap-2.5">{invites.map((r) => <Row key={r.id} row={r} now={now} />)}</ul>
          )}
        </div>
      </section>

      {rewards.length > 0 && (
        <section className={`${card} mt-4`} aria-labelledby="my-rewards-title">
          <h2 id="my-rewards-title" className="font-display text-[17px] font-extrabold">My rewards</h2>
          <ul className="mt-3 flex flex-col gap-2.5">
            {rewards.map((w, i) => (
              <li key={`${w.label}-${w.earnedAt ?? i}-${i}`} className="flex items-center gap-3 rounded-xl border border-[#e9e4f2] p-3.5">
                <span className="grid h-9 w-9 shrink-0 place-items-center rounded-[10px] bg-[#f2ebfd] text-[#8a18ff]"><Award size={18} /></span>
                <span className="min-w-0 flex-1 font-display text-[14px] font-bold">{w.label}</span>
                <span className={`shrink-0 rounded-full px-[11px] py-[5px] text-[12px] font-bold ${w.status === "sent" ? PILL.good : PILL.wait}`}>{rewardLabel(w.status)}</span>
              </li>
            ))}
          </ul>
        </section>
      )}
    </>
  );
}

function Total({ label, value }: { label: string; value: number }) {
  return (
    <div className="flex flex-col-reverse rounded-xl border border-[#e9e4f2] px-3 py-3 text-center">
      <dt className="mt-0.5 text-[12px] font-semibold text-[#7a7291]">{label}</dt>
      <dd className="font-display text-[22px] font-extrabold tabular-nums">{value.toLocaleString("en-IN")}</dd>
    </div>
  );
}

function Row({ row, now }: { row: InviteRow; now: number }) {
  // the database marks an invite expired only when it is read; between reads the clock here does it
  const left = isLive(row.status) ? timeLeft(row.expiresAt, now) : null;
  const status = isLive(row.status) && row.expiresAt && !left ? "expired" : row.status;
  const pill = statusLabel(status);
  return (
    <li className="flex items-center gap-3 rounded-xl border border-[#e9e4f2] p-3.5">
      <div className="min-w-0 flex-1">
        <div className="truncate font-display text-[14px] font-bold">{row.friendName}</div>
        <div className="truncate text-xs text-[#6c6485]">{row.contact}{left ? ` · ${left}` : ""}</div>
      </div>
      <span className={`shrink-0 rounded-full px-[11px] py-[5px] text-[12px] font-bold ${PILL[pill.tone]}`}>{pill.text}</span>
    </li>
  );
}
