/**
 * Calling · Next Lead (migration 0243). The database decides everything again (calling_next_lead,
 * calling_dispose): allowed outcomes, reasons, callback inside calling hours and not in the past, the
 * 4-callback limit, ownership. This file only gives the caller console its labels and catches form
 * mistakes before the round trip. The lists here must match calling_dispose in 0243.
 */

export type Outcome =
  | "connected" | "not_connected" | "wrong_number" | "interested" | "not_interested" | "callback" | "dnd";

export type NotInterestedReason = "fees" | "location" | "jee" | "parents" | "other";

export const OUTCOMES: readonly { value: Outcome; label: string; hint: string }[] = [
  { value: "connected", label: "Connected", hint: "Spoke to them. Comes back in 24 hours." },
  { value: "not_connected", label: "Not connected", hint: "No answer / busy / switched off. Retried after the gap." },
  { value: "interested", label: "Interested", hint: "Wants to go ahead. Add a callback time if you promised one." },
  { value: "callback", label: "Callback", hint: "Promised a call at a set time. Stays with you." },
  { value: "not_interested", label: "Not interested", hint: "Closes the lead. Pick a reason." },
  { value: "wrong_number", label: "Wrong number", hint: "Closes the lead." },
  { value: "dnd", label: "Do not call (DND)", hint: "Closes the lead for good." },
];

export const NOT_INTERESTED_REASONS: readonly { value: NotInterestedReason; label: string }[] = [
  { value: "fees", label: "Fees" },
  { value: "location", label: "Location" },
  { value: "jee", label: "Going for JEE" },
  { value: "parents", label: "Parents not agreeing" },
  { value: "other", label: "Other" },
];

export const NOTE_MAX = 1000;
export const CALLBACK_LIMIT = 4; // first callback + 3 reschedules

const OUTCOME_SET = new Set<string>(OUTCOMES.map((o) => o.value));
const REASON_SET = new Set<string>(NOT_INTERESTED_REASONS.map((r) => r.value));

export type DispositionDraft = {
  outcome: string;
  reason: string;
  /** datetime-local value in IST, "YYYY-MM-DDTHH:MM"; "" = none */
  callbackLocal: string;
  note: string;
};

export type DisposeRequest = {
  lead_id: string;
  outcome: Outcome;
  reason?: NotInterestedReason;
  callback_at?: string;
  note?: string;
};

export type DispositionCheck =
  | { ok: true; request: DisposeRequest }
  | { ok: false; errors: Partial<Record<"outcome" | "reason" | "callback_at" | "note", string>> };

const LOCAL_RE = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})$/;

/** "2026-12-15T17:30" read as IST → ISO string with +05:30; anything else → null. */
export function istLocalToIso(v: string): string | null {
  const m = LOCAL_RE.exec(v.trim());
  if (!m) return null;
  const [, y, mo, d, h, mi] = m;
  const t = Date.UTC(+y, +mo - 1, +d, +h - 5, +mi - 30);
  const back = new Date(t + 330 * 60_000);
  if (back.getUTCFullYear() !== +y || back.getUTCMonth() !== +mo - 1 || back.getUTCDate() !== +d
      || back.getUTCHours() !== +h || back.getUTCMinutes() !== +mi) return null;
  return `${y}-${mo}-${d}T${h}:${mi}:00+05:30`;
}

/** A Date → "YYYY-MM-DDTHH:MM" in IST (for datetime-local min / defaults). */
export function toIstLocal(d: Date): string {
  const t = new Date(d.getTime() + 330 * 60_000);
  const p = (n: number) => String(n).padStart(2, "0");
  return `${t.getUTCFullYear()}-${p(t.getUTCMonth() + 1)}-${p(t.getUTCDate())}T${p(t.getUTCHours())}:${p(t.getUTCMinutes())}`;
}

/** An ISO time → "15 Dec, 5:30 pm" in IST; bad input → "". */
export function formatIst(iso: string | null | undefined): string {
  if (!iso) return "";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  return d.toLocaleString("en-IN", {
    timeZone: "Asia/Kolkata", day: "numeric", month: "short", hour: "numeric", minute: "2-digit", hour12: true,
  });
}

/**
 * Check the disposition form. Callback time: required for "callback", optional for "interested",
 * refused for the rest; must be in the future (the database also checks calling hours).
 */
