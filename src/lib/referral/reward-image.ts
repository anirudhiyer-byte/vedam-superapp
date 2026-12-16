/**
 * Referral · reward photos (0248): rules shared by the admin upload route, the admin form and the referrer's page.
 * Pure, unit-tested. Safe for client and server.
 *
 * A photo is a product picture an admin uploads for one reward. It is stored in the PUBLIC bucket `referral-rewards`
 * under a name the SERVER makes (slabs/<uuid>.<ext>); the browser never picks the name. The file's type is decided
 * from its first bytes (PNG / JPEG / WebP only), never from its name or the type the browser reports.
 */

export const REWARD_IMAGE_BUCKET = "referral-rewards";
/** 2 MB: same as the bucket's own limit (0248). */
export const REWARD_IMAGE_MAX_BYTES = 2 * 1024 * 1024;
/** What the file picker offers (the server checks the bytes again). */
export const REWARD_IMAGE_ACCEPT = "image/png,image/jpeg,image/webp";
export const REWARD_IMAGE_API = "/api/admin/referral/reward-image";

/** Same shape as the CHECK constraint on referral_slabs.image_path (0248). */
export const REWARD_IMAGE_PATH = /^slabs\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(png|jpg|webp)$/;

export type ImageKind = { ext: "png" | "jpg" | "webp"; mime: "image/png" | "image/jpeg" | "image/webp" };

const PNG = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const startsWith = (b: Uint8Array, sig: number[], at = 0) => b.length >= at + sig.length && sig.every((x, i) => b[at + i] === x);
const ascii = (s: string) => [...s].map((c) => c.charCodeAt(0));

/** The image type from the file's first bytes, or null when it is not a PNG, JPEG or WebP. */
export function sniffImage(bytes: Uint8Array): ImageKind | null {
  if (startsWith(bytes, PNG)) return { ext: "png", mime: "image/png" };
  if (startsWith(bytes, [0xff, 0xd8, 0xff])) return { ext: "jpg", mime: "image/jpeg" };
  if (startsWith(bytes, ascii("RIFF")) && startsWith(bytes, ascii("WEBP"), 8)) return { ext: "webp", mime: "image/webp" };
  return null;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/** The stored name for a new photo: slabs/<uuid>.<ext>. Throws on a bad uuid (a bug, never user input). */
export function rewardImagePath(uuid: string, ext: ImageKind["ext"]): string {
  const id = uuid.toLowerCase();
  if (!UUID.test(id)) throw new Error("rewardImagePath: bad uuid");
  return `slabs/${id}.${ext}`;
}

export const isRewardImagePath = (v: unknown): v is string => typeof v === "string" && REWARD_IMAGE_PATH.test(v);

/**
 * The public URL of a stored photo, or null for anything that is not a server-made name or without a proper
 * https Supabase URL (so a strange value from an answer never turns into an <img src>).
 */
export function rewardImageUrl(path: unknown, supabaseUrl: string | undefined = process.env.NEXT_PUBLIC_SUPABASE_URL): string | null {
  if (!isRewardImagePath(path) || !supabaseUrl) return null;
  let base: URL;
  try { base = new URL(supabaseUrl); } catch { return null; }
  if (base.protocol !== "https:" || base.username || base.password) return null;
  return `${base.origin}/storage/v1/object/public/${REWARD_IMAGE_BUCKET}/${path}`;
}

/** A quick check in the admin form before uploading (the server checks again, by the bytes). Null = fine. */
export function checkImageFile(f: { size: number; type: string }): string | null {
  if (!["image/png", "image/jpeg", "image/webp"].includes(f.type)) return "Use a PNG, JPG or WebP photo.";
  if (f.size <= 0) return "That file is empty.";
  if (f.size > REWARD_IMAGE_MAX_BYTES) return "That photo is too big. Use one up to 2 MB.";
  return null;
}

export type UploadFailCode = "FORBIDDEN" | "NOT_LOGGED_IN" | "RATE_LIMITED" | "UNAVAILABLE" | "INVALID" | "TOO_LARGE" | "BAD_TYPE" | "SERVER";

/** The admin-facing sentence for an upload answer code (never a server message). */
export function uploadMessage(code: unknown): string {
  switch (code) {
    case "FORBIDDEN": return "Only admins can upload reward photos.";
    case "NOT_LOGGED_IN": return "Your login has ended. Log in again and retry.";
    case "RATE_LIMITED": return "Too many uploads just now. Wait a few minutes and try again.";
    case "TOO_LARGE": return "That photo is too big. Use one up to 2 MB.";
    case "BAD_TYPE": return "That file is not a PNG, JPG or WebP photo.";
    case "INVALID": return "Pick one photo and try again.";
    default: return "Could not upload the photo. Please try again.";
  }
}

/** Reads the route's answer: the stored path, or a fail code. */
export function parseUploadResult(data: unknown): { ok: true; path: string } | { ok: false; code: UploadFailCode | "SERVER" } {
  const d = data && typeof data === "object" && !Array.isArray(data) ? (data as Record<string, unknown>) : null;
  if (d?.ok === true && isRewardImagePath(d.path)) return { ok: true, path: d.path };
  const codes: UploadFailCode[] = ["FORBIDDEN", "NOT_LOGGED_IN", "RATE_LIMITED", "UNAVAILABLE", "INVALID", "TOO_LARGE", "BAD_TYPE", "SERVER"];
  return { ok: false, code: codes.includes(d?.code as UploadFailCode) ? (d!.code as UploadFailCode) : "SERVER" };
}
