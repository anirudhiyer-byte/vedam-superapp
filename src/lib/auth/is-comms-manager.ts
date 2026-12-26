/**
 * Comms manager (migration 0279): an admin with a `comms_manager` row in public.user_roles — checked by the
 * database's is_comms_manager() for the signed-in user of the client you pass. Only comms managers change
 * VSAT Stage communications (steps, test mode, text, master switch, test email, WhatsApp template submit).
 * vsat_comm_step_update() checks the same thing again in the database.
 */
type CommsManagerClient = { rpc: (fn: "is_comms_manager") => PromiseLike<{ data: unknown; error: unknown }> };

/** True only when the database says true. One retry after an error; a plain "no" is not retried. */
export async function isCommsManager(sb: CommsManagerClient): Promise<boolean> {
  const first = await sb.rpc("is_comms_manager");
  if (first.data === true) return true;
  if (first.error) {
    const again = await sb.rpc("is_comms_manager");
    return again.data === true;
  }
  return false;
}
