/**
 * Referral · the reward menu on the referrer's page (referral_my_reward_menu: 0247, photos 0248, unseen 0253).
 *
 * The answer comes from the database through the Supabase API and is still parsed strictly:
 * an odd row is dropped, an odd number becomes 0, an odd shape becomes null (= "not available",
 * the page then simply leaves the rewards out). Everything here is pure and unit-tested; the
 * components only draw what these functions return.
 */
import { isRewardImagePath } from "./reward-image";
import { rupees } from "./view";

export type SlabKind = "each_paid" | "paid_milestone" | "each_enrolled";
/**
 * image (0248): the product photo's server-made path; present only when the reward has a valid one.
 * unseen (0253): how many of the referrer's earned rewards on this slab the page has not shown yet; present only when above 0.
 */
export type Slab = { kind: SlabKind; threshold: number | null; label: string; value: number; earned: number; image?: string; unseen?: number };
export type RewardMenu = { countedPaid: number; slabs: Slab[] };

const KIND_ORDER: Record<SlabKind, number> = { each_paid: 0, paid_milestone: 1, each_enrolled: 2 };
const MAX_SLABS = 30;

const obj = (v: unknown): Record<string, unknown> | null => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null);
const int = (v: unknown, max: number): number => {
  const n = typeof v === "number" ? v : typeof v === "string" && /^[0-9]{1,9}$/.test(v) ? Number(v) : NaN;
  return Number.isInteger(n) && n >= 0 && n <= max ? n : 0;
};
/** A ₹ value as the admin typed it (numeric in the database): whole rupees, 0 when missing or odd. */
const money = (v: unknown): number => {
  const n = typeof v === "number" ? v : typeof v === "string" && /^[0-9]{1,9}(\.[0-9]{1,4})?$/.test(v) ? Number(v) : NaN;
  return Number.isFinite(n) && n >= 0 && n <= 10_000_000 ? Math.round(n) : 0;
};

export function parseRewardMenu(data: unknown): RewardMenu | null {
  const d = obj(data);
  if (!d || d.ok !== true || !Array.isArray(d.slabs)) return null;
  const slabs: Slab[] = [];
  for (const raw of d.slabs.slice(0, MAX_SLABS)) {
    const r = obj(raw);
    if (!r) continue;
    const kind = r.kind;
    if (kind !== "each_paid" && kind !== "paid_milestone" && kind !== "each_enrolled") continue;
    const label = typeof r.label === "string" ? r.label.trim().slice(0, 120) : "";
    if (!label) continue;
    const threshold = kind === "paid_milestone" ? int(r.threshold, 1000) : null;
    if (kind === "paid_milestone" && !threshold) continue; // a milestone without a friend count cannot be shown
    const slab: Slab = { kind, threshold, label, value: money(r.value), earned: int(r.earned, 100_000) };
    if (isRewardImagePath(r.image)) slab.image = r.image; // anything else is dropped: the row shows its icon instead
    const unseen = Math.min(int(r.unseen, 100_000), slab.earned); // never more than what is earned
    if (unseen > 0) slab.unseen = unseen;
    slabs.push(slab);
  }
  // the database already sends reading order; sorting again keeps the page right if that ever changes (stable sort)
  slabs.sort((a, b) => KIND_ORDER[a.kind] - KIND_ORDER[b.kind] || (a.threshold ?? 0) - (b.threshold ?? 0));
  return { countedPaid: int(d.counted_paid, 1_000_000), slabs };
}

const esc = (s: string): string => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

/**
 * Split a reward into its ₹ value and its name for display, without saying the amount twice:
 *   ("₹500 Amazon voucher", 500)                          → ₹500 · "Amazon voucher"
 *   ("Apple iPad A16 or ₹30,000 Amazon gift card", 30000) → ₹30,000 · "Apple iPad A16 or Amazon gift card"
 *   ("OnePlus Nord Buds", 5000)                           → ₹5,000 · "OnePlus Nord Buds"
 *   (anything, 0)                                         → no value · the label as written
 */
export function rewardParts(label: string, value: number): { value: string | null; name: string } {
  if (!(value > 0)) return { value: null, name: label };
  const forms = [value.toLocaleString("en-IN"), value.toLocaleString("en-US"), String(value)].map(esc).join("|");
  const name = label.replace(new RegExp(`₹\\s?(?:${forms})(?![0-9,])`), " ").replace(/\s+/g, " ").trim();
  return name ? { value: rupees(value), name } : { value: null, name: label };
}

export type StreamItem = { value: string | null; name: string };

/** The chips that flow behind the invite form: every active reward, then the friend's own offer. */
export function streamItems(menu: RewardMenu | null, friendDiscount: number): StreamItem[] {
  if (!menu || menu.slabs.length === 0) return [];
  const items: StreamItem[] = menu.slabs.map((s) => rewardParts(s.label, s.value));
  if (friendDiscount > 0) items.push({ value: `${rupees(friendDiscount)} off`, name: "for your friend" });
  return items;
}

