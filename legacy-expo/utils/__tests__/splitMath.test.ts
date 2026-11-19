import { splitUnitsByWeight } from '../splitMath';

const sum = (r: Record<string, number>) => Object.values(r).reduce((a, b) => a + b, 0);

describe('splitUnitsByWeight', () => {
  it('splits evenly when weights are equal', () => {
    expect(splitUnitsByWeight(900, [{ id: 'a', weight: 1 }, { id: 'b', weight: 1 }, { id: 'c', weight: 1 }]))
      .toEqual({ a: 300, b: 300, c: 300 });
  });

  it('always sums to the total, even with awkward thirds', () => {
    const result = splitUnitsByWeight(1000, [{ id: 'a', weight: 1 }, { id: 'b', weight: 1 }, { id: 'c', weight: 1 }]);
    expect(sum(result)).toBe(1000);
    expect(Object.values(result).sort()).toEqual([333, 333, 334]);
  });

  it('scales custom amounts up by tax without drifting a cent', () => {
    // $33.33 / $33.33 / $33.34 subtotal with 8.25% tax -> $108.25 total
    const result = splitUnitsByWeight(10825, [
      { id: 'a', weight: 33.33 },
      { id: 'b', weight: 33.33 },
      { id: 'c', weight: 33.34 },
    ]);
    expect(sum(result)).toBe(10825);
  });

  it('gives nothing to zero-weight members', () => {
    expect(splitUnitsByWeight(500, [{ id: 'a', weight: 5 }, { id: 'b', weight: 0 }])).toEqual({ a: 500, b: 0 });
  });

  it('returns zeros when no weights are set', () => {
    expect(splitUnitsByWeight(500, [{ id: 'a', weight: 0 }])).toEqual({ a: 0 });
  });
});
