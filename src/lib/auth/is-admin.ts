/**
 * One rule for "admin" everywhere (security finding H3, 9 Dec 2026):
 * an admin is a user with an `admin` row in public.user_roles — checked by the database's is_admin()
 * for the signed-in user of the client you pass. A @vedam.org email alone does NOT make someone an admin.
 * (VSAT team members still reach /admin/vsat through vsat_my_roles; see lib/supabase/middleware.ts.)
 */
type IsAdminClient = { rpc: (fn: "is_admin") => PromiseLike<{ data: unknown; error: unknown }> };

export async function isAdminUser(sb: IsAdminClient, opts: { retryOnFalse?: boolean } = {}): Promise<boolean> {
  const first = await sb.rpc("is_admin");
  if (first.data === true) return true;
  // one retry: a network error, or (middleware only) a cold session that briefly answers false
  if (first.error || opts.retryOnFalse) {
    const again = await sb.rpc("is_admin");
    return again.data === true;
  }
  return false;
}
