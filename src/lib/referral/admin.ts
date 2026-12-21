/**
 * Referral Program · admin pages (Growth → Marketing channels → Referral Channel). Pure helpers, unit-tested.
 *
 * Every check and every number is decided in the database (referral_admin_* in 0231 / 0239 / 0240, admin only). This
 * file only turns the answers into words, works out rates for the screen, and reads a pasted campus list before it is
 * sent (the database checks every row again).
 */
import { isRewardImagePath } from "./reward-image";

// ───────────────────────────── answers from the database ─────────────────────────────

export type RewardStatus = "earned" | "approved" | "sent" | "cancelled";
export const REWARD_STATUSES: readonly RewardStatus[] = ["earned", "approved", "sent", "cancelled"];

export type Referrer = {
  user_id: string; full_name: string | null; email: string | null; phone: string | null;
  kind: "campus" | "applicant"; code: string; status: "active" | "blocked"; status_reason: string | null;
  created_at: string; last_invite_at: string | null;
  invites: number; live: number; signed_up: number; paid: number; enrolled: number; expired: number;
  rewards_earned: number; rewards_approved: number; rewards_sent: number; reward_cost: number;
};
export type ReferrerList = { ok: true; total: number; rows: Referrer[] };

export type AdminInvite = {
  id: string; friend_name: string; friend_phone: string | null; friend_email: string | null; coupon_code: string;
  discount: number; status: string; send_status: string; expires_at: string; created_at: string; opened_at: string | null;
  signed_up_at: string | null; paid_at: string | null; enrolled_at: string | null; cancelled_at: string | null; cancel_reason: string | null;
};
export type InviteList = { ok: true; total: number; rows: AdminInvite[] };

export type Reward = {
  id: string; referrer_id: string; referrer_name: string | null; referrer_code: string; referrer_kind: string | null;
  referrer_email: string | null; referrer_phone: string | null; friend_name: string | null; reward_label: string;
  reward_value: number | null; status: RewardStatus; note: string | null; earned_at: string; approved_at: string | null;
  sent_at: string | null; cancelled_at: string | null;
  /** 0251 review flag for this reward's own invite; null for a milestone reward; absent before 0251. */
  review?: RewardReview | null;
  /** 0251: how many of this referrer's invites carry each flag. */
  referrer_flagged?: { same_device: number; same_network: number } | null;
};
export type RewardReview = { checked: boolean; same_device: boolean; same_network: boolean };
export type ReviewBadge = { key: "device" | "network" | "unchecked"; label: string; tone: string; title: string };

/**
 * The review badges of one reward (0251), strongest first. A hint for the admin, never a verdict:
 * "same network" is also what a real brother or room-mate on one Wi-Fi looks like.
 */
export function reviewBadges(w: Pick<Reward, "review">): ReviewBadge[] {
  const r = w.review;
  if (!r || typeof r !== "object") return [];
  const out: ReviewBadge[] = [];
  if (r.same_device === true) out.push({ key: "device", label: "Same device", tone: "blocked",
    title: "The friend's link or checkout was on the device this invite was made on. Check before you approve." });
  if (r.same_network === true) out.push({ key: "network", label: "Same network", tone: "earned",
    title: "Same internet address as the referrer. One home or hostel Wi-Fi is many people, so this is only a hint." });
  if (r.checked !== true && out.length === 0) out.push({ key: "unchecked", label: "Not checked", tone: "",
    title: "This invite was not made through the app (or is older than the check), so there is nothing to compare." });
  return out;
}

/** One line about the referrer's other invites (0251), or null when none is flagged. */
export function referrerFlagNote(w: Pick<Reward, "referrer_flagged">): string | null {
  const f = w.referrer_flagged;
  const dev = Number(f?.same_device) || 0, net = Number(f?.same_network) || 0;
  const friends = (n: number) => `${n} ${n === 1 ? "friend" : "friends"}`;
  if (dev > 0 && net > 0) return `${friends(dev)} on the same device, ${net} on the same network`;
  if (dev > 0) return `${friends(dev)} on the same device`;
  if (net > 0) return `${friends(net)} on the same network`;
  return null;
}
export type RewardList = { ok: true; total: number; counts: Record<RewardStatus, number>; rows: Reward[] };

