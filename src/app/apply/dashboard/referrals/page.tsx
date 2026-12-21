import type { Metadata } from "next";
import { notFound, redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { MyReferrals } from "@/components/referral/my-referrals";
import { REFERRALS_PATH } from "@/lib/referral/constants";
import { parseMyStatus } from "@/lib/referral/view";

export const dynamic = "force-dynamic";
export const metadata: Metadata = { title: "Refer a friend", robots: { index: false, follow: false } };

/**
 * Refer a friend + My referrals. Login required.
 *
 * While the feature is off (app_flags.referral_live = 'off') this page does not exist for
 * anyone (404). Once it is on, the page opens for any logged-in user and the database
 * decides what they see: the form only for people who may refer, and only their own invites.
 */
export default async function Page() {
  const sb = await createClient();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) redirect(`/login?next=${encodeURIComponent(REFERRALS_PATH)}`);
  const { data, error } = await sb.rpc("referral_my_status");
  const status = error ? null : parseMyStatus(data);
  if (!status?.live) notFound();
  return <MyReferrals />;
}
