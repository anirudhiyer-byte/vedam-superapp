import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { VsatEarlyDashboard } from "@/components/admin/vsat-early-dashboard";
import { isAdminUser } from "@/lib/auth/is-admin";
export const dynamic = "force-dynamic";
export const metadata: Metadata = { title: "VSAT Early Registration — analytics" };
export default async function Page() {
  const sb = await createClient();
  const { data: { user } } = await sb.auth.getUser();
  let isAdmin = false;
  if (user) isAdmin = await isAdminUser(sb);
  if (!isAdmin) redirect("/");
  return <VsatEarlyDashboard />;
}