export type SlabKind = "each_paid" | "paid_milestone" | "each_enrolled";
/** image_path (0248): the reward's product photo in the referral-rewards bucket, or null. */
export type Slab = { id: string; kind: SlabKind; threshold: number | null; reward_label: string; reward_value: number | null; active: boolean; updated_at: string; image_path?: string | null };

export type CampusStudent = { id: string; email: string | null; mobile: string | null; full_name: string | null; campus: string | null; linked: boolean; linked_at: string | null; added_at: string };
export type CampusList = { ok: true; total: number; rows: CampusStudent[] };

export type Funnel = { invites: number; sent: number; opened: number; signed_up: number; paid: number; enrolled: number; expired: number; not_sent: number; cancelled: number };
export type WeekRow = { week: string; invites: number; sent: number; opened: number; signed_up: number; paid: number; enrolled: number; expired: number };
export type PayWeek = { week: string; all_paid: number; referral_paid: number };
export type Perf = {
  ok: true; from: string | null; to: string | null; funnel: Funnel; weekly: WeekRow[];
  payments: { all_paid: number; referral_paid: number; weekly: PayWeek[] };
  rewards: { earned: number; approved: number; sent: number; cancelled: number; cost: number; paid_friends: number; enrolled_friends: number };
  attempts: { code: string; n: number }[];
  lead_to_paid: { referrers: { leads: number; paid: number }; others: { leads: number; paid: number } };
};

/** A database answer `{ ok:false, error }` or a raised error message → one sentence for the banner. Fixed words only. */
export function adminError(code: string | null | undefined): string {
  switch ((code ?? "").toLowerCase()) {
    case "forbidden": return "Only admins can open the Referral Channel.";
    case "not_found": return "That item no longer exists. Refresh the page.";
    case "bad_transition": return "That step is not allowed any more (someone may have changed it). Refresh the page.";
    case "duplicate_slab": return "A reward like this already exists. Edit that one instead.";
    case "bad_image": return "That photo could not be used. Upload it again.";
    case "bad_kind": return "Pick when the reward is earned.";
    case "bad_threshold": return "Enter the number of paid friends (1 to 1000).";
    case "bad_label": return "Enter what the reward is (1 to 120 characters).";
    case "bad_value": return "That value is not allowed. Check it and try again.";
    case "bad_key": return "That setting can't be changed here.";
    case "bad_status": return "Pick active or blocked.";
    case "bad_date": return "Check the dates: the start must be on or before the end.";
    case "missing_rows": return "Paste at least one e-mail.";
    case "too_many_rows": return "Too many rows: import up to 5,000 at a time.";
    case "missing_ids": case "bad_id": case "bad_user_id": case "bad_referrer_id": case "bad_request":
      return "Something in the request was not right. Refresh the page and try again.";
    case "network": return "Could not reach the server. Check your connection and try again.";
    default: return "Something went wrong. Please try again.";
  }
}

// ───────────────────────────── words for statuses and codes ─────────────────────────────

export const INVITE_STATUS_LABEL: Record<string, string> = {
  created: "Created", sent: "Sent", opened: "Opened", signed_up: "Signed up", paid: "Paid", enrolled: "Enrolled",
  expired: "Expired", cancelled: "Cancelled",
};
export const inviteStatusLabel = (s: string, cancelReason?: string | null) =>
  s === "cancelled" && cancelReason === "not_sent" ? "Not sent" : INVITE_STATUS_LABEL[s] ?? s;

export const REWARD_STATUS_LABEL: Record<RewardStatus, string> = { earned: "Earned", approved: "Approved", sent: "Sent", cancelled: "Cancelled" };

export const SLAB_KIND_LABEL: Record<SlabKind, string> = {
  each_paid: "Each friend who pays", paid_milestone: "When paid friends reach", each_enrolled: "Each friend who enrolls",
};
export const slabRule = (s: Pick<Slab, "kind" | "threshold">) =>
  s.kind === "paid_milestone" ? `${SLAB_KIND_LABEL.paid_milestone} ${s.threshold ?? "?"}` : SLAB_KIND_LABEL[s.kind];

