/**
 * VSAT pipeline · shared names, labels and checks for the admin panels.
 *
 * The database is the source of truth (migrations 0079–0081): it checks roles, stage rules,
 * reasons and every value again. These helpers only make the panels clear and catch obvious
 * mistakes before a round trip.
 */

/**
 * 0177 (owner's model, 25 Nov 2026): every outcome is a stage the admin picks —
 * cleared / not cleared (sat it, failed) / not appeared (did not turn up) — and counselling never rejects.
 */
export const STAGES = [
  "applied", "application_fee_paid",
  "booked", "eligible", "exam_taken", "vsat_cleared", "vsat_not_cleared", "vsat_not_appeared",
  "interview_scheduled", "interviewed", "pi_cleared", "pi_not_cleared", "pi_not_appeared",
  "counselling_scheduled", "counselled", "counselling_not_appeared", "offer_sent", "enrolled", "offer_lapsed", "offer_cancelled",
] as const;
export type Stage = (typeof STAGES)[number];

/** 0177: only Active (in progress) and On hold (paused); "not selected" / "absent" became stages. */
export const STATUSES = ["active", "on_hold"] as const;
export type Status = (typeof STATUSES)[number];

export const STAGE_LABEL: Record<Stage, string> = {
  applied: "Applied", application_fee_paid: "Fee paid",
  booked: "Booked", eligible: "Eligible", exam_taken: "Exam taken", vsat_cleared: "VSAT cleared",
  vsat_not_cleared: "VSAT not cleared", vsat_not_appeared: "VSAT not appeared",
  interview_scheduled: "Interview scheduled", interviewed: "Interviewed", pi_cleared: "PI cleared",
  pi_not_cleared: "PI not cleared", pi_not_appeared: "PI not appeared",
  counselling_scheduled: "Counselling scheduled", counselled: "Counselled", counselling_not_appeared: "Counselling not appeared",
  offer_sent: "Offer sent", enrolled: "Enrolled", offer_lapsed: "Offer lapsed", offer_cancelled: "Offer cancelled",
};

export const STATUS_LABEL: Record<Status, string> = { active: "Active", on_hold: "On hold" };

/** History rows written before 0177 can still hold the retired statuses — label those too. */
const RETIRED_STATUS_LABEL: Record<string, string> = { not_selected: "Not selected", absent: "Absent" };
export const statusLabel = (s: string | null | undefined): string =>
  !s ? "" : isStatus(s) ? STATUS_LABEL[s] : RETIRED_STATUS_LABEL[s] ?? s;

/** Failing a step (into one needs a reason, as "not selected" did). */
export const NOT_CLEARED_STAGES: readonly Stage[] = ["vsat_not_cleared", "pi_not_cleared"];
/** Every negative outcome; leaving one (reopening) needs a reason. */
export const NEGATIVE_STAGES: readonly Stage[] = ["vsat_not_cleared", "pi_not_cleared", "vsat_not_appeared", "pi_not_appeared", "counselling_not_appeared"];

/**
 * The Move-stage picker, grouped by step. Offer sent / lapsed / cancelled sit under Counselling as its sub-stages
 * (owner's model); they stay separate stages in the database because the offer deadline, the lapse job and the
 * fee check run on them (0144 / 0157).
 */
export const STAGE_GROUPS: readonly { label: string; stages: readonly Stage[] }[] = [
  { label: "Application", stages: ["applied", "application_fee_paid"] },
  { label: "VSAT", stages: ["booked", "eligible", "exam_taken", "vsat_cleared", "vsat_not_cleared", "vsat_not_appeared"] },
  { label: "Interview", stages: ["interview_scheduled", "interviewed", "pi_cleared", "pi_not_cleared", "pi_not_appeared"] },
  { label: "Counselling", stages: ["counselling_scheduled", "counselled", "counselling_not_appeared", "offer_sent", "offer_lapsed", "offer_cancelled"] },
  { label: "Enrolment", stages: ["enrolled"] },
];

