import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { GrowthEmbed } from "@/components/admin/growth-embed";
import { isAdminUser } from "@/lib/auth/is-admin";

export const dynamic = "force-dynamic";
export const metadata: Metadata = { title: "Growth · College Predictor", robots: { index: false, follow: false } };

async function guardAdmin() {
  const sb = await createClient();
  const { data: { user } } = await sb.auth.getUser();
  let isAdmin = false;
  if (user) {
    isAdmin = await isAdminUser(sb);
  }
  if (!isAdmin) redirect("/apply");
}

export default async function Page() {
  await guardAdmin();
  return (
    <GrowthEmbed
      title="College Predictor"
      file="predictor.html"
      tabs={[
        { label: "Cost & CPL Listing", page: "cost-listing" },
        { label: "Cost & CPL Dashboard", page: "cost-dash" },
        { label: "UTM Listing", page: "utm-listing" },
        { label: "UTM Dashboard", page: "utm-dash" },
      ]}
    />
  );
}
