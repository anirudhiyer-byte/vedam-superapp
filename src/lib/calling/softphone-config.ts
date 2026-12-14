/**
 * Calling CRM · web softphone settings (pure, unit-tested in softphone-config.test.ts).
 *
 * A click-to-call in web mode rings the caller's TeleCMI softphone first. The Caller Console is that softphone:
 * it signs the caller's own TeleCMI user in to TeleCMI's browser SDK (@telecmi/piopiyjs), which logs in with the
 * user's password over SIP. The password lives only in the server environment, one variable per TeleCMI user:
 *     TELECMI_PW_<telecmi user id>      e.g. TELECMI_PW_5001_33339518
 * and is handed only to the signed-in caller that user is mapped to (route /api/calling/softphone).
 */

/** TeleCMI's India SBC. Others: sbcindncr / sbcsg (Asia) / sbcuk / sbcus. Override with TELECMI_SBC. */
export const DEFAULT_SBC = "sbcind.telecmi.com";

/** TeleCMI user ids look like <extension>_<appid>, e.g. 5001_33339518. */
const USER_ID_RE = /^[0-9]{1,8}_[0-9]{4,12}$/;
const SBC_RE = /^sbc[a-z0-9-]{1,20}\.telecmi\.com$/;

/** The env variable that holds this TeleCMI user's password, or null for anything that is not a plain user id. */
export function passwordEnvName(telecmiUserId: string): string | null {
  return USER_ID_RE.test(telecmiUserId) ? `TELECMI_PW_${telecmiUserId}` : null;
}

/** The SBC host the SDK connects to. Only a *.telecmi.com SBC name is accepted; anything else falls back to India. */
export function sbcHost(value: string | undefined): string {
  const h = (value ?? "").trim().toLowerCase();
  return SBC_RE.test(h) ? h : DEFAULT_SBC;
}

/** How long after placing a click-to-call the console answers the softphone leg by itself (ms). */
export const AUTO_ANSWER_WINDOW_MS = 60_000;

/** Should an incoming softphone call be answered automatically? Only right after this tab placed a click-to-call. */
export function shouldAutoAnswer(expectedAt: number | null, now: number): boolean {
  return expectedAt !== null && now >= expectedAt && now - expectedAt <= AUTO_ANSWER_WINDOW_MS;
}
