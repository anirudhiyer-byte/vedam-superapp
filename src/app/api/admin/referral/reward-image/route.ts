/**
 * Referral · admin upload of a reward's product photo (0248). Admins only.
 *
 * The browser sends ONE file as multipart form-data (field "file"). The answer is the stored path, which the admin form
 * then saves on the reward through referral_admin_slab_save (that function checks the path again and that it exists).
 *
 * Order (cheap and safe first):
 *   1. CSRF: a cookie request must come from this site (Origin); Bearer-token requests skip this → 403
 *   2. multipart only → 415; Content-Length required and small enough → 411 / 413 (before reading the body)
 *   3. per-IP limit on the trusted Vercel IP, BEFORE the login check → 429 (limiter down → 503: fail closed)
 *   4. login: cookie session, or `Authorization: Bearer <token>` → 401
 *   5. admin (public.is_admin() as the user) → 403
 *   6. exactly one form field, "file", a file of 1 byte to 2 MB → 400 / 413
 *   7. the type comes from the file's first bytes: PNG, JPEG or WebP only (never the name or the browser's type) → 415
 *   8. the server makes the name (slabs/<uuid>.<ext>) and writes it with the service role (no overwrite) → 500 on failure
 *
 * The bucket has no write policy, so this route is the only way in. Errors never return or log a storage message.
 */
import { NextResponse } from "next/server";
import { randomUUID } from "node:crypto";
import { createClient as createTokenClient } from "@supabase/supabase-js";
import { createClient as createCookieClient } from "@/lib/supabase/server";
import { isAdminUser } from "@/lib/auth/is-admin";
import { bearerToken, sameOrigin } from "@/lib/peerpath/book-request";
import { REWARD_IMAGE_BUCKET, REWARD_IMAGE_MAX_BYTES, rewardImagePath, sniffImage, type UploadFailCode } from "@/lib/referral/reward-image";
import { rateHit, serviceDb, trustedIp } from "@/lib/referral/server";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const maxDuration = 20;
export const preferredRegion = "bom1"; // same region as the Supabase database (ap-south-1, Mumbai)

/** Uploads per IP per hour: an admin adds a handful of photos; this only stops floods. */
const UPLOADS_PER_IP_PER_HOUR = 60;
/** The multipart body is a little bigger than the file (boundary + headers). */
const MAX_BODY_BYTES = REWARD_IMAGE_MAX_BYTES + 16 * 1024;

const HEADERS = { "Cache-Control": "no-store, max-age=0", "X-Content-Type-Options": "nosniff" };
const STATUS: Record<UploadFailCode, number> = {
  FORBIDDEN: 403, NOT_LOGGED_IN: 401, RATE_LIMITED: 429, UNAVAILABLE: 503, INVALID: 400, TOO_LARGE: 413, BAD_TYPE: 415, SERVER: 500,
};
const fail = (code: UploadFailCode, status = STATUS[code]) => NextResponse.json({ ok: false, code }, { status, headers: HEADERS });

export async function POST(req: Request) {
  const token = bearerToken(req);
  if (!token && !sameOrigin(req)) return fail("FORBIDDEN");
  if (!(req.headers.get("content-type") ?? "").toLowerCase().startsWith("multipart/form-data")) return fail("BAD_TYPE");
  const len = req.headers.get("content-length");
  if (len === null || !/^\d{1,10}$/.test(len)) return fail("INVALID", 411);
  if (Number(len) > MAX_BODY_BYTES) return fail("TOO_LARGE");

  const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const anon = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  const svc = serviceDb();
  if (!url || !anon || !svc) return fail("UNAVAILABLE");

  const ip = trustedIp(req);
  if (!ip) {
    // on Vercel the header is always set, so a missing IP fails closed; local dev only otherwise
    if (process.env.VERCEL) return fail("RATE_LIMITED");
  } else {
    const hit = await rateHit(svc, `ref_img:ip:${ip}`, UPLOADS_PER_IP_PER_HOUR, 3600);
    if (hit === "error") return fail("UNAVAILABLE");
    if (hit === "limited") return fail("RATE_LIMITED");
  }

  const sb = token
    ? createTokenClient(url, anon, {
        auth: { persistSession: false, autoRefreshToken: false },
        global: { headers: { Authorization: `Bearer ${token}` } },
      })
    : await createCookieClient();
  const { data: auth } = token ? await sb.auth.getUser(token) : await sb.auth.getUser();
  if (!auth?.user) return fail("NOT_LOGGED_IN");
  if (!(await isAdminUser(sb))) return fail("FORBIDDEN");

  let form: FormData;
  try { form = await req.formData(); } catch { return fail("INVALID"); }
  const keys = [...form.keys()];
  if (keys.length !== 1 || keys[0] !== "file") return fail("INVALID");
  const file = form.get("file");
  if (!(file instanceof Blob)) return fail("INVALID");
  if (file.size <= 0) return fail("INVALID");
  if (file.size > REWARD_IMAGE_MAX_BYTES) return fail("TOO_LARGE");

  const bytes = new Uint8Array(await file.arrayBuffer());
  const kind = sniffImage(bytes);
  if (!kind) return fail("BAD_TYPE");

  const path = rewardImagePath(randomUUID(), kind.ext);
  try {
    const { error } = await svc.storage.from(REWARD_IMAGE_BUCKET).upload(path, bytes, {
      contentType: kind.mime, upsert: false, cacheControl: "31536000",
    });
    if (error) {
      console.error("[referral] reward photo upload failed");
      return fail("SERVER");
    }
  } catch {
    console.error("[referral] reward photo upload failed");
    return fail("SERVER");
  }
  return NextResponse.json({ ok: true, path }, { status: 200, headers: HEADERS });
}
