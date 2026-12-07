/**
 * Signup Part 2 ("One more step") is mandatory. After the phone OTP succeeds the user is
 * logged in, so a refresh / back would normally bounce them off /register (middleware) or
 * off the PYQ register screen. To keep them on Part 2 we mark the CURRENT url with
 * `?step=profile`; the middleware, the PYQ router and RegisterForm all honour that marker
 * while the profile is still incomplete. Only the new-signup flow ever sets it, so
 * existing users are never affected.
 */
export const PROFILE_STEP_PARAM = "step";
export const PROFILE_STEP_VALUE = "profile";

type ParamsLike = { get(name: string): string | null } | null | undefined;

/** True when the url carries the Part-2 marker. */
export function isProfileStep(params: ParamsLike): boolean {
  return params?.get(PROFILE_STEP_PARAM) === PROFILE_STEP_VALUE;
}

/** Same path / query / hash, with `step=profile` set (idempotent). Input is a path like `/register?next=%2Fpyq`. */
export function withProfileStep(pathAndQuery: string): string {
  const base = "https://same-site.invalid";
  const u = new URL(pathAndQuery || "/", base);
  u.searchParams.set(PROFILE_STEP_PARAM, PROFILE_STEP_VALUE);
  return u.pathname + u.search + u.hash;
}