/** Refused invite attempts, as admins read them (internal page: the exact reason is fine here). */
export const ATTEMPT_LABEL: Record<string, string> = {
  FRIEND_NOT_NEW: "Friend already paid, already invited, or already a lead",
  SELF_REFERRAL: "Tried to refer themselves",
  RATE_LIMITED: "Too many tries (attempt limit)",
  DAILY_LIMIT: "Daily invite limit reached",
  LIVE_LIMIT: "Too many open invites",
  RESEND_LIMIT: "Re-send limit reached",
  BAD_NAME: "Name refused (numbers, links or symbols)",
  BAD_PHONE: "Phone number not valid",
  BAD_EMAIL: "E-mail not valid",
  CONTACT_REQUIRED: "No phone or e-mail given",
  NOT_ELIGIBLE: "Not allowed to refer",
  BLOCKED: "Referrer is blocked",
  REFERRAL_OFF: "Program switched off",
  NOT_LOGGED_IN: "Not logged in",
  BAD_REQUEST: "Bad request",
  EXPIRED: "Friend paid after the invite ended",
  PAID_INTERNAL: "Staff friend paid (no reward)",
  PAID_BLOCKED: "Friend of a blocked referrer paid (no reward)",
  PAID: "Friend paid (credited)",
  ENROLLED: "Friend enrolled (credited)",
  ALREADY_DONE: "Payment step ran twice (ignored)",
  PAID_HOOK_ERROR: "Error in the paid step (payment kept)",
  ENROLLED_HOOK_ERROR: "Error in the enrolled step (enrolment kept)",
};
export const attemptLabel = (code: string) => ATTEMPT_LABEL[code] ?? code;

// ───────────────────────────── rewards queue ─────────────────────────────

export type RewardAction = "approved" | "sent" | "cancelled";
/** The steps the database allows from each status (referral_admin_reward_set): sent and cancelled are final. */
export function rewardActions(s: RewardStatus): RewardAction[] {
  if (s === "earned") return ["approved", "cancelled"];
  if (s === "approved") return ["sent", "cancelled"];
  return [];
}
export const REWARD_ACTION_LABEL: Record<RewardAction, string> = { approved: "Approve", sent: "Mark sent", cancelled: "Cancel" };

// ───────────────────────────── numbers ─────────────────────────────

/** n ÷ d, or null when there is nothing to divide by. */
export const rate = (n: number, d: number): number | null => (d > 0 && Number.isFinite(n) ? n / d : null);
/** 0.125 → "12.5%"; null → "—". */
export function pct(r: number | null): string {
  if (r === null || !Number.isFinite(r)) return "—";
  const v = Math.round(r * 1000) / 10;   // one decimal
  return `${Number.isInteger(v) ? v.toFixed(0) : v.toFixed(1)}%`;
}
export const fmtInt = (n: number | null | undefined) => (n === null || n === undefined || !Number.isFinite(Number(n)) ? "—" : Math.round(Number(n)).toLocaleString("en-IN"));
export const fmtInr = (n: number | null | undefined) => (n === null || n === undefined || !Number.isFinite(Number(n)) ? "—" : `₹${Math.round(Number(n)).toLocaleString("en-IN")}`);

export type FunnelStep = { key: keyof Funnel; label: string; n: number; ofInvites: number | null; ofPrev: number | null };
/** Funnel rows in order: each with its share of invites and of the step before it. */
export function funnelSteps(f: Funnel): FunnelStep[] {
  const order: [keyof Funnel, string][] = [
    ["invites", "Invites made"], ["sent", "Sent"], ["opened", "Opened the link"], ["signed_up", "Signed up"], ["paid", "Paid"], ["enrolled", "Enrolled"],
  ];
  return order.map(([key, label], i) => ({
    key, label, n: f[key],
    ofInvites: i === 0 ? null : rate(f[key], f.invites),
    ofPrev: i === 0 ? null : rate(f[key], f[order[i - 1][0]]),
  }));
}

