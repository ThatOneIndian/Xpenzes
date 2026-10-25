import { calculateMemberSplits, parseReceiptText, ReceiptItem } from '../receiptScanner';

// Keep tests offline: the real client sets up deep-link listeners and network auth
jest.mock('../supabase', () => ({ supabase: { functions: { invoke: jest.fn() } } }));

const item = (id: string, price: number, assignedMemberIds: string[]): ReceiptItem => ({
  id,
  name: id,
  price,
  assignedMemberIds,
});

const sum = (r: Record<string, number>) => Object.values(r).reduce((a, b) => a + b, 0);

describe('parseReceiptText', () => {
  const receipt = [
    'SAKURA IZAKAYA',
    '123 Main St',
    '10/24/2026 7:45 PM',
    '1 Spicy Tuna Roll   14.50',
    '2x Edamame          8.00',
    'Tonkotsu Ramen ..... 18.00',
    'Subtotal            40.50',
    'Sales Tax            3.34',
    'Tip                  8.00',
    'Total               51.84',
    'VISA ****1234       51.84',
    'Thank you!',
  ].join('\n');

  const parsed = parseReceiptText(receipt);

  it('finds the merchant name', () => {
    expect(parsed.merchant).toBe('SAKURA IZAKAYA');
  });

  it('extracts line items and skips summary/payment lines', () => {
    expect(parsed.items.map((i) => [i.name, i.price])).toEqual([
      ['Spicy Tuna Roll', 14.5],
      ['2x Edamame', 8],
      ['Tonkotsu Ramen', 18],
    ]);
  });

  it('extracts tax, tip, total and currency', () => {
    expect(parsed.tax).toBe(3.34);
    expect(parsed.tip).toBe(8);
    expect(parsed.total).toBe(51.84);
    expect(parsed.currency).toBe('USD');
  });

  it('ignores suggested-tip helper lines', () => {
    const r = parseReceiptText('Burger  10.00\n18% Tip  1.80\nTotal  10.00');
    expect(r.tip).toBe(0);
  });

  it('detects yen and uses whole numbers', () => {
    const r = parseReceiptText('ラーメン屋\nRamen  ¥1,200\nTotal  ¥1,200');
    expect(r.currency).toBe('JPY');
    expect(r.items[0].price).toBe(1200);
  });

  it('falls back to items + tax + tip when no total line exists', () => {
    const r = parseReceiptText('Burger  10.00\nFries  4.00\nTax  1.12');
    expect(r.total).toBe(15.12);
  });
});

describe('calculateMemberSplits', () => {
  it('splits shared items and spreads tax/tip proportionally, summing exactly', () => {
    const items = [item('roll', 14.5, ['a']), item('karaage', 12, ['a', 'b']), item('ramen', 18, ['b'])];
    const { memberShares, totalCalculated } = calculateMemberSplits(items, 4.86, 10);
    expect(totalCalculated).toBeCloseTo(59.36, 2);
    expect(sum(memberShares)).toBeCloseTo(59.36, 2);
    expect(memberShares.a).toBeGreaterThan(0);
    expect(memberShares.b).toBeGreaterThan(memberShares.a);
  });

  it('assigns leftover cents so three-way splits still add up', () => {
    const { memberShares } = calculateMemberSplits([item('pizza', 10, ['a', 'b', 'c'])], 0, 0);
    expect(Object.values(memberShares).sort()).toEqual([3.33, 3.33, 3.34]);
  });

  it('splits tax equally when asked', () => {
    const items = [item('x', 30, ['a']), item('y', 10, ['b'])];
    const { memberShares } = calculateMemberSplits(items, 4, 0, 'equal');
    expect(memberShares).toEqual({ a: 32, b: 12 });
  });

  it('ignores unassigned items', () => {
    const { memberShares, totalCalculated } = calculateMemberSplits([item('x', 5, [])], 1, 1);
    expect(memberShares).toEqual({});
    expect(totalCalculated).toBe(0);
  });

  it('uses whole yen when decimalPlaces is 0', () => {
    const { memberShares } = calculateMemberSplits([item('x', 1000, ['a', 'b', 'c'])], 0, 0, 'proportional', 0);
    expect(sum(memberShares)).toBe(1000);
    expect(Object.values(memberShares).every(Number.isInteger)).toBe(true);
  });
});
