/**
 * Splits `totalUnits` (whole cents, or yen) across ids in proportion to their weights.
 * Leftover units go to the largest fractional remainders, so the result always sums to `totalUnits`.
 */
export const splitUnitsByWeight = (
  totalUnits: number,
  weights: { id: string; weight: number }[]
): Record<string, number> => {
  const weightSum = weights.reduce((sum, w) => sum + Math.max(0, w.weight), 0);
  if (weightSum <= 0 || totalUnits <= 0) {
    return Object.fromEntries(weights.map((w) => [w.id, 0]));
  }

  const raw = weights.map((w) => {
    const exact = (totalUnits * Math.max(0, w.weight)) / weightSum;
    const floored = Math.floor(exact + 1e-9);
    return { id: w.id, floored, fraction: exact - floored };
  });

  let leftover = totalUnits - raw.reduce((sum, r) => sum + r.floored, 0);
  const byRemainder = [...raw].sort((a, b) => b.fraction - a.fraction);
  for (let i = 0; leftover > 0; i = (i + 1) % byRemainder.length) {
    byRemainder[i].floored += 1;
    leftover -= 1;
  }

  return Object.fromEntries(raw.map((r) => [r.id, r.floored]));
};