/** The headline numbers of Referral Performance (roadmap "How we measure"). */
export function perfKpis(p: Perf) {
  const lp = p.lead_to_paid;
  return {
    inviteToPaid: rate(p.funnel.paid, p.funnel.sent),
    expiredShare: rate(p.funnel.expired, p.funnel.invites),
    referralShare: rate(p.payments.referral_paid, p.payments.all_paid),
    costPerPaid: rate(p.rewards.cost, p.rewards.paid_friends),
    costPerEnrolled: rate(p.rewards.cost, p.rewards.enrolled_friends),
    leadToPaidReferrers: rate(lp.referrers.paid, lp.referrers.leads),
    leadToPaidOthers: rate(lp.others.paid, lp.others.leads),
    leadToPaidAll: rate(lp.referrers.paid + lp.others.paid, lp.referrers.leads + lp.others.leads),
  };
}

/** "2026-12-14" (a Monday) → "14 Dec – 20 Dec 2026". */
export function weekLabel(monday: string): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(monday);
  if (!m) return monday;
  const a = new Date(Date.UTC(+m[1], +m[2] - 1, +m[3]));
  const b = new Date(a.getTime() + 6 * 86400000);
  const f = (d: Date, y: boolean) => d.toLocaleDateString("en-GB", { day: "numeric", month: "short", ...(y ? { year: "numeric" } : {}), timeZone: "UTC" });
  return `${f(a, false)} – ${f(b, true)}`;
}

/** A timestamp shown in IST: "15 Dec 2026, 3:40 pm"; empty → "—". */
export function fmtWhen(iso: string | null | undefined): string {
  if (!iso) return "—";
  const t = Date.parse(iso);
  if (!Number.isFinite(t)) return "—";
  return new Date(t).toLocaleString("en-IN", { day: "numeric", month: "short", year: "numeric", hour: "numeric", minute: "2-digit", hour12: true, timeZone: "Asia/Kolkata" });
}

// ───────────────────────────── settings ─────────────────────────────

export type Settings = Record<string, string>;

/** Settings an admin may change from the page (owner's choice, 15 Dec 2026). */
export const EDITABLE_SETTINGS = ["referral_live", "referral_send", "referral_wa_template", "referral_paid_wa_template", "referral_test_email", "referral_test_phone"] as const;
export type EditableKey = (typeof EDITABLE_SETTINGS)[number];

/** Shown, not changed here (Ma'am's decisions and our defaults; changed in the database with the owner's OK). */
export const READONLY_SETTINGS: { key: string; label: string; show: (v: string) => string }[] = [
  { key: "referral_friend_discount", label: "Friend's discount", show: (v) => fmtInr(Number(v)) },
  { key: "referral_valid_hours", label: "Invite lasts", show: (v) => `${v} hours` },
  { key: "referral_applicant_rule", label: "Applicants who may refer", show: (v) => (v === "paid" ? "Paid the VSAT fee" : v === "registered" ? "Registered" : v) },
  { key: "referral_new_lead_only", label: "Only friends new to Vedam", show: (v) => (v === "on" ? "Yes" : "No (anyone who has not paid)") },
  { key: "referral_resend_limit", label: "Re-sends per friend", show: (v) => v },
  { key: "referral_daily_invite_cap", label: "Invites per referrer per day", show: (v) => v },
  { key: "referral_live_invite_cap", label: "Open invites per referrer", show: (v) => v },
];

export const LIVE_OPTIONS = [
  { v: "off", label: "Off", hint: "Nobody can refer. Links and codes already sent still work until they end." },
  { v: "campus", label: "Campus pilot", hint: "Only campus students on the list below can refer." },
  { v: "on", label: "On", hint: "Campus students on the list and paid applicants can refer." },
] as const;
export const SEND_OPTIONS = [
  { v: "off", label: "Off", hint: "No WhatsApp or e-mail goes out. Invites wait in the queue." },
  { v: "test", label: "Test", hint: "Every message goes only to the test e-mail / phone below." },
  { v: "live", label: "Live", hint: "Messages go to the real friends and referrers." },
] as const;

