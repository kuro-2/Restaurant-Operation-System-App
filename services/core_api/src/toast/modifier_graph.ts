// Toast Menus V3 graph helpers used by the menu-sync worker.
// - detectCycles: visitedGroupRefIds guard (a modifier group that eventually contains itself)
// - maxDepth: nesting depth (platform cap: 5 levels)
// - promisedOpenedDate: Toast requires openedDate == promisedDate for scheduled orders.

export interface ModifierGroupNode {
  referenceId: string;
  name: string;
  /** referenceIds of nested modifier groups reachable from this group's options */
  childGroupRefs: string[];
}

export const MAX_NESTING_DEPTH = 5;

export function detectCycles(groups: ModifierGroupNode[]): string[][] {
  const byId = new Map(groups.map((g) => [g.referenceId, g]));
  const cycles: string[][] = [];
  const seen = new Set<string>();

  const walk = (id: string, path: string[], visitedGroupRefIds: Set<string>) => {
    if (visitedGroupRefIds.has(id)) {
      const start = path.indexOf(id);
      const cycle = [...path.slice(start), id];
      const key = cycle.slice(0, -1).sort().join(">"); // rotation-independent
      if (!seen.has(key)) {
        seen.add(key);
        cycles.push(cycle);
      }
      return;
    }
    const node = byId.get(id);
    if (!node) return;
    const next = new Set(visitedGroupRefIds).add(id);
    for (const child of node.childGroupRefs) walk(child, [...path, id], next);
  };

  for (const g of groups) walk(g.referenceId, [], new Set());
  return cycles;
}

export function maxDepth(groups: ModifierGroupNode[], rootId: string): number {
  const byId = new Map(groups.map((g) => [g.referenceId, g]));
  const depth = (id: string, visiting: Set<string>): number => {
    if (visiting.has(id)) return Infinity;
    const node = byId.get(id);
    if (!node || node.childGroupRefs.length === 0) return 1;
    const v = new Set(visiting).add(id);
    return 1 + Math.max(...node.childGroupRefs.map((c) => depth(c, v)));
  };
  return depth(rootId, new Set());
}

/** Builds the Toast order header dates: scheduled → openedDate = promisedDate; ASAP → both omitted. */
export function promisedOpenedDate(promised: Date | null): { promisedDate?: string; openedDate?: string } {
  if (!promised) return {};
  const iso = promised.toISOString().replace("Z", "+0000");
  return { promisedDate: iso, openedDate: iso };
}

/** Toast business date (yyyymmdd) with a 4 AM local cutoff. */
export function businessDate(at: Date, timeZone: string, cutoffHour = 4): number {
  const shifted = new Date(at.getTime() - cutoffHour * 3600_000);
  const parts = new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" })
    .formatToParts(shifted);
  const get = (t: string) => parts.find((p) => p.type === t)!.value;
  return Number(`${get("year")}${get("month")}${get("day")}`);
}
