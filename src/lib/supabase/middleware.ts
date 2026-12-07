import { createServerClient, type CookieOptions } from "@supabase/ssr";
import { NextResponse, type NextRequest } from "next/server";
import { safeNext } from "@/lib/safe-next";
import { hasVsatRole, isVsatTeamPath } from "@/lib/vsat/pipeline";
import { isProfileStep } from "@/lib/funnel/profile-step";

type CookieToSet = { name: string; value: string; options?: CookieOptions };

/**
 * Routes that require a logged-in user. Prefix match. Add account/dashboard
 * paths here as they get built. `/admin` is handled separately (needs the
 * admin role, not just any session).
 */
const AUTH_REQUIRED = ["/account", "/dashboard"];

/** Auth pages a logged-in user shouldn't sit on — bounce them home. */
const AUTH_PAGES = ["/login", "/register"];

function redirectWithCookies(url: URL, from: NextResponse) {
  const res = NextResponse.redirect(url);
  from.cookies.getAll().forEach((c) => res.cookies.set(c));
  return res;
}

/**
 * Refreshes the Supabase session on every request AND enforces route access:
 *  - /admin        -> must be logged in AND have the admin role
 *                    (exception: exactly /admin/vsat also opens for active VSAT team members)
 *  - AUTH_REQUIRED -> must be logged in
 *  - logged-out hits on gated routes bounce to /login?next=<path> (deeplink return)
 *  - logged-in hits on /login|/register bounce home
 */
export async function updateSession(request: NextRequest) {
  let supabaseResponse = NextResponse.next({ request });

  const supabase = createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() {
          return request.cookies.getAll();
        },
        setAll(cookiesToSet: CookieToSet[]) {
          cookiesToSet.forEach(({ name, value }) =>
            request.cookies.set(name, value)
          );
          supabaseResponse = NextResponse.next({ request });
          cookiesToSet.forEach(({ name, value, options }) =>
            supabaseResponse.cookies.set(name, value, options)
          );
        },
      },
    }
  );

  const {
    data: { user },
  } = await supabase.auth.getUser();

  const path = request.nextUrl.pathname;
  const isAdminPath = path === "/admin" || path.startsWith("/admin/");
  const needsAuth = AUTH_REQUIRED.some((p) => path === p || path.startsWith(p + "/"));
  const isAuthPage = AUTH_PAGES.some((p) => path === p || path.startsWith(p + "/"));

  // logged-out on a gated route -> login, remember where they were going
  if (!user && (isAdminPath || needsAuth)) {
    const url = request.nextUrl.clone();
    url.pathname = "/login";
    url.search = "";
    url.searchParams.set("next", path + request.nextUrl.search);
    return redirectWithCookies(url, supabaseResponse);
  }

  // admin route -> must actually be an admin.
  // Fast path: verified @vedam.org staff are admins by domain (matches is_admin()),
  // so we skip the network RPC — this also avoids a cold-load race that could
  // transiently return false and bounce a real admin home.
  if (user && isAdminPath) {
    const email = (user.email ?? "").toLowerCase();
    const isStaffDomain = email.endsWith("@vedam.org") && !!user.email_confirmed_at;
    let isAdmin = isStaffDomain;
    if (!isAdmin) {
      const { data } = await supabase.rpc("is_admin");
      isAdmin = !!data;
    }
    // VSAT pipeline: active VSAT team members (e.g. an outside interviewer or counsellor) may open
    // exactly /admin/vsat — the page shows them only their panels and every call is checked in the DB.
    if (!isAdmin && isVsatTeamPath(path)) {
      const { data } = await supabase.rpc("vsat_my_roles");
      isAdmin = hasVsatRole(data);
    }
    if (!isAdmin) {
      const url = request.nextUrl.clone();
      url.pathname = "/";
      url.search = "";
      return redirectWithCookies(url, supabaseResponse);
    }
  }

  // already logged in -> no need to sit on login/register. Send them where they were heading
  // (e.g. a PYQ paper) if `next` is a safe same-site path; otherwise home.
  if (user && isAuthPage) {
    // Mandatory signup Part 2: a NEW user who just verified the phone OTP is already logged in.
    // RegisterForm marks the url with ?step=profile; while their profile is still incomplete a
    // refresh / back must keep them on /register (Part 2) instead of bouncing them out. Only the
    // signup flow sets the marker; anyone with a complete profile is bounced as before. If the
    // check itself fails we let them stay — RegisterForm re-checks and moves a complete user on.
    if (path === "/register" && isProfileStep(request.nextUrl.searchParams)) {
      const { data: complete } = await supabase.rpc("is_profile_complete");
      if (complete !== true) return supabaseResponse;
    }
    const url = request.nextUrl.clone();
    const next = safeNext(request.nextUrl.searchParams.get("next"), "");
    const target = next ? new URL(next, request.nextUrl.origin) : null;
    if (target && !AUTH_PAGES.some((p) => target.pathname === p || target.pathname.startsWith(p + "/"))) {
      url.pathname = target.pathname;
      url.search = target.search;
    } else {
      url.pathname = "/";
      url.search = "";
    }
    return redirectWithCookies(url, supabaseResponse);
  }

  return supabaseResponse;
}
