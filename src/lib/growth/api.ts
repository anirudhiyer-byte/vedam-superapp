import { NextResponse } from "next/server";
import { createClient as createServer } from "@/lib/supabase/server";
import { createClient as createSvc } from "@supabase/supabase-js";
import { hasGrowthAccess } from "@/lib/auth/is-growth";

/** Service-role Supabase client — bypasses RLS; server-only. Used for all Growth reads/writes
 *  (the Growth tables/views are locked to anon/authenticated). */
export function svc() {
  return createSvc(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.SUPABASE_SERVICE_ROLE_KEY!, {
    auth: { persistSession: false },
  });
}

/** Gate: returns the signed-in user with Growth access, or a NextResponse error to return early.
 *  Growth access = admin (user_roles 'admin') or Growth member (user_roles 'growth', migration 0237).
 *  A @vedam.org email alone is not enough. */
export async function requireGrowth(): Promise<
  { ok: true; userId: string } | { ok: false; res: NextResponse }
> {
  const sb = await createServer();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return { ok: false, res: NextResponse.json({ error: "Not signed in" }, { status: 401 }) };
  const allowed = await hasGrowthAccess(sb);
  if (!allowed) return { ok: false, res: NextResponse.json({ error: "Growth access only" }, { status: 403 }) };
  return { ok: true, userId: user.id };
}
