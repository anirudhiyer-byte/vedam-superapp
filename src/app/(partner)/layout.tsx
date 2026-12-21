// Partner route group: a bare full-screen shell (no site header, no admin nav, no profile gate).
// An outside partner (e.g. the Vedantu viewer, migration 0264) sees only its own page; every page here is
// role-gated server-side and its data is checked again in the database.
export default function PartnerLayout({ children }: { children: React.ReactNode }) {
  return <div className="min-h-screen bg-black text-white">{children}</div>;
}
