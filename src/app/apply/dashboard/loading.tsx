/**
 * Instant skeleton for the applicant dashboard. Shown the moment the route is
 * navigated to (and prefetched for this dynamic route), so clicking "Go to dashboard"
 * paints immediately instead of waiting on the server render + data fetch.
 */
export default function DashboardLoading() {
  return (
    <div className="min-h-screen bg-[#f6f4fa]">
      {/* Same shape as the dashboard: header, hero, stepper, main column + right rail. */}
      <div className="mx-auto max-w-[1360px] px-4 py-5 sm:px-6 lg:px-10 lg:py-7">
        <div className="h-8 w-36 animate-pulse rounded-lg bg-black/5" />
        <div className="mt-5 h-48 animate-pulse rounded-[24px] bg-black/5 lg:h-40" />
        <div className="mt-[18px] h-16 animate-pulse rounded-[18px] bg-black/5" />
        <div className="mt-5 grid gap-5 lg:mt-[22px] lg:grid-cols-[minmax(0,1fr)_340px] lg:gap-[22px]">
          <div className="space-y-5">
            <div className="h-80 animate-pulse rounded-[22px] bg-black/5" />
            <div className="h-64 animate-pulse rounded-[22px] bg-black/5" />
          </div>
          <div className="space-y-5">
            <div className="h-96 animate-pulse rounded-[22px] bg-black/5" />
            <div className="h-40 animate-pulse rounded-[22px] bg-black/5" />
          </div>
        </div>
      </div>
      <span className="sr-only">Loading your dashboard…</span>
    </div>
  );
}
