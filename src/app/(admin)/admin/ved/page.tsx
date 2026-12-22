import type { Metadata } from "next";
import { VedAdmin } from "@/components/admin/ved-admin";
export const dynamic = "force-dynamic";
export const metadata: Metadata = { title: "Ved chatbot", robots: { index: false, follow: false } };
/** Ved chatbot admin: unanswered questions + the FAQ list (migrations 0268, 0271). The database functions check is_admin(). */
export default function Page() { return <VedAdmin />; }
