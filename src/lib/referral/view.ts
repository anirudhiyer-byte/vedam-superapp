/**
 * Referral · reading referral_my_status / referral_my_invites (0231) for the screens.
 *
 * The answers come from the database through the Supabase API. They are still parsed
 * strictly here: a missing or odd value never reaches the page (unknown status → hidden
 * row, odd number → 0, odd shape → null = "not available"). Pure, unit-tested.
 */

export type MyStatus = {
  live: boolean;
  eligible: boolean;
  kind: "campus" | "applicant" | null;
  blocked: boolean;
  validHours: number;
  friendDiscount: number;
  dailyCap: number;
  invitesToday: number;
  liveCap: number;
  liveInvites: number;
};

const obj = (v: unknown): Record<string, unknown> | null => (v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : null);
const int = (v: unknown, max = 1_000_000): number => {
  const n = typeof v === "number" ? v : typeof v === "string" && /^[0-9]{1,9}$/.test(v) ? Number(v) : NaN;
  return Number.isInteger(n) && n >= 0 && n <= max ? n : 0;
};
const iso = (v: unknown): string | null => (typeof v === "string" && Number.isFinite(Date.parse(v)) ? v : null);
const text = (v: unknown, max: number): string => (typeof v === "string" ? v.slice(0, max) : "");

export function parseMyStatus(data: unknown): MyStatus | null {
  const d = obj(data);
  if (!d || d.ok !== true) return null;
  return {
    live: d.live === true,
    eligible: d.eligible === true,
    kind: d.kind === "campus" || d.kind === "applicant" ? d.kind : null,
    blocked: d.blocked === true,
    validHours: int(d.valid_hours, 720),
    friendDiscount: int(d.friend_discount),
    dailyCap: int(d.daily_cap, 100),
    invitesToday: int(d.invites_today),
    liveCap: int(d.live_cap, 200),
    liveInvites: int(d.live_invites),
  };
}

/** May this person see the "Refer a friend" entry points? */
export const canRefer = (s: MyStatus | null): boolean => !!s && s.live && s.eligible && !s.blocked;

/** Invites the referrer can still send right now (today's cap and the open-invite cap). */
export function invitesLeft(s: MyStatus): number {
  return Math.max(0, Math.min(s.dailyCap - s.invitesToday, s.liveCap - s.liveInvites));
}

export const INVITE_STATUSES = ["created", "sent", "opened", "signed_up", "paid", "enrolled", "expired", "cancelled", "not_sent"] as const;
export type InviteStatus = (typeof INVITE_STATUSES)[number];
const LIVE: readonly InviteStatus[] = ["created", "sent", "opened", "signed_up"];
export const isLive = (s: InviteStatus): boolean => LIVE.includes(s);

export type InviteRow = { id: string; friendName: string; contact: string; status: InviteStatus; expiresAt: string | null; createdAt: string | null };
export type RewardRow = { label: string; status: "earned" | "approved" | "sent"; earnedAt: string | null };
export type MyInvites = {
  totals: { referred: number; live: number; signedUp: number; paid: number; enrolled: number; expired: number };
  invites: InviteRow[];
  rewards: RewardRow[];
};

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function parseMyInvites(data: unknown): MyInvites | null {
  const d = obj(data);
  if (!d || d.ok !== true) return null;
  const t = obj(d.totals) ?? {};
  const invites: InviteRow[] = [];
  for (const raw of Array.isArray(d.invites) ? d.invites.slice(0, 200) : []) {
    const r = obj(raw);
    if (!r || typeof r.id !== "string" || !UUID.test(r.id)) continue;
    if (!(INVITE_STATUSES as readonly unknown[]).includes(r.status)) continue;
    invites.push({ id: r.id, friendName: text(r.friend_name, 80), contact: text(r.contact, 40), status: r.status as InviteStatus, expiresAt: iso(r.expires_at), createdAt: iso(r.created_at) });
  }
  const rewards: RewardRow[] = [];
  for (const raw of Array.isArray(d.rewards) ? d.rewards.slice(0, 100) : []) {
    const r = obj(raw);
    if (!r || (r.status !== "earned" && r.status !== "approved" && r.status !== "sent")) continue;
    const label = text(r.label, 120);
    if (!label) continue;
    rewards.push({ label, status: r.status, earnedAt: iso(r.earned_at) });
  }
  return {
    totals: { referred: int(t.referred), live: int(t.live), signedUp: int(t.signed_up), paid: int(t.paid), enrolled: int(t.enrolled), expired: int(t.expired) },
    invites,
    rewards,
  };
}

export type Tone = "wait" | "good" | "muted";

/** The pill on each referral. "created" = saved, message on its way (sending is its own step). */
export function statusLabel(s: InviteStatus): { text: string; tone: Tone } {
  switch (s) {
    case "created": return { text: "Sending", tone: "wait" };
    case "sent": return { text: "Sent", tone: "wait" };
    case "opened": return { text: "Opened", tone: "wait" };
    case "signed_up": return { text: "Signed up", tone: "wait" };
    case "paid": return { text: "Paid", tone: "good" };
    case "enrolled": return { text: "Enrolled", tone: "good" };
    case "expired": return { text: "Expired", tone: "muted" };
    case "cancelled": return { text: "Cancelled", tone: "muted" };
    case "not_sent": return { text: "Not sent", tone: "muted" }; // 0235: could not reach the friend (opted out / failed)
  }
}

export function rewardLabel(s: RewardRow["status"]): string {
  return s === "sent" ? "Sent to you" : s === "approved" ? "Approved" : "Being checked";
}

/** "1d 23h left" · "5h 12m left" · "12m left" · "less than a minute left"; null once it has ended. */
export function timeLeft(expiresAt: string | null, now: number): string | null {
  if (!expiresAt) return null;
  const ms = Date.parse(expiresAt) - now;
  if (!Number.isFinite(ms) || ms <= 0) return null;
  const mins = Math.floor(ms / 60000);
  if (mins < 1) return "less than a minute left";
  const d = Math.floor(mins / 1440), h = Math.floor((mins % 1440) / 60), m = mins % 60;
  if (d > 0) return `${d}d ${h}h left`;
  if (h > 0) return `${h}h ${m}m left`;
  return `${m}m left`;
}

/** "48 hours" · "1 hour" · "2 days" (whole days only when it divides evenly and is 3 days or more). */
export function validityText(hours: number): string {
  if (hours >= 72 && hours % 24 === 0) return `${hours / 24} days`;
  return hours === 1 ? "1 hour" : `${hours} hours`;
}

/** ₹ amount in Indian grouping, no decimals. */
export const rupees = (n: number): string => "₹" + Math.round(n).toLocaleString("en-IN");
