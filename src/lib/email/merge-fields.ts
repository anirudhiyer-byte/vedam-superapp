/**
 * Personal fields for Send Communication (0202): {{name}}, {{vps}}, … in a saved email template.
 *
 * The values are never taken from the browser: the send route asks the database (`comms_merge_fields`) for each
 * recipient's own values and fills them in on the server. A recipient with any used field missing is skipped — nobody
 * ever gets "{{vps}}" or an empty gap. Placeholders are matched case-insensitively and may have spaces: {{ VPS }}.
 * This file is shared by the server route and the admin screens (preview, check, test send).
 */

export const MERGE_FIELDS = [
  { key: "name", label: "Full name", sample: "Riya Sharma" },
  { key: "first_name", label: "First name", sample: "Riya" },
  { key: "application_id", label: "Application ID", sample: "VDM-AB12CD34" },
  { key: "vsat_name", label: "VSAT", sample: "VSAT - 1" },
  { key: "exam_date", label: "VSAT date & time", sample: "Thu, 3 Dec 2026, 3:00 pm" },
  { key: "vps", label: "VPS", sample: "7.85" },
  { key: "campus", label: "Campus", sample: "Ajeenkya DY Patil University — Pune" },
  { key: "interview_time", label: "Interview date & time", sample: "Tue, 8 Dec 2026, 11:00 am" },
  { key: "interview_link", label: "Interview link", sample: "https://meet.google.com/abc-defg-hij" },
] as const;

export type MergeFieldKey = (typeof MERGE_FIELDS)[number]["key"];
export type MergeValues = Partial<Record<MergeFieldKey, string | null>>;
export type MergeTpl = { subject?: string | null; message?: string | null; buttons?: { label: string; url: string }[] | null };

const KEYS = new Set<string>(MERGE_FIELDS.map((f) => f.key));
const PLACEHOLDER = /\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}/g;

export const isMergeField = (k: string): k is MergeFieldKey => KEYS.has(k);
export const SAMPLE_VALUES: MergeValues = Object.fromEntries(MERGE_FIELDS.map((f) => [f.key, f.sample]));

/** Every placeholder name used in the text (lower-cased, in order of first use). */
export function placeholdersIn(text: string | null | undefined): string[] {
  const out: string[] = [];
  for (const m of (text || "").matchAll(PLACEHOLDER)) { const k = m[1].toLowerCase(); if (!out.includes(k)) out.push(k); }
  return out;
}

/** The placeholders a template uses anywhere: subject, message, button labels and links. */
export function templatePlaceholders(t: MergeTpl): string[] {
  const parts = [t.subject, t.message, ...(t.buttons || []).flatMap((b) => [b.label, b.url])];
  const out: string[] = [];
  for (const p of parts) for (const k of placeholdersIn(p)) if (!out.includes(k)) out.push(k);
  return out;
}

/** Split a template's placeholders into known fields and unknown names (unknown ones block sending). */
export function checkTemplate(t: MergeTpl): { fields: MergeFieldKey[]; unknown: string[] } {
  const all = templatePlaceholders(t);
  return { fields: all.filter(isMergeField), unknown: all.filter((k) => !isMergeField(k)) };
}

/** The used fields a recipient has no value for. */
export function missingFor(fields: MergeFieldKey[], values: MergeValues | null | undefined): MergeFieldKey[] {
  return fields.filter((k) => { const v = values?.[k]; return v === null || v === undefined || String(v).trim() === ""; });
}

const escHtml = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");

/**
 * Fill the placeholders in one piece of text.
 *  - "html":  the message body. Values are HTML-escaped (a student's name can't add markup).
 *  - "plain": subject and button labels. Line breaks are removed (no header injection).
 *  - "url":   a button link. A placeholder that is the whole link keeps the value as is (it must still be http(s) —
 *             the renderer drops anything else); inside a longer link the value is URL-encoded.
 * Unknown placeholders are left as they are (sending is refused before this for those).
 */
export function fillText(text: string | null | undefined, values: MergeValues, mode: "html" | "plain" | "url"): string {
  const src = text || "";
  if (mode === "url") {
    const whole = src.trim().match(/^\{\{\s*([A-Za-z_][A-Za-z0-9_]*)\s*\}\}$/);
    if (whole) { const k = whole[1].toLowerCase(); return isMergeField(k) ? String(values[k] ?? "").trim() : src; }
  }
  return src.replace(PLACEHOLDER, (m, raw: string) => {
    const k = raw.toLowerCase();
    if (!isMergeField(k)) return m;
    const v = String(values[k] ?? "");
    if (mode === "html") return escHtml(v);
    if (mode === "url") return encodeURIComponent(v);
    return v.replace(/[\r\n]+/g, " ");
  });
}

/** A copy of the template with every known placeholder filled for one recipient. */
export function applyFields<T extends MergeTpl>(t: T, values: MergeValues): T {
  return {
    ...t,
    subject: fillText(t.subject, values, "plain"),
    message: fillText(t.message, values, "html"),
    buttons: (t.buttons || []).map((b) => ({ ...b, label: fillText(b.label, values, "plain"), url: fillText(b.url, values, "url") })),
  };
}

export const fieldLabel = (k: string) => MERGE_FIELDS.find((f) => f.key === k)?.label ?? k;
