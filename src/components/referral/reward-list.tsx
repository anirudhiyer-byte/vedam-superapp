import { Award, Check, Lock, Target, Trophy } from "@/components/vsat/icons";
import { rewardImageUrl } from "@/lib/referral/reward-image";
import { nextReward, paidLine, rewardRows, type RewardMenu, type RewardRow, type RewardState, type SeenSlab } from "@/lib/referral/reward-menu";
import { CARD, H2, pill, type PillTone } from "@/components/referral/styles";
import { EarnedTick } from "@/components/referral/celebrate";

/**
 * Referral · "Your rewards": the next reward with progress, then every active reward
 * (presentation only: no data access). Every value is rendered as plain text (React escapes it).
 * No menu (not loaded, program has no rewards yet) → nothing is drawn; the rest of the page works.
 */

const TILE: Record<RewardState | "top", string> = {
  earned: "bg-[#e9f8f0] text-[#136339]",
  next: "bg-[#8a18ff] text-white",
  locked: "bg-[#f4f1f9] text-[#5f5778]",
  open: "bg-[#f4f1f9] text-[#5f5778]",
  top: "bg-[#fff3e6] text-[#8f5400]",
};
const TAG_TONE: Record<RewardState, PillTone> = { earned: "good", next: "accent", locked: "wait", open: "wait" };

/** onSeen (0253): called once per fresh earned reward when its celebration starts, to mark it as shown for the account. */
export function RewardList({ menu, onSeen }: { menu: RewardMenu | null; onSeen?: (s: SeenSlab) => void }) {
  const rows = rewardRows(menu);
  if (!menu || rows.length === 0) return null;
  const next = nextReward(menu);
  // once any reward has a photo, icon tiles take the photo's size so every name starts at the same place
  const withPhotos = rows.some((r) => rewardImageUrl(r.image) !== null);
  return (
    <section className={CARD} aria-labelledby="your-rewards-title">
      <div className="flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1.5">
        <h2 id="your-rewards-title" className={H2}>Your rewards</h2>
        <p className="text-[14px] text-[#5f5778]">{paidLine(menu.countedPaid)}</p>
      </div>

      {next && (
        <div className="mt-[18px] flex flex-wrap items-center gap-x-7 gap-y-3.5 rounded-[14px] bg-[#f7f2ff] px-5 py-[18px]">
          <div className="min-w-0 flex-[1_1_240px]">
            <div className="text-[12.5px] font-bold uppercase tracking-[0.08em] text-[#7312e0]">Next reward</div>
            <div className="mt-1 font-display text-[19px] font-bold leading-tight">{next.name}</div>
          </div>
          <div className="min-w-0 flex-[1_1_240px]">
            <div className="flex items-baseline justify-between gap-3 text-[14px] text-[#5f5778]">
              <span><strong className="font-bold text-[#1b1030]">{next.have} of {next.threshold}</strong> paid friends</span>
              <span>{next.toGo} to go</span>
            </div>
            <div className="mt-2 h-2 overflow-hidden rounded-full bg-[#e6dcf7]" role="progressbar" aria-label={`Progress to ${next.name}`} aria-valuemin={0} aria-valuemax={next.threshold} aria-valuenow={next.have}>
              <div className="h-full rounded-full bg-[linear-gradient(90deg,#f97d03,#8a18ff)]" style={{ width: `${next.pct}%` }} />
            </div>
          </div>
        </div>
      )}

      <ul className="mt-[18px]">
        {rows.map((r) => <Row key={r.key} row={r} wide={withPhotos} onSeen={onSeen} />)}
      </ul>
      <p className="border-t border-[#ece8f4] pt-3.5 text-[13px] leading-normal text-[#5f5778]">Milestones count friends who have paid the VSAT fee. The Vedam team confirms every reward.</p>
    </section>
  );
}

/**
 * A reward's product photo (0248). The state the icon used to show stays visible: a violet ring for the next reward,
 * a small green tick when earned (a short animation the first time this account sees it, see EarnedTick), a small lock
 * while locked. The photo is decoration (alt=""): the name is next to it.
 */
function Photo({ url, state, fresh, onSeen }: { url: string; state: RewardState; fresh?: SeenSlab; onSeen?: (s: SeenSlab) => void }) {
  const ring = state === "next" ? "border-[#8a18ff] ring-2 ring-[#8a18ff]/20" : "border-[#ebe6f3]";
  return (
    <span className={`relative grid h-12 w-12 shrink-0 place-items-center rounded-[14px] border bg-white sm:h-14 sm:w-14 ${ring}`}>
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img src={url} alt="" loading="lazy" decoding="async" className="h-full w-full rounded-[13px] object-contain p-1" />
      {state === "earned" && (
        <span className="absolute -bottom-1 -right-1 grid">
          <EarnedTick fresh={!!fresh} onSeen={fresh && onSeen ? () => onSeen(fresh) : undefined}><span className="grid h-5 w-5 place-items-center rounded-full bg-[#1f9d57] text-white ring-2 ring-white"><Check size={12} strokeWidth={2.6} /></span></EarnedTick>
        </span>
      )}
      {state === "locked" && <span className="absolute -bottom-1 -right-1 grid h-5 w-5 place-items-center rounded-full bg-[#f1eef6] text-[#5f5778] ring-2 ring-white"><Lock size={11} strokeWidth={2.2} /></span>}
    </span>
  );
}

function Row({ row, wide, onSeen }: { row: RewardRow; wide: boolean; onSeen?: (s: SeenSlab) => void }) {
  const tile = row.state === "earned" || row.state === "next" ? row.state : row.top ? "top" : row.state;
  const Icon = row.state === "earned" ? Check : row.state === "next" ? Target : row.top ? Trophy : row.state === "locked" ? Lock : Award;
  const photo = rewardImageUrl(row.image);
  const size = wide ? "h-12 w-12 rounded-[14px] sm:h-14 sm:w-14" : "h-[42px] w-[42px] rounded-[12px]";
  return (
    <li className="flex items-center gap-3.5 border-t border-[#ece8f4] py-3.5">
      {photo
        ? <Photo url={photo} state={row.state} fresh={row.fresh} onSeen={onSeen} />
        : <span className={`grid shrink-0 place-items-center ${size} ${TILE[tile]}`}><Icon size={wide ? 22 : 19} /></span>}
      <div className="min-w-0 flex-1">
        <div className="text-[13px] font-bold text-[#5f5778]">{row.when}</div>
        <div className="mt-0.5 flex flex-wrap items-center gap-x-2.5 gap-y-1.5">
          <span className="font-display text-[16px] font-semibold leading-snug">{row.name}</span>
          {row.tag && <span className={pill(TAG_TONE[row.state])}>{row.tag}</span>}
        </div>
      </div>
      {row.value && <div className="shrink-0 font-display text-[17px] font-bold tabular-nums">{row.value}</div>}
    </li>
  );
}
