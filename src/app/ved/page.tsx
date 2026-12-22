import type { Metadata, Viewport } from "next";
import { VedChat } from "@/components/ved/ved-chat";
import { sourceFromParam } from "@/lib/ved/ui";

/**
 * Ved, the admissions chatbot (migration 0268, decision record docs/decisions/0003-ved-chatbot.md).
 * vedam.org shows this page in a frame through public/ved-embed.js, which opens it with ?from=vedam_org.
 * Outside the (shell) group on purpose: no site header or footer inside the chat window.
 * The page works while app_flags.ved_chat is 'off' only for admins (the database decides, not this page).
 */
export const dynamic = "force-dynamic";
export const metadata: Metadata = {
  title: "Ved — Vedam admissions assistant",
  description: "Ask Ved about Vedam admissions: the program, VSAT, eligibility, scholarships and campus life.",
  robots: { index: false, follow: false },
};
export const viewport: Viewport = { width: "device-width", initialScale: 1, viewportFit: "cover", themeColor: "#2B135C" };

export default async function VedPage({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const sp = await searchParams;
  return <VedChat source={sourceFromParam(typeof sp.from === "string" ? sp.from : null)} />;
}
