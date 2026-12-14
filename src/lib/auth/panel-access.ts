import { hasVsatRole } from "@/lib/vsat/pipeline";
import { isGrowthUser } from "@/lib/auth/is-growth";

type PanelClient = { rpc: (fn: "vsat_my_roles" | "is_admin" | "is_growth") => PromiseLike<{ data: unknown; error: unknown }> };

/**
 * A non-admin who may open the VSAT Admin Panel (/admin/vsat): an active VSAT team role
 * (interviewer / counsellor / admissions) or the Growth role (0237). Same rule as the middleware;
 * the panel then shows only their own modules and every call is checked again in the database.
 * Two index lookups, run together.
 */
export async function canOpenVsatPanel(sb: PanelClient): Promise<boolean> {
  const [roles, growth] = await Promise.all([sb.rpc("vsat_my_roles"), isGrowthUser(sb)]);
  return hasVsatRole(roles.data) || growth;
}
