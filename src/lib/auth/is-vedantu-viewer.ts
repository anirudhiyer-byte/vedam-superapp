import { isAdminUser } from "@/lib/auth/is-admin";

/**
 * Vedantu dashboard access (migration 0264): an admin, or a user with a `vedantu_viewer` row in public.user_roles —
 * checked by the database's is_admin() / is_vedantu_viewer() for the signed-in user of the client you pass
 * (auth.uid() only, never a typed email). The page only decides who may open /partner/vedantu; the data itself comes
 * from growth_vd_viewer_list, which checks the same thing again in the database.
 */
type ViewerClient = { rpc: (fn: "is_admin" | "is_vedantu_viewer") => PromiseLike<{ data: unknown; error: unknown }> };

/** Has the `vedantu_viewer` role (true only when the database says true). One retry after an error. */
export async function isVedantuViewer(sb: ViewerClient): Promise<boolean> {
  const first = await sb.rpc("is_vedantu_viewer");
  if (first.data === true) return true;
  if (first.error) {
    const again = await sb.rpc("is_vedantu_viewer");
    return again.data === true;
  }
  return false;
}

/** May open the Vedantu dashboard: a Vedantu viewer, or an admin (to see what Vedantu sees). */
export async function canViewVedantu(sb: ViewerClient): Promise<boolean> {
  if (await isVedantuViewer(sb)) return true;
  return isAdminUser(sb);
}
