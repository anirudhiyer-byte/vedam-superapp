"use client";
import { useEffect, useState } from "react";
import Link from "next/link";
import { createClient } from "@/lib/supabase/client";
import { ArrowRight, Users } from "@/components/vsat/icons";
import { REFERRALS_PATH } from "@/lib/referral/constants";
import { canRefer, parseMyStatus, rupees, validityText, type MyStatus } from "@/lib/referral/view";

/**
 * "Refer a friend" entry point for a dashboard.
 *
 * Shows NOTHING unless the database says this person may refer right now
 * (referral_my_status: feature live + eligible + not blocked). The card only links to the
 * referrals page; the form and every check live there and in the database.
 *   light = applicant dashboard (/apply/dashboard) · dark = ecosystem dashboard (/dashboard)
 */

// Same card as the applicant dashboard around it (vsat-exam-block ui.card).
const lightCard = "rounded-[22px] border border-[#ece8f4] bg-white p-5 shadow-[0_1px_0_rgba(27,16,48,0.02),0_18px_40px_-30px_rgba(43,19,92,0.35)] sm:px-[26px] sm:py-6";
const lightTile = "grid h-[38px] w-[38px] shrink-0 place-items-center rounded-[11px] bg-[#f3ecfe] text-[#8a18ff]";
const lightBtn = "mt-4 inline-flex w-full items-center justify-center gap-2 rounded-[12px] bg-[#8a18ff] px-4 py-2.5 text-sm font-semibold text-white transition hover:bg-[#7312e0] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#8a18ff]/40 focus-visible:ring-offset-2";

function offerLine(s: MyStatus): string {
  if (s.friendDiscount > 0 && s.validHours > 0) return `Your friend gets ${rupees(s.friendDiscount)} off the VSAT fee. The offer is valid for ${validityText(s.validHours)}.`;
  return "Invite a friend to take the VSAT with a personal offer.";
}

export function ReferFriendCard({ variant }: { variant: "light" | "dark" }) {
  const [supabase] = useState(() => createClient());
  const [status, setStatus] = useState<MyStatus | null>(null);

  useEffect(() => {
    let active = true;
    (async () => {
      try {
        const { data: { session } } = await supabase.auth.getSession();
        if (!session) return;
        const { data, error } = await supabase.rpc("referral_my_status");
        if (active && !error) setStatus(parseMyStatus(data));
      } catch { /* the card is optional: any failure simply shows nothing */ }
    })();
    return () => { active = false; };
  }, [supabase]);

  if (!canRefer(status) || !status) return null;

  if (variant === "dark") {
    return (
      <Link href={REFERRALS_PATH} className="group relative mt-3 flex items-center justify-between gap-3 overflow-hidden rounded-2xl border border-white/10 bg-white/[0.04] p-4 transition-all hover:-translate-y-0.5 hover:border-[#8A18FF66]">
        <div className="flex min-w-0 items-center gap-3">
          <span className="grid h-9 w-9 shrink-0 place-items-center rounded-[10px] bg-white/10 text-white"><Users size={18} /></span>
          <div className="min-w-0">
            <p className="font-display text-sm font-bold text-white">Refer a friend</p>
            <p className="font-mono text-[11px] text-white/50">{offerLine(status)}</p>
          </div>
        </div>
        <span className="shrink-0 font-mono text-sm text-accent" aria-hidden>→</span>
      </Link>
    );
  }

  return (
    <section className={lightCard} aria-labelledby="refer-friend-title">
      <div className="flex items-start gap-3">
        <span className={lightTile}><Users size={18} /></span>
        <div className="min-w-0 flex-1">
          <h2 id="refer-friend-title" className="font-display text-[15px] font-bold text-[#1b1030]">Refer a friend</h2>
          <p className="mt-1 text-[13px] text-[#6c6485]">{offerLine(status)}</p>
        </div>
      </div>
      <Link href={REFERRALS_PATH} className={lightBtn}>Refer a friend<ArrowRight size={16} /></Link>
    </section>
  );
}
