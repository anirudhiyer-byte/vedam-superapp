/**
 * Calling · Smart Queue settings (migration 0241). The database checks every value again
 * (calling_settings_save: whole numbers, HH:MM, ranges, start before end); this file only gives the
 * admin form its fields and catches mistakes before the round trip. The ranges here must match the
 * CHECKs on public.calling_settings.
 */

export type QueueSettingKey =
  | "lease_min" | "sla_min" | "callback_grace_min" | "max_attempts" | "retry_gap_min"
  | "fresh_quota" | "caller_capacity" | "hours_start" | "hours_end";

export type QueueSettingField =
  | { key: QueueSettingKey; kind: "int"; label: string; hint: string; min: number; max: number }
  | { key: QueueSettingKey; kind: "time"; label: string; hint: string; min: string; max: string };

export const QUEUE_SETTING_FIELDS: readonly QueueSettingField[] = [
  { key: "lease_min", kind: "int", label: "Lead hold (minutes)", hint: "How long a lead stays with the caller who took it before it goes back to the queue.", min: 1, max: 240 },
  { key: "sla_min", kind: "int", label: "First call within (minutes)", hint: "A new hot lead should be called within this time.", min: 1, max: 240 },
  { key: "callback_grace_min", kind: "int", label: "Callback grace (minutes)", hint: "A promised callback stays with its caller this long after the time passes.", min: 0, max: 1440 },
  { key: "max_attempts", kind: "int", label: "Max attempts", hint: "Unanswered calls before a lead stops being retried.", min: 1, max: 20 },
  { key: "retry_gap_min", kind: "int", label: "Retry gap (minutes)", hint: "Wait between two unanswered calls to the same lead.", min: 5, max: 10080 },
  { key: "fresh_quota", kind: "int", label: "Fresh lead every Nth", hint: "Every Nth Next Lead is a fresh lead, so new leads are never starved.", min: 1, max: 50 },
  { key: "caller_capacity", kind: "int", label: "Leads per caller", hint: "Most open leads one caller holds at a time.", min: 1, max: 2000 },
  { key: "hours_start", kind: "time", label: "Calling starts (IST)", hint: "HH:MM, 24-hour.", min: "06:00", max: "23:00" },
  { key: "hours_end", kind: "time", label: "Calling ends (IST)", hint: "HH:MM, 24-hour.", min: "06:00", max: "23:00" },
];

export const QUEUE_SETTING_KEYS: readonly QueueSettingKey[] = QUEUE_SETTING_FIELDS.map((f) => f.key);

const TIME_RE = /^([01][0-9]|2[0-3]):[0-5][0-9]$/;
const INT_RE = /^[0-9]{1,5}$/;

/** "9:05" / " 09:05 " → "09:05"; anything that is not a 24-hour HH:MM → null. */
export function parseHHMM(v: string): string | null {
  const s = v.trim();
  const m = /^(\d{1,2}):(\d{2})$/.exec(s);
  if (!m) return null;
  const out = `${m[1].padStart(2, "0")}:${m[2]}`;
  return TIME_RE.test(out) ? out : null;
}

export type QueueSettingsDraft = Record<QueueSettingKey, string>;

/** The saved settings (as calling_settings_get returns them) → strings for the form. Missing keys → "". */
export function toDraft(settings: Record<string, unknown> | null | undefined): QueueSettingsDraft {
  const d = {} as QueueSettingsDraft;
  for (const k of QUEUE_SETTING_KEYS) {
    const v = settings?.[k];
    d[k] = v == null ? "" : String(v);
  }
  return d;
}

export type QueueSettingsCheck =
  | { ok: true; patch: Partial<Record<QueueSettingKey, number | string>> }
  | { ok: false; errors: Partial<Record<QueueSettingKey, string>> };

/**
 * Check the form and build the save request: only fields that changed, numbers as numbers, times as HH:MM.
 * Start must be before end (checked on the values that would be saved, changed or not).
 */
export function checkQueueSettings(draft: QueueSettingsDraft, saved: QueueSettingsDraft): QueueSettingsCheck {
  const errors: Partial<Record<QueueSettingKey, string>> = {};
  const patch: Partial<Record<QueueSettingKey, number | string>> = {};
  const finalTime: Partial<Record<QueueSettingKey, string>> = {};

  for (const f of QUEUE_SETTING_FIELDS) {
    const raw = (draft[f.key] ?? "").trim();
    if (f.kind === "int") {
      if (!INT_RE.test(raw)) { errors[f.key] = "Enter a whole number."; continue; }
      const n = Number(raw);
      if (n < f.min || n > f.max) { errors[f.key] = `Between ${f.min} and ${f.max}.`; continue; }
      if (String(n) !== (saved[f.key] ?? "").trim()) patch[f.key] = n;
    } else {
      const t = parseHHMM(raw);
      if (!t) { errors[f.key] = "Use HH:MM, e.g. 09:30."; continue; }
      if (t < f.min || t > f.max) { errors[f.key] = `Between ${f.min} and ${f.max}.`; continue; }
      finalTime[f.key] = t;
      if (t !== (saved[f.key] ?? "").trim()) patch[f.key] = t;
    }
  }
  if (finalTime.hours_start && finalTime.hours_end && finalTime.hours_start >= finalTime.hours_end) {
    errors.hours_end = "Must be after the start time.";
  }
  return Object.keys(errors).length > 0 ? { ok: false, errors } : { ok: true, patch };
}

/** The save RPC's error codes → words for the admin. */
export function queueSettingsError(code: unknown, key?: unknown): string {
  switch (code) {
    case "unknown_key": return `Unknown setting${typeof key === "string" ? ` "${key}"` : ""}.`;
    case "invalid_value": return `Invalid value${typeof key === "string" ? ` for ${key}` : ""}.`;
    case "out_of_range": return "A value is out of range, or the start time is not before the end time.";
    case "bad_request": return "Bad request.";
    default: return "Couldn't save the settings.";
  }
}

export const STAGE_KIND_LABEL: Record<string, string> = {
  hot: "Hot",
  fresh: "Fresh",
  wait: "Waiting",
  closed: "Closed",
};
