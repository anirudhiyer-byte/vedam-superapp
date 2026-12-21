"use client";

import { useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { CSS } from "../consultants/css";
import { PERF_CSS } from "../consultants/perf-css";
import { ReferralListing } from "./listing";
import { ReferralPerformance } from "./perf";
import { ReferralRewards } from "./rewards";
import { ReferralSettings } from "./settings";
import { REF_CSS } from "./ui";

export type ReferralPage = "listing" | "rewards" | "perf" | "settings";
export const REFERRAL_PAGES: readonly ReferralPage[] = ["listing", "rewards", "perf", "settings"];
export const toReferralPage = (p: string | undefined): ReferralPage => (REFERRAL_PAGES as readonly string[]).includes(p ?? "") ? (p as ReferralPage) : "listing";

/**
 * Growth → Marketing channels → Referral Channel (Referral Program Phase 6). Admin only: the menu item is hidden from
 * Growth members (lib/growth/access.ts) and every referral_admin_* function refuses non-admins in the database.
 * Same look as the Consultants Channel (its vcn- / vcp- styles), plus a few vrf- styles.
 */
export function ReferralPanel({ page = "listing" }: { page?: ReferralPage }) {
  const [sb] = useState(() => createClient());
  return (
    <div className="vcn">
      <style>{CSS}</style><style>{PERF_CSS}</style><style>{REF_CSS}</style>
      {page === "rewards" ? <ReferralRewards sb={sb} />
        : page === "perf" ? <ReferralPerformance sb={sb} />
        : page === "settings" ? <ReferralSettings sb={sb} />
        : <ReferralListing sb={sb} />}
    </div>
  );
}
