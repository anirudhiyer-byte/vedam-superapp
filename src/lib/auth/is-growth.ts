import { isAdminUser } from "@/lib/auth/is-admin";

/**
 * Growth access (migration 0237): an admin, or a user with a `growth` row in public.user_roles —
 * checked by the database's is_admin() / is_growth() for the signed-in user of the client you pass.
 * Growth members see the Growth modules only (not Calling, not admin pages). Every growth_* function
 * checks the same thing again in the database (growth__admin()).
 */
type GrowthClient = { rpc: (fn: "is_admin" | "is_growth") => PromiseLike<{ data: unknown; error: unknown }> };

/** Has the `growth` role (true only when the database says true). One retry after an error. */
export async function isGrowthUser(sb: GrowthClient): Promise<boolean> {
  const first = await sb.rpc("is_growth");
  if (first.data === true) return true;
  if (first.error) {
    const again = await sb.rpc("is_growth");
    return again.data === true;
  }
  return false;
}

/** Admin or Growth member. The is_growth call is skipped for admins. */
export async function hasGrowthAccess(sb: GrowthClient): Promise<boolean> {
  if (await isAdminUser(sb)) return true;
  return isGrowthUser(sb);
}
