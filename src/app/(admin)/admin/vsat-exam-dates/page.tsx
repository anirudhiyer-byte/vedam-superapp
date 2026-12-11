import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { VsatExamDates } from "@/components/admin/vsat-exam-dates";
import { isAdminUser } from "@/lib/auth/is-admin";

export const dynamic = "force-dynamic";
export const metadata: Metadata = { title: "VSAT Exam dates", robots: { index: false, follow: false } };

export default async function Page() {
  const sb = await createClient();
  const { data: { user } } = await sb.auth.getUser();
  let isAdmin = false;
  if (user) {
    isAdmin = await isAdminUser(sb);
  }
  if (!isAdmin) redirect("/");
  return <VsatExamDates />;
}