/** Which stages each panel shows (trickle-down: a panel only lists students who reached it). */
export type PanelKey = "apps" | "exam" | "intv" | "couns";
export const PANEL_STAGES: Record<PanelKey, readonly Stage[]> = {
  apps: STAGES,
  exam: ["booked", "eligible", "exam_taken", "vsat_cleared", "vsat_not_cleared", "vsat_not_appeared"],
  intv: ["vsat_cleared", "interview_scheduled", "interviewed", "pi_cleared", "pi_not_cleared", "pi_not_appeared"],
  couns: ["pi_cleared", "counselling_scheduled", "counselled", "counselling_not_appeared", "offer_sent", "enrolled", "offer_lapsed", "offer_cancelled"],
};

export const STAGE_ORDER: Record<Stage, number> = {
  applied: 0, application_fee_paid: 1,
  booked: 2, eligible: 3, exam_taken: 4, vsat_cleared: 5, interview_scheduled: 6, interviewed: 7, pi_cleared: 8,
  counselling_scheduled: 9, counselled: 10, offer_sent: 11, enrolled: 12, offer_lapsed: 12, offer_cancelled: 12,
  vsat_not_appeared: 4, pi_not_appeared: 7, counselling_not_appeared: 10,
  vsat_not_cleared: 5, pi_not_cleared: 8,
};

/**
 * A closed attempt-1 state that qualifies for attempt 2 — mirrors the database's vsat__is_terminal_fail (0177):
 * any "not cleared" / "not appeared" stage. The old status combinations stay true for rows from before 0177.
 */
export function isTerminalFail(stage: string, status: string): boolean {
  if ((NEGATIVE_STAGES as readonly string[]).includes(stage)) return true;
  return status === "not_selected" && (stage === "exam_taken" || stage === "interviewed" || stage === "counselled");
}

export const isStage = (v: unknown): v is Stage => typeof v === "string" && (STAGES as readonly string[]).includes(v);
export const isStatus = (v: unknown): v is Status => typeof v === "string" && (STATUSES as readonly string[]).includes(v);

/**
 * Same rule as the database (vsat__move_checked, 0177): admin / admissions need a reason when moving back,
 * skipping a stage, putting On hold, rejecting (into a "not cleared" stage), reopening (out of any
 * "not cleared" / "not appeared" stage), or resuming a student who is On hold.
 */
export function needsReason(fromStage: Stage, fromStatus: Status, toStage: Stage, toStatus: Status): boolean {
  const a = STAGE_ORDER[fromStage], b = STAGE_ORDER[toStage];
  return b < a || b > a + 1 || toStatus === "on_hold"
    || (NOT_CLEARED_STAGES.includes(toStage) && toStage !== fromStage)
    || (NEGATIVE_STAGES.includes(fromStage) && toStage !== fromStage)
    || (fromStatus !== "active" && toStatus === "active");
}

/** Moving into a scheduled stage needs an assignment first — the panels do that through "Assign". */
export const NEEDS_ASSIGNMENT: Partial<Record<Stage, "interviewer" | "counsellor">> = {
  interview_scheduled: "interviewer", counselling_scheduled: "counsellor",
};

export type VsatRoles = { admin: boolean; roles: string[] };
export const canManage = (r: VsatRoles) => r.admin || r.roles.includes("admissions");

/**
 * The one admin page a VSAT team member who isn't Vedam staff / admin may open (middleware).
 * Exact match only — /admin/vsat-early, /admin/vsat-forms etc. stay admin-only.
 */
export const isVsatTeamPath = (path: string) => path === "/admin/vsat" || path === "/admin/vsat/";

/** vsat_my_roles() result → has any VSAT role (admin or an active team role). */
export function hasVsatRole(data: unknown): boolean {
  if (!data || typeof data !== "object") return false;
  const o = data as { admin?: unknown; roles?: unknown };
  return o.admin === true || (Array.isArray(o.roles) && o.roles.some((r) => typeof r === "string" && r.length > 0));
}

