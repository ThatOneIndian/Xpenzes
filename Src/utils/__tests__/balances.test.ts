import { computePairDebts, summarizeForUser, BalanceExpense, BalanceSplit } from '../balances';

const G = 'group-1';
const exp = (id: number, paidBy: string, amount: number, currency: string, rate: number): BalanceExpense => ({
  id, group_id: G, paid_by: paidBy, amount, currency, exchange_rate_to_usd: rate,
});
const split = (id: number, user: string, owed: number): BalanceSplit => ({ expenses_id: id, user_id: user, amount_owed: owed });

describe('computePairDebts', () => {
  it('keeps a single-currency debt in that currency', () => {
    const debts = computePairDebts(
      [exp(1, 'alex', 60, 'EUR', 1.12)],
      [split(1, 'alex', 30), split(1, 'sam', 30)]
    );
    expect(debts).toHaveLength(1);
    expect(debts[0]).toMatchObject({ debtorId: 'sam', creditorId: 'alex', currency: 'EUR', amount: 30 });
  });

  it('settling in the same currency clears the debt even when the rate changed', () => {
    const debts = computePairDebts(
      [
        exp(1, 'alex', 60, 'EUR', 1.12), // Sam owes €30 at 1.12
        exp(2, 'sam', 30, 'EUR', 1.10), // Sam pays back €30 later at 1.10
      ],
      [split(1, 'alex', 30), split(1, 'sam', 30), split(2, 'alex', 30)]
    );
    // Old behaviour left a $0.60 "debt" from the rate change; now it's square
    expect(debts).toHaveLength(0);
  });

  it('nets debts in both directions within one currency', () => {
    const debts = computePairDebts(
      [exp(1, 'alex', 100, 'GBP', 1.25), exp(2, 'sam', 40, 'GBP', 1.3)],
      [split(1, 'sam', 50), split(1, 'alex', 50), split(2, 'alex', 20), split(2, 'sam', 20)]
    );
    expect(debts).toEqual([
      expect.objectContaining({ debtorId: 'sam', creditorId: 'alex', currency: 'GBP', amount: 30 }),
    ]);
  });

  it('uses whole yen', () => {
    const debts = computePairDebts(
      [exp(1, 'alex', 1000, 'JPY', 1 / 150)],
      [split(1, 'alex', 333), split(1, 'sam', 334), split(1, 'kai', 333)]
    );
    expect(debts.map((d) => [d.debtorId, d.amount, d.currency]).sort()).toEqual([
      ['kai', 333, 'JPY'],
      ['sam', 334, 'JPY'],
    ]);
  });

  it('combines mixed currencies in USD with a per-currency breakdown', () => {
    const debts = computePairDebts(
      [exp(1, 'alex', 20, 'EUR', 1.1), exp(2, 'alex', 10, 'USD', 1)],
      [split(1, 'sam', 20), split(2, 'sam', 10)]
    );
    expect(debts).toHaveLength(1);
    expect(debts[0]).toMatchObject({ debtorId: 'sam', creditorId: 'alex', currency: null, amount: 32 });
    expect(debts[0].breakdown).toEqual({ EUR: 20, USD: 10 });
  });

  it('keeps groups separate', () => {
    const debts = computePairDebts(
      [exp(1, 'alex', 10, 'USD', 1), { ...exp(2, 'sam', 10, 'USD', 1), group_id: 'group-2' }],
      [split(1, 'sam', 10), split(2, 'alex', 10)]
    );
    expect(debts).toHaveLength(2);
  });

  it('ignores what people owe themselves', () => {
    expect(computePairDebts([exp(1, 'alex', 10, 'USD', 1)], [split(1, 'alex', 10)])).toEqual([]);
  });
});

describe('summarizeForUser', () => {
  const toHome = (amount: number, currency: string | null) => (currency === 'EUR' ? amount * 1.1 : amount);

  it('converts each debt to the home currency and nets per group', () => {
    const debts = computePairDebts(
      [exp(1, 'alex', 20, 'EUR', 1.1), exp(2, 'sam', 4, 'USD', 1)],
      [split(1, 'sam', 20), split(2, 'alex', 4)]
    );
    // Alex: owed €20 (= 22 in "home") and owes $4 → net owed 18 in this group
    const summary = summarizeForUser(debts, 'alex', toHome);
    expect(summary.owed).toBeCloseTo(18, 5);
    expect(summary.owe).toBe(0);
  });
});