/**
 * One row of the stream: starts at a different reward per row and is long enough to fill a wide screen.
 * The row is always whole rounds of the rewards (7 rewards → 14 chips, never 8): the stream draws a row
 * several times back to back, so a row that stopped mid-round would end on the chip it starts with and
 * show the same reward twice side by side where the copies meet (owner, 16 Dec 2026).
 */
export function streamRow(items: StreamItem[], row: number, min = 8): StreamItem[] {
  const n = items.length;
  if (n === 0) return [];
  const start = (row * 3) % n;
  const length = n * Math.ceil(Math.max(min, n) / n);
  return Array.from({ length }, (_, i) => items[(start + i) % n]);
}

export type NextReward = { name: string; value: string | null; threshold: number; have: number; toGo: number; pct: number };

/** The first milestone the referrer has not reached yet (null: no milestone left, or none set). */
export function nextReward(menu: RewardMenu | null): NextReward | null {
  if (!menu) return null;
  const s = menu.slabs.find((x) => x.kind === "paid_milestone" && (x.threshold ?? 0) > menu.countedPaid);
  if (!s || !s.threshold) return null;
  const have = menu.countedPaid;
  return { ...rewardParts(s.label, s.value), threshold: s.threshold, have, toGo: s.threshold - have, pct: Math.round((have / s.threshold) * 100) };
}

export type RewardState = "earned" | "next" | "locked" | "open";
/** Names one active slab for referral_mark_rewards_seen (0253): kind + count, no ids. */
export type SeenSlab = { kind: SlabKind; threshold: number | null };
/** fresh: set only on an earned row that has rewards the page has not shown yet (it then plays its one-time animation). */
export type RewardRow = { key: string; when: string; name: string; value: string | null; state: RewardState; tag: string | null; top: boolean; image?: string; fresh?: SeenSlab };

const whenText = (s: Slab): string =>
  s.kind === "each_paid" ? "Every paid friend" : s.kind === "each_enrolled" ? "Every enrolled friend" : `${s.threshold} paid ${s.threshold === 1 ? "friend" : "friends"}`;

/**
 * The rewards list. A reward reads "earned" only when the referrer really has one from that slab
 * (never from the friend count alone: a cancelled reward, or a milestone added later, is not earned).
 */
export function rewardRows(menu: RewardMenu | null): RewardRow[] {
  if (!menu) return [];
  const next = menu.slabs.find((x) => x.kind === "paid_milestone" && (x.threshold ?? 0) > menu.countedPaid) ?? null;
  const max = Math.max(0, ...menu.slabs.map((s) => s.value));
  const topIdx = max > 0 && menu.slabs.filter((s) => s.value === max).length === 1 ? menu.slabs.findIndex((s) => s.value === max) : -1;
  return menu.slabs.map((s, i) => {
    const top = i === topIdx;
    let state: RewardState, tag: string | null;
    if (s.earned > 0) { state = "earned"; tag = s.kind === "paid_milestone" ? "Earned" : `${s.earned} earned`; }
    else if (s === next) { state = "next"; tag = `Next · ${(s.threshold ?? 0) - menu.countedPaid} to go`; }
    else if (s.kind === "paid_milestone" && (s.threshold ?? 0) > menu.countedPaid) { state = "locked"; tag = top ? "Top reward" : null; }
    else { state = "open"; tag = top ? "Top reward" : null; }
    const fresh = state === "earned" && (s.unseen ?? 0) > 0 ? { fresh: { kind: s.kind, threshold: s.threshold } } : {};
    return { key: `${s.kind}-${s.threshold ?? "x"}-${i}`, when: whenText(s), ...rewardParts(s.label, s.value), state, tag, top, ...(s.image ? { image: s.image } : {}), ...fresh };
  });
}

/** "No paid friends yet" · "1 friend has paid so far" · "4 friends have paid so far". */
export function paidLine(n: number): string {
  return n <= 0 ? "No paid friends yet" : n === 1 ? "1 friend has paid so far" : `${n.toLocaleString("en-IN")} friends have paid so far`;
}

/**
 * The body for referral_mark_rewards_seen (0253): { kind } for an "each" reward, { kind, threshold } for a milestone.
 * null for anything the database would refuse (so the page never sends it).
 */
export function seenBody(s: SeenSlab): { kind: SlabKind; threshold?: number } | null {
  if (s.kind === "paid_milestone") {
    return Number.isInteger(s.threshold) && (s.threshold as number) >= 1 && (s.threshold as number) <= 1000 ? { kind: s.kind, threshold: s.threshold as number } : null;
  }
  return s.kind === "each_paid" || s.kind === "each_enrolled" ? { kind: s.kind } : null;
}
