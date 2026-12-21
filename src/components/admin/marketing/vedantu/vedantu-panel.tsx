"use client";

import { useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { PERF_CSS } from "../consultants/perf-css";
import { VedantuListing } from "./listing";
import { VedantuPerformance } from "./perf";
import { VP_CSS } from "./perf-css";
import { VD_CSS } from "./vd-css";

export type VedantuPage = "listing" | "perf";

/**
 * Growth → Marketing Channels → Vedantu Channel: Vedantu Listing (migration 0136) and Vedantu Performance (0137).
 * Every read and write goes through the admin-checked growth_vd_* RPCs; the browser has no table access.
 */
export function VedantuPanel({ page = "listing" }: { page?: VedantuPage }) {
  const [sb] = useState(() => createClient());
  return (
    <div className="vcn">
      <style>{VD_CSS}</style>
      {page === "perf"
        ? <><style>{PERF_CSS.replace(/#f97d03/gi, "#E80074") + VP_CSS}</style><VedantuPerformance sb={sb} /></>
        : <VedantuListing sb={sb} />}
    </div>
  );
}
