/**
 * Who sees what in the VSAT admin panel's Growth side (migration 0237).
 * Admins see everything. Growth members see the Growth modules except Calling, which stays with
 * admins and callers (the calling_* functions refuse everyone else in the database anyway), and the Referral
 * Channel, which is admin only (owner's choice, 15 Dec 2026; the referral_admin_* functions refuse everyone else).
 */

/** Growth menu items only admins see. */
export const ADMIN_ONLY_GROWTH: ReadonlySet<string> = new Set(["calling", "referral"]);

/** The Growth menu for this person: admins get every group; others lose the admin-only items (and any group left empty). */
export function growthMenuFor<G extends { items: { id: string }[] }>(groups: G[], staff: boolean): G[] {
  if (staff) return groups;
  return groups
    .map((g) => ({ ...g, items: g.items.filter((it) => !ADMIN_ONLY_GROWTH.has(it.id)) }))
    .filter((g) => g.items.length > 0);
}

/**
 * Which side a person starts on and whether the VSAT | Growth switch shows.
 * staff = admin; growth = admin or Growth member; vsatPanels = how many VSAT pipeline panels their team roles open.
 */
export function panelLayout(p: { staff: boolean; growth: boolean; vsatPanels: number }): {
  hasVsat: boolean; hasGrowth: boolean; showSwitch: boolean; start: "vsat" | "growth";
} {
  const hasVsat = p.staff || p.vsatPanels > 0;
  const hasGrowth = p.staff || p.growth;
  return { hasVsat, hasGrowth, showSwitch: hasVsat && hasGrowth, start: hasVsat ? "vsat" : "growth" };
}
