import type { Metadata } from "next";
import { TalkToCounsellor } from "@/components/counsellor/talk-to-counsellor";
import { sourceFromParam } from "@/lib/counsellor/request";

/**
 * Talk to your Counsellor (0258). Opened from the button on Vedam One and from vedam.org
 * (vedam.org links here with ?from=vedam_org, so the request records where it came from).
 * Not linked from the Apply page (owner's instruction, 18 Dec 2026).
 */
export const dynamic = "force-dynamic";
export const metadata: Metadata = {
  title: "Talk to your Counsellor — Vedam",
  description: "Ask a Vedam counsellor your question and get a call back.",
};

export default async function TalkToCounsellorPage({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const sp = await searchParams;
  const from = typeof sp.from === "string" ? sp.from : null;
  return (
    <div className="relative overflow-hidden">
      <div aria-hidden className="pointer-events-none absolute inset-0" style={{ background: "radial-gradient(90% 70% at 75% 0%, rgba(118,41,252,0.35), transparent 60%), radial-gradient(60% 50% at 0% 100%, rgba(249,125,3,0.12), transparent 60%)" }} />
      <section className="relative mx-auto grid max-w-[1100px] gap-10 px-4 pb-16 pt-10 sm:px-6 lg:grid-cols-[1fr_460px] lg:items-start lg:pt-16">
        <div className="space-y-5">
          <span className="font-mono text-xs font-semibold uppercase tracking-[0.16em] text-[#c9a4ff]">Talk to your Counsellor</span>
          <h1 className="max-w-[16ch] text-[36px] font-bold leading-[1.08] tracking-[-0.02em] text-white sm:text-[48px]">
            Have a question? We will call you back.
          </h1>
          <p className="max-w-[46ch] text-[16px] leading-relaxed text-white/65 sm:text-[18px]">
            Tell us what you want to know. A Vedam counsellor will give you a call back.
          </p>
        </div>
        <TalkToCounsellor source={sourceFromParam(from)} />
      </section>
    </div>
  );
}
