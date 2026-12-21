import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { canViewVedantu } from "@/lib/auth/is-vedantu-viewer";
import { VedantuViewer } from "@/components/partner/vedantu/vedantu-viewer";

export const dynamic = "force-dynamic";
export const metadata: Metadata = { title: "Vedantu Dashboard", robots: { index: false, follow: false } };

/**
 * The Vedantu dashboard (migration 0264): Vedantu Listing + Vedantu Performance, view only.
 * Open to the Vedantu viewer (user_roles 'vedantu_viewer') and to admins (to see what Vedantu sees); everyone else
 * goes home. Logged-out visitors are sent to /login?next=/partner/vedantu (middleware, and here again).
 * This page only decides who may open it; the data comes from growth_vd_viewer_list, which checks the same in the database.
 */
export default async function Page() {
  const sb = await createClient();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) redirect("/login?next=/partner/vedantu");
  if (!(await canViewVedantu(sb))) redirect("/");
  return <VedantuViewer />;
}
