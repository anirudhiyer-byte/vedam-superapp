/**
 * Is the applicant's email verified? (Dec 2026: email verification moved off /apply into the
 * dashboard's Account panel.)
 *
 * Decided from the login record only — never from a browser-written flag like profiles.email_verified:
 * the email is verified when the login has a confirmed email (Supabase sets it only after the
 * email-change code is entered), no change is still waiting for its code, and it is the same address
 * the application uses. Phone-OTP sign-ups have no login email until they verify one.
 */
export type LoginEmail = { email?: string | null; email_confirmed_at?: string | null; new_email?: string | null };

export function emailStatus(user: LoginEmail, registeredEmail: string | null | undefined): { email: string | null; verified: boolean } {
  const reg = (registeredEmail ?? "").trim();
  const login = (user.email ?? "").trim();
  const verified = !!login && !!user.email_confirmed_at && !user.new_email && login.toLowerCase() === reg.toLowerCase();
  return { email: reg || login || null, verified };
}

/** The verified login email the server may copy onto the applicant's records, else null. */
export function verifiedLoginEmail(user: LoginEmail): string | null {
  const login = (user.email ?? "").trim();
  return login && user.email_confirmed_at && !user.new_email ? login : null;
}