/** Panels each person sees in the rail. */
export function visiblePanels(r: VsatRoles): PanelKey[] {
  if (canManage(r)) return ["apps", "exam", "intv", "couns"];
  const out: PanelKey[] = [];
  if (r.roles.includes("interviewer")) out.push("intv");
  if (r.roles.includes("counsellor")) out.push("couns");
  return out;
}

/** Database error codes → plain English for the panels. Unknown codes show a generic message (never raw DB text). */
const ERRORS: Record<string, string> = {
  FORBIDDEN: "You don't have access to this student or action.",
  NOT_SIGNED_IN: "Please sign in again.",
  NOT_IN_PIPELINE: "This student isn't in the VSAT pipeline yet.",
  REASON_REQUIRED: "Please add a reason (at least 3 characters).",
  FEEDBACK_REQUIRED: "Pick the likeliness to pay (High, Medium or Low).",  // 0227 (production before Release A)
  REASON_TOO_LONG: "The reason is too long (500 characters max).",
  STAGE_CHANGED: "Someone else moved this student just now. Refresh and try again.",
  BAD_STAGE: "That stage doesn't exist.",
  BAD_STATUS: "That status doesn't exist.",
  NEEDS_INTERVIEWER: "Book the interview first (fill the row and press Send).",
  NEEDS_COUNSELLOR: "Book the counselling session first (fill the row and press Send).",
  NOT_AN_INTERVIEWER: "That person isn't an active interviewer.",
  NOT_A_COUNSELLOR: "That person isn't an active counsellor.",
  WRONG_STAGE: "The student isn't at the right stage for this.",
  SLOT_TAKEN: "That person already has another student at this time.",
  CAMPUS_MISSING: "The student has no campus yet, so the scholarship can't be calculated.",
  NO_OVERRIDE: "There's no override to remove.",
  NO_BAND: "This score doesn't fall in any scholarship band. Check the scholarship settings.",
  TOO_MANY_ROWS: "More than 5,000 students match. Narrow the filters and try again.",
  PAST_DATE: "Weights can only be added or changed from tomorrow onwards, so interviews already done keep their weights.",
  BAD_WEIGHTS: "The weights must add up to between 50% and 100%.",
  NO_ACCOUNT: "No Vedam One account uses this email. Ask the person to sign up first, then add them.",
  NOT_FOUND: "That item no longer exists. Refresh and try again.",
  BAD_REQUEST: "The app sent something unexpected. Refresh the page and try again.",
  COUNT_CHANGED: "The list changed since you previewed it. Preview again, then confirm.",
  // Profile Analysis (0191)
  WRONG_VSAT: "This student is not in the VSAT you picked. Pick their VSAT, or search in that VSAT.",
  // interviews (0140)
  SLOT_IN_PAST: "Pick a time in the future.",
  ALREADY_SCHEDULED: "Already has an interview booked. Open the student to move it.",
  ALREADY_INTERVIEWED: "This student has already been interviewed.",
  NO_INTERVIEW: "There's no interview booked for this student.",
  TOO_EARLY: "Done / No-show can be set once the interview has started.",
  LINK_IN_USE: "That meeting link is already used for another student at the same time.",
  NOTHING_TO_RETRY: "Nothing to retry: the Google Meet hasn't failed.",
  NO_FREE_SLOT: "The interviewer has no free time near this start. Pick another start time.",
  CLASH: "The interviewer has another student at this time.",
  NO_DRAFT: "Fill the interviewer, date and time first.",
  // interview campus (0210)
  CAMPUS_REQUIRED: "Pick the student's campus (Pune or Gurugram) before submitting the interview.",
  CAMPUS_ALREADY_SET: "The student already has a campus. Refresh the page to see it.",
  // counselling (0145)
  ALREADY_COUNSELLED: "This student's counselling is already saved.",
  // counselling override (0217)
  OVERRIDE_WITH_ADJUST: "Use the ±5 adjustment or the override, not both. Set the adjustment to 0 to override.",
  NO_COUNSELLING: "There's no counselling session booked for this student.",
  // offers (0144)
  NO_SCHOLARSHIP: "Save the counselling first: the offer needs the scholarship %.",
  ALREADY_RELEASED: "The offer is already released.",
  // Exam Evaluation · raise one student by hand (0172)
  NO_CUTOFF: "Decide this VSAT's cut-off first (Select for PI), then raise a student.",
  NO_RESULT: "This student has no exam result yet.",
  DISQUALIFIED: "This student is disqualified (proctoring). Change the proctoring verdict first.",
  NOT_ACTIVE: "This student is on hold, absent or not selected.",
  ALREADY_SELECTED: "This student is already at VSAT cleared or later.",
  NOT_ELIGIBLE: "This student is marked not eligible.",
  BELOW_CUTOFF: "The new VPS must be at least the VSAT's cut-off.",
  // counselling, owner's review (0184): online students only, on the counsellor's own Zoom link
  MODE_NOT_CHOSEN: "The student hasn't chosen online or offline counselling yet. Set the mode first.",
  // not raised since 0186 (an offline session is recorded); kept for the 0186 rollback
  MODE_OFFLINE: "The student chose offline counselling: no online invite is sent. They come on an offline date.",
  // not raised since 0244 (no Zoom link → Google Meet); kept for the 0244 rollback
  NO_ZOOM_LINK: "This counsellor has no Zoom link yet. An admin adds it under Counselling → Zoom links.",
  ALREADY_EXISTS: "That date is already on the list.",
  // Buckets (0188)
  LOCKED: "This VSAT's buckets are locked for this campus. Unlock them first (with a reason).",
  ALREADY_LOCKED: "These buckets are already locked.",
  NOT_LOCKED: "These buckets are not locked.",
  // OL Date Increase (0189)
  OFFER_NOT_ACTIVE: "The offer isn't live any more (lapsed, cancelled, paid or past its last date). A lapsed offer is re-opened with Move stage → Offer sent.",
  // sir's Confirmation column (0193)
  NO_ONLINE_BOOKING: "Confirmation is only for a booked online session (not offline, not cancelled). Book the online session first.",
  // Offer Tracker refunds (0271)
  NOT_PAID: "A refund is only for a student who has paid the seat fee.",
  ALREADY_REQUESTED: "A refund is already requested for this student.",
  ALREADY_REFUNDED: "This student's refund is already done.",
  AMOUNT_TOO_HIGH: "The refund can't be more than the seat fee paid.",
  NO_REFUND: "There is no refund request to withdraw.",
  REFUND_DONE: "A refund that is done can't be withdrawn.",
};
const FIELD_LABEL: Record<string, string> = {
  communication: "Communication", logic: "Logical reasoning", passion: "Passion for CS", achievements: "Achievements",
  why_program: "Why this program", cheating_seen: "Cheating seen", interviewer_verdict: "Your verdict",
  slot_datetime: "Slot", meet_link: "Meeting link", meeting_link: "Meeting link", chosen_step: "Scholarship step",
  actual_pct: "Actual %", special_rating: "Special rating", value: "Value", q: "Search",
  columns: "Columns", column: "Search column", values: "Search values", stages: "Stage", statuses: "Status",
  exam_date_ids: "VSAT", campuses: "Campus", filters: "Filters", purpose: "Purpose", application_ids: "Selection",
  programme_fee: "Programme fee", offer_days: "Days to pay", jee_floor_enabled: "JEE floor", effective_from: "Start date",
  w_communication: "Communication", w_logic: "Logical reasoning", w_passion: "Passion for CS", w_achievements: "Achievements",
  w_why_program: "Why this program", note: "Note", vps: "VPS", percentile: "Percentile", cleared_vps_cutoff: "Cut-off",
  email: "Email", role: "Role", campus: "Campus", exam_date_id: "VSAT", bands: "Bands",
  verdict: "Proctoring verdict", expected_count: "Count", apply: "Apply",
  duration_min: "Length", interviewer_id: "Interviewer", interviewer_ids: "Interviewer", counsellor_id: "Counsellor", attendance: "Status", track: "Panel",
  start: "Start time", auto_meet: "Google Meet", reason: "Reason", dry_run: "Preview",
  // 0184
  zoom_link: "Zoom link", date: "Date", mode: "Mode", feedback: "Likeliness to pay", parent_present: "Parent present",
  connected_students: "Already connected with existing students", heard_from: "Came to know about Vedam from",
  adjust_pct: "Adjustment", adjust_reason: "Reason for the adjustment",
  // 0217
  override_pct: "Override %", override_reason: "Reason for the override",
  // 0188
  arpu_target: "ARPU target", locked: "Lock",
  // 0189
  days: "Days to add",
  // 0193
  additional_comments: "Additional comments", proposed_fee: "Proposed fee", confirmation: "Confirmation",
  // 0271
  as_on: "Date", amount: "Refund amount", action: "Refund action", application_id: "Student",
};

