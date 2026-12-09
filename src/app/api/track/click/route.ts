import { createClient } from "@supabase/supabase-js";
import { sign, safeEqual } from "@/lib/security/sign";
import { SAFE_HOME, isOwnSite, linkWasInEmail, parseTarget } from "@/lib/email/click-guard";
export const runtime = "nodejs";

/**
 * Email click tracker. Records the click, then redirects — but only to our own sites or to a link
 * that really was in that email (checked against the saved email). Anything else goes home,
 * so this route can't be used as an open redirect for phishing.
 */
export async function GET(req: Request) {
  const sp = new URL(req.url).searchParams;
  const id = sp.get("e");
  const target = parseTarget(sp.get("u"));
  // when UNSUB_SECRET is set, a valid signature over the email id is required (clicks can't be forged)
  const secret = process.env.UNSUB_SECRET;
  const sigOk = !secret || (!!id && !!sp.get("s") && safeEqual(sp.get("s")!, sign(id, secret)));

  let dest = SAFE_HOME;
  if (target && isOwnSite(target)) dest = target;

  try {
    const url = process.env.NEXT_PUBLIC_SUPABASE_URL, key = process.env.SUPABASE_SERVICE_ROLE_KEY;
    if (id && sigOk && target && url && key) {
      const db = createClient(url, key);
      if (dest !== target) {
        const { data } = await db.from("email_events").select("html_snapshot").eq("id", id).maybeSingle();
        if (linkWasInEmail((data as { html_snapshot?: string | null } | null)?.html_snapshot, target)) dest = target;
      }
      if (dest === target) await db.rpc("email_event_click", { p_id: id, p_url: dest });
    }
  } catch { /* never break the redirect; unknown targets fall back to home */ }
  return Response.redirect(dest, 302);
}
