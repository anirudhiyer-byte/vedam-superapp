import type { createClient } from "@/lib/supabase/client";
import { adminError } from "@/lib/referral/admin";

export type Client = ReturnType<typeof createClient>;
export type Res<T> = { data: T | null; error: string | null };

/**
 * One call to a referral_admin_* function (0231 / 0239 / 0240). Every check (admin, values, allowed steps) runs in the
 * database. A raised error ("forbidden") or an `{ ok:false, error }` answer becomes a fixed sentence; nothing from the
 * database is shown as it is. Functions without a parameter (slabs, settings) are called with none.
 */
export async function rpc<T>(sb: Client, fn: string, p?: Record<string, unknown>): Promise<Res<T>> {
  try {
    const { data, error } = p === undefined ? await sb.rpc(fn) : await sb.rpc(fn, { p });
    if (error) return { data: null, error: adminError(/forbidden/i.test(error.message) ? "forbidden" : "") };
    if (data && typeof data === "object" && !Array.isArray(data) && (data as { ok?: unknown }).ok === false) {
      return { data: null, error: adminError(String((data as { error?: unknown }).error ?? "")) };
    }
    return { data: data as T, error: null };
  } catch {
    return { data: null, error: adminError("network") };
  }
}
