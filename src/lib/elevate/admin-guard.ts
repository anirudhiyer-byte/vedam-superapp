import { createClient } from "@/lib/supabase/server";
import { isAdminUser } from "@/lib/auth/is-admin";

/** True when the signed-in user is a Vedam admin — same rule as /admin/vsat. */
export async function isAdminRequest(): Promise<boolean> {
  const sb = await createClient();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return false;
  return isAdminUser(sb); // admin row in user_roles; a @vedam.org email alone is not enough
}