/** A quick check before saving (the database checks again and decides). Returns the value to send, or an error. */
export function checkSetting(key: EditableKey, raw: string): { ok: true; value: string } | { ok: false; error: string } {
  const v = raw.trim().toLowerCase();
  switch (key) {
    case "referral_live": return ["off", "campus", "on"].includes(v) ? { ok: true, value: v } : { ok: false, error: "Pick Off, Campus pilot or On." };
    case "referral_send": return ["off", "test", "live"].includes(v) ? { ok: true, value: v } : { ok: false, error: "Pick Off, Test or Live." };
    case "referral_wa_template":
    case "referral_paid_wa_template":
      if (v === "" || v === "none") return { ok: true, value: "none" };
      return /^[a-z0-9_]{1,128}$/.test(v) ? { ok: true, value: v } : { ok: false, error: "Template names use small letters, digits and _ only." };
    case "referral_test_email":
      if (v === "" || v === "none") return { ok: true, value: "none" };
      return v.length <= 254 && EMAIL.test(v) ? { ok: true, value: v } : { ok: false, error: "Enter a valid e-mail." };
    case "referral_test_phone": {
      if (v === "" || v === "none") return { ok: true, value: "none" };
      const d = v.replace(/[\s()-]/g, "").replace(/^\+/, "");
      const ten = d.length === 12 && d.startsWith("91") ? d.slice(2) : d;
      return /^[6-9]\d{9}$/.test(ten) ? { ok: true, value: `91${ten}` } : { ok: false, error: "Enter a 10-digit Indian mobile number." };
    }
  }
}
/** "none" is how the database stores "not set". */
export const settingShown = (v: string | undefined) => (!v || v === "none" ? "" : v);

// ───────────────────────────── campus list import ─────────────────────────────

/** Same rule as the database (0231). */
export const EMAIL = /^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$/;
export const CAMPUS_IMPORT_MAX = 5000;

/** One CSV line → cells. Handles "quoted, cells" and "" inside quotes; tabs work too (paste from a sheet). */
export function splitCsvLine(line: string): string[] {
  const out: string[] = [];
  let cur = "", q = false;
  const sep = line.includes("\t") && !line.includes(",") ? "\t" : ",";
  for (let i = 0; i < line.length; i++) {
    const ch = line[i];
    if (q) {
      if (ch === '"' && line[i + 1] === '"') { cur += '"'; i++; }
      else if (ch === '"') q = false;
      else cur += ch;
    } else if (ch === '"') q = true;
    else if (ch === sep) { out.push(cur); cur = ""; }
    else cur += ch;
  }
  out.push(cur);
  return out.map((c) => c.trim());
}

export type CampusRow = { email?: string; mobile?: string; full_name?: string; campus?: string };
export type CampusParse = { rows: CampusRow[]; bad: { line: number; text: string }[]; dupes: number; tooMany: boolean };

/** A typed Indian mobile → its 10 digits, or null. Same rule as the database (comm__phone91, 0061): digits only, then
 *  10 digits starting 6–9, or 91 + those 10, or 0 + those 10. */
export function campusMobile(v: string): string | null {
  const d = v.replace(/[^0-9]/g, "");
  if (/^[6-9]\d{9}$/.test(d)) return d;
  if (/^91[6-9]\d{9}$/.test(d)) return d.slice(2);
  if (/^0[6-9]\d{9}$/.test(d)) return d.slice(1);
  return null;
}

const MOBILE_HEADS = new Set(["mobile", "mobileno", "mobilenumber", "phone", "phoneno", "phonenumber", "contact", "contactno", "contactnumber", "whatsapp"]);

/**
 * Pasted text (one student per line: e-mail, name, campus, mobile — or a CSV with a header that names those columns)
 * → rows to import. Each line needs a valid e-mail or a valid mobile (0250); a cell that is filled in but not valid makes
 * the line invalid (never silently dropped). E-mails are trimmed and lower-cased, mobiles kept as 10 digits.
 * A repeated student (same e-mail, or same mobile when there is no e-mail) keeps its last line; the same mobile on two
 * different e-mails in one paste is invalid (two students cannot share a number).
 * One pass: O(n) lines, two maps (student key → row, mobile → student key).
 */