export function errorText(raw: string | null | undefined): string {
  const m = String(raw ?? "").trim();
  if (ERRORS[m]) return ERRORS[m];
  const bad = /^BAD_VALUE: ([a-z_0-9]+)$/.exec(m);
  if (bad) return `Please check "${FIELD_LABEL[bad[1]] ?? bad[1].replace(/_/g, " ")}".`;
  // band / curve checks carry their own plain-English reason (fixed text written in the database)
  const rule = /^BAD_(BANDS|ANCHORS): ([A-Za-z0-9 %,.'()-]{1,120})$/.exec(m);
  if (rule) return `${rule[2].charAt(0).toUpperCase()}${rule[2].slice(1)}.`;
  const col = /^FORBIDDEN_COLUMN: ([a-z_0-9]+)$/.exec(m);
  if (col) return `You don't have access to the column "${col[1].replace(/_/g, " ")}".`;
  if (/^UNKNOWN_KEY/.test(m)) return "The app sent something unexpected. Refresh the page and try again.";
  return "Something went wrong. Please try again.";
}

/**
 * Interview form: five parts 1–5 (whole numbers) and cheating seen are required. 0166: the interviewer gives no
 * verdict (it is decided later from the scores); the field stays optional only for older saved forms.
 */
export type InterviewForm = {
  communication: number | null; logic: number | null; passion: number | null; achievements: number | null; why_program: number | null;
  cheating_seen: boolean | null; interviewer_verdict?: "selected" | "maybe" | "not_selected" | "";
};
export const PARTS = [
  ["communication", "Communication & behaviour"], ["logic", "Guesstimate & logical reasoning"], ["passion", "Passion & motivation for CS"],
  ["achievements", "Achievements & extracurriculars"], ["why_program", "Why this program"],
] as const;

export function interviewFormErrors(f: InterviewForm): string[] {
  const out: string[] = [];
  for (const [k, label] of PARTS) {
    const v = f[k];
    if (v === null || !Number.isInteger(v) || v < 1 || v > 5) out.push(`${label}: pick 1 to 5`);
  }
  if (f.cheating_seen === null) out.push("Cheating seen: pick yes or no");
  return out;
}

/** "2026-11-20" + "15:30" (IST) → ISO with +05:30, the only slot format the database accepts. */
export function istSlot(date: string, time: string): string | null {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || !/^\d{2}:\d{2}$/.test(time)) return null;
  const iso = `${date}T${time}:00+05:30`;
  return Number.isNaN(Date.parse(iso)) ? null : iso;
}

/** Meeting links must be https (the database refuses anything else). */
export const isHttpsLink = (v: string) => /^https:\/\/[a-z0-9.-]+\//i.test(v.trim());

export const fmtIst = (iso: string | null | undefined) =>
  iso ? new Date(iso).toLocaleString("en-IN", { timeZone: "Asia/Kolkata", dateStyle: "medium", timeStyle: "short" }) : "—";