export function checkDisposition(leadId: string, d: DispositionDraft, now: Date = new Date()): DispositionCheck {
  const errors: Partial<Record<"outcome" | "reason" | "callback_at" | "note", string>> = {};
  const outcome = d.outcome.trim();
  if (!OUTCOME_SET.has(outcome)) errors.outcome = "Pick what happened on the call.";

  const reason = d.reason.trim();
  if (outcome === "not_interested") {
    if (!REASON_SET.has(reason)) errors.reason = "Pick a reason.";
  }

  let callbackIso: string | null = null;
  const cbRaw = d.callbackLocal.trim();
  if (outcome === "callback" || outcome === "interested") {
    if (cbRaw) {
      callbackIso = istLocalToIso(cbRaw);
      if (!callbackIso) errors.callback_at = "Enter a valid date and time.";
      else if (new Date(callbackIso).getTime() <= now.getTime()) errors.callback_at = "Callback time is in the past.";
    } else if (outcome === "callback") {
      errors.callback_at = "Pick the callback date and time.";
    }
  }

  const note = d.note.trim();
  if (note.length > NOTE_MAX) errors.note = `Note is too long (max ${NOTE_MAX} characters).`;

  if (Object.keys(errors).length) return { ok: false, errors };
  const request: DisposeRequest = { lead_id: leadId, outcome: outcome as Outcome };
  if (outcome === "not_interested") request.reason = reason as NotInterestedReason;
  if (callbackIso) request.callback_at = callbackIso;
  if (note) request.note = note;
  return { ok: true, request };
}

/** "GOOGLE" / "google_ads" / " facebook " → "Google" / "Google Ads" / "Facebook". Display only. */
export function sourceLabel(v: string | null | undefined): string {
  const s = (v ?? "").trim().replace(/[_\s]+/g, " ");
  if (!s) return "";
  return s.toLowerCase().split(" ").map((w) => (w ? w[0].toUpperCase() + w.slice(1) : w)).join(" ");
}

export type LeadSource = {
  lead_source?: string | null; utm_source?: string | null; utm_medium?: string | null; utm_campaign?: string | null;
} | null | undefined;

/** One line for the card: "Website · Google / Cpc · Spring Campaign"; nothing known → "". */
export function sourceLine(src: LeadSource): string {
  if (!src) return "";
  const head = sourceLabel(src.lead_source);
  const utm = [sourceLabel(src.utm_source), sourceLabel(src.utm_medium)].filter(Boolean).join(" / ");
  const camp = sourceLabel(src.utm_campaign);
  return [head, utm, camp].filter(Boolean).join(" · ");
}

export const LEVEL_LABELS: Record<number, string> = {
  0: "Callback",
  1: "Hot · new",
  2: "Hot",
  3: "Fresh",
  4: "Retry",
  5: "Waiting",
};

export function levelLabel(level: number | null | undefined): string {
  return level == null ? "" : LEVEL_LABELS[level] ?? `Level ${level}`;
}

const ERRORS: Record<string, string> = {
  off: "Next Lead is switched off.",
  queue_off: "The calling queue is switched off. Ask your admin.",
  outside_hours: "Outside calling hours.",
  unknown_key: "Bad request.",
  bad_request: "Bad request.",
  invalid_value: "Some value is not valid.",
  callback_past: "Callback time is in the past.",
  callback_outside_hours: "Callback time is outside calling hours.",
  callback_limit: "Callback limit reached (first + 3 reschedules). Pick another outcome.",
  not_found: "This lead is no longer available.",
  not_your_lead: "This lead is not assigned to you any more.",
  not_in_queue: "This lead is not in the queue yet. Try again in a minute.",
  closed: "This lead is already closed.",
};

export function nextLeadError(code: string | null | undefined, extra?: { opens_at?: string | null; hours_start?: string; hours_end?: string }): string {
  if (code === "outside_hours" && extra?.opens_at) return `Outside calling hours. Opens ${formatIst(extra.opens_at)}.`;
  if (code === "callback_outside_hours" && extra?.hours_start && extra?.hours_end) {
    return `Callback time must be between ${extra.hours_start} and ${extra.hours_end} IST.`;
  }
  return (code && ERRORS[code]) || "Something went wrong. Try again.";
}
