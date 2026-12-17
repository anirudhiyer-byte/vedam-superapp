import { Mail } from "@/components/vsat/icons";

/**
 * Referral · icons for the "Send the invite by" toggle (WhatsApp / Email).
 *
 * WhatsApp: the OFFICIAL glyph from Meta's WhatsApp Brand Resource Center logo pack (Digital RGB, green, 2026), stored
 * byte-for-byte unchanged in public/brand/whatsapp/. Meta's guidelines (meta.com/brand/resources/whatsapp/whatsapp-brand):
 * use only their files; never modify the design or colours; do not combine it with other marks; never let it replace the
 * word "WhatsApp" (the word stays next to it, same font); do not make it the most prominent thing on the page; do not
 * imply partnership. So: shown with <img> (CSS cannot recolour it), small, decorative (alt=""), always next to the word,
 * and green in both tab states. The file's SHA-256 is pinned in via-icons.test.ts: replace it only with a newer file
 * from Meta's own pack, never with an edited one.
 *
 * Email: the page's own envelope icon in the brand violet (email has no single brand mark).
 */
export const WHATSAPP_GLYPH = "/brand/whatsapp/Digital_Glyph_Green_RGB_2026.svg";

export function WhatsAppMark() {
  // eslint-disable-next-line @next/next/no-img-element -- a 1 KB vector shown as-is; next/image adds nothing here
  return <img src={WHATSAPP_GLYPH} alt="" aria-hidden="true" width={16} height={16} draggable={false} className="h-4 w-4 shrink-0" />;
}

export function EmailMark() {
  return <Mail size={16} className="text-[#8a18ff]" />;
}
