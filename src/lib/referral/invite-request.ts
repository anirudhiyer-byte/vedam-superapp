/**
 * Referral · what the browser may send for an invite, and the same input rules the
 * database applies (0231 + 0232), so the form can answer before a round trip.
 *
 * The database is the authority: these checks are for a quick, friendly answer only.
 * Pure helpers, unit-tested.
 */

/** Largest request body the route reads (an invite is ~120 bytes). */
export const MAX_INVITE_BODY_BYTES = 2048;

/** The only fields a browser may send. Everything else is dropped by the route. */
export const INVITE_FIELDS = ["friend_name", "friend_phone", "friend_email"] as const;
export type InviteField = (typeof INVITE_FIELDS)[number];
export type InviteBody = Partial<Record<InviteField, string>>;

const MAX_LEN: Record<InviteField, number> = { friend_name: 200, friend_phone: 40, friend_email: 320 };

/**
 * Copy only the invite fields (own properties only; no prototype tricks). A field that is
 * present must be a string of sane length; null / "" count as absent. Anything else → null
 * (the route answers INVALID and never calls the database).
 */
export function pickInviteFields(o: Record<string, unknown>): InviteBody | null {
  const out: InviteBody = {};
  for (const k of INVITE_FIELDS) {
    if (!Object.prototype.hasOwnProperty.call(o, k)) continue;
    const v = o[k];
    if (v === null || v === undefined || v === "") continue;
    if (typeof v !== "string" || v.length > MAX_LEN[k]) return null;
    out[k] = v;
  }
  return out;
}

/** Same trimming as the database: outer spaces off, inner runs of whitespace → one space. */
export const cleanName = (raw: string): string => raw.replace(/\s+/g, " ").trim();

/** Zero-width and direction-changing characters. Checked on the RAW text: JavaScript's \s counts U+FEFF as a space, the database does not. */
const HIDDEN_CHARS = /[\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]/;
const BAD_NAME_CHARS = /[\u0000-\u001f\u007f-\u009f<>"`\\/@:0-9{}[\]|$%^*=+~#&;_]/;

/** 1–60 characters, letters of any language; no digits, links, symbols or hidden characters; a dot only before a space or at the end. */
export function validName(raw: string): boolean {
  if (HIDDEN_CHARS.test(raw)) return false;
  const n = cleanName(raw);
  if (n.length < 1 || [...n].length > 60) return false;
  if (BAD_NAME_CHARS.test(n)) return false;
  if (/\.\S/.test(n)) return false;
  return true;
}

/** An Indian mobile number as 91XXXXXXXXXX (same rule as comm__phone91), else null. */
export function normalisePhone(raw: string): string | null {
  if (raw.trim().length > 20) return null;
  const d = raw.replace(/[^0-9]/g, "");
  if (/^[6-9][0-9]{9}$/.test(d)) return "91" + d;
  if (/^91[6-9][0-9]{9}$/.test(d)) return d;
  if (/^0[6-9][0-9]{9}$/.test(d)) return "91" + d.slice(1);
  return null;
}

const EMAIL = /^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$/;

/** A lower-cased e-mail address the database will accept, else null. */
export function normaliseEmail(raw: string): string | null {
  const e = raw.trim().toLowerCase();
  if (!e || e.length > 254 || !EMAIL.test(e)) return null;
  return e;
}

export type FormCheck =
  | { ok: true; body: InviteBody }
  | { ok: false; field: "name" | "contact"; code: "BAD_NAME" | "CONTACT_REQUIRED" | "BAD_PHONE" | "BAD_EMAIL" };

/** Check the form before sending. `via` = which contact the referrer chose to type. */
export function checkInviteForm(name: string, via: "phone" | "email", contact: string): FormCheck {
  if (!validName(name)) return { ok: false, field: "name", code: "BAD_NAME" };
  if (!contact.trim()) return { ok: false, field: "contact", code: "CONTACT_REQUIRED" };
  if (via === "phone") {
    const p = normalisePhone(contact);
    if (!p) return { ok: false, field: "contact", code: "BAD_PHONE" };
    return { ok: true, body: { friend_name: cleanName(name), friend_phone: p } };
  }
  const e = normaliseEmail(contact);
  if (!e) return { ok: false, field: "contact", code: "BAD_EMAIL" };
  return { ok: true, body: { friend_name: cleanName(name), friend_email: e } };
}