export function parseCampusPaste(text: string): CampusParse {
  const lines = text.split(/\r?\n/).map((l, i) => ({ n: i + 1, t: l })).filter((l) => l.t.trim() !== "");
  let idx = { email: 0, name: 1, campus: 2, mobile: 3 };
  if (lines.length) {
    const head = splitCsvLine(lines[0].t).map((c) => c.toLowerCase().replace(/[^a-z]/g, ""));
    const e = head.findIndex((c) => c === "email" || c === "emailid" || c === "emailaddress");
    const mb = head.findIndex((c) => MOBILE_HEADS.has(c));
    if (e >= 0 || mb >= 0) {
      const nm = head.findIndex((c) => c === "name" || c === "fullname" || c === "studentname");
      const cp = head.findIndex((c) => c === "campus");
      idx = { email: e, name: nm, campus: cp, mobile: mb };
      lines.shift();
    }
  }
  const byKey = new Map<string, CampusRow>();
  const mobileOwner = new Map<string, string>();
  const bad: CampusParse["bad"] = [];
  let dupes = 0;
  for (const l of lines) {
    const cells = splitCsvLine(l.t);
    const cell = (i: number) => (i >= 0 ? (cells[i] ?? "").trim() : "");
    const rawEmail = cell(idx.email).toLowerCase();
    const rawMobile = cell(idx.mobile);
    const emailOk = rawEmail !== "" && rawEmail.length <= 254 && EMAIL.test(rawEmail);
    const mobile = rawMobile ? campusMobile(rawMobile) : null;
    if ((rawEmail && !emailOk) || (rawMobile && !mobile) || (!rawEmail && !rawMobile)) { bad.push({ line: l.n, text: l.t.slice(0, 80) }); continue; }
    const key = emailOk ? rawEmail : `m:${mobile}`;
    if (mobile && mobileOwner.has(mobile) && mobileOwner.get(mobile) !== key) { bad.push({ line: l.n, text: l.t.slice(0, 80) }); continue; }
    const row: CampusRow = {};
    if (emailOk) row.email = rawEmail;
    if (mobile) row.mobile = mobile;
    const name = cell(idx.name).slice(0, 120);
    const campus = cell(idx.campus).slice(0, 60);
    if (name) row.full_name = name;
    if (campus) row.campus = campus;
    if (byKey.has(key)) dupes++;
    byKey.set(key, row);
    if (mobile) mobileOwner.set(mobile, key);
  }
  const rows = [...byKey.values()];
  return { rows, bad, dupes, tooMany: rows.length > CAMPUS_IMPORT_MAX };
}

// ───────────────────────────── slab form ─────────────────────────────

/**
 * image_path (0248): leave it out to keep the reward's photo as it is (the On/Off switch does this); null removes the
 * photo; a server-made path (from the upload route) sets it.
 */
export type SlabDraft = { id?: string; kind: SlabKind; threshold: string; reward_label: string; reward_value: string; active: boolean; image_path?: string | null };
/** A quick check of the reward form (the database checks again). */
export function checkSlab(d: SlabDraft): { ok: true; body: Record<string, unknown> } | { ok: false; error: string } {
  const label = d.reward_label.trim();
  if (label.length < 1 || label.length > 120) return { ok: false, error: "Enter what the reward is (1 to 120 characters)." };
  let thr: number | null = null;
  if (d.kind === "paid_milestone") {
    if (!/^\d{1,4}$/.test(d.threshold.trim())) return { ok: false, error: "Enter the number of paid friends (1 to 1000)." };
    thr = Number(d.threshold.trim());
    if (thr < 1 || thr > 1000) return { ok: false, error: "Enter the number of paid friends (1 to 1000)." };
  }
  let val: number | null = null;
  const rv = d.reward_value.trim().replace(/[₹,\s]/g, "");
  if (rv !== "") {
    if (!/^\d{1,9}(\.\d{1,2})?$/.test(rv)) return { ok: false, error: "Enter the reward's value in rupees, or leave it empty." };
    val = Number(rv);
  }
  if (d.image_path !== undefined && d.image_path !== null && !isRewardImagePath(d.image_path)) {
    return { ok: false, error: "That photo could not be used. Upload it again." };
  }
  const body: Record<string, unknown> = { kind: d.kind, reward_label: label, active: d.active };
  if (d.id) body.id = d.id;
  if (thr !== null) body.threshold = thr;
  if (val !== null) body.reward_value = val;
  if (d.image_path !== undefined) body.image_path = d.image_path;
  return { ok: true, body };
}
