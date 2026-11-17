import { currencyDecimals, getExpenseRate } from './currency';

export type BalanceExpense = {
  id: number | string;
  group_id: string;
  paid_by: string;
  amount: number | string;
  currency?: string | null;
  exchange_rate_to_usd?: any;
};

export type BalanceSplit = {
  expenses_id: number | string;
  user_id: string;
  amount_owed: number | string;
};

export type PairDebt = {
  groupId: string;
  debtorId: string;
  creditorId: string;
  /** The currency the debt is in, or null when several currencies are mixed (then `amount` is USD). */
  currency: string | null;
  /** What the debtor owes: in `currency`, or in USD when mixed. */
  amount: number;
  /** The same debt in USD, using each expense's saved rate. */
  amountUSD: number;
  /** Net owed per original currency, from the debtor's side (can include negatives when mixed). */
  breakdown: Record<string, number>;
};

const roundTo = (value: number, code: string) => {
  const factor = Math.pow(10, currencyDecimals(code));
  return Math.round(value * factor) / factor;
};

// Smaller than half a cent (or half a yen) counts as zero
const isZero = (value: number, code: string) => Math.abs(value) < 0.5 / Math.pow(10, currencyDecimals(code));

/**
 * Works out who owes whom, per group and per pair of people.
 *
 * If everything still owed between two people is in one currency, the debt stays in that
 * currency, with no conversion, so a euro-only group always shows exact euros.
 * Only when currencies are genuinely mixed is the debt combined in USD using each
 * expense's saved exchange rate.
 */
export const computePairDebts = (expenses: BalanceExpense[], splits: BalanceSplit[]): PairDebt[] => {
  const expenseById = new Map(expenses.map((e) => [String(e.id), e]));
  // key: group|personA|personB (A < B). native: positive = A owes B.
  const pairs = new Map<string, { groupId: string; a: string; b: string; native: Record<string, number>; usd: number }>();

  splits.forEach((split) => {
    const expense = expenseById.get(String(split.expenses_id));
    if (!expense) return;
    const debtor = split.user_id;
    const creditor = expense.paid_by;
    const owed = Number(split.amount_owed) || 0;
    if (!debtor || !creditor || debtor === creditor || owed === 0) return;

    const [a, b] = debtor < creditor ? [debtor, creditor] : [creditor, debtor];
    const key = `${expense.group_id}|${a}|${b}`;
    if (!pairs.has(key)) pairs.set(key, { groupId: expense.group_id, a, b, native: {}, usd: 0 });
    const pair = pairs.get(key)!;

    const sign = debtor === a ? 1 : -1;
    const code = (expense.currency || 'USD').toUpperCase();
    pair.native[code] = (pair.native[code] || 0) + sign * owed;
    pair.usd += sign * owed * getExpenseRate(expense);
  });

  const debts: PairDebt[] = [];
  pairs.forEach(({ groupId, a, b, native, usd }) => {
    const open = Object.entries(native).filter(([code, value]) => !isZero(value, code));
    if (open.length === 0) return; // fully settled, whatever the rates did

    if (open.length === 1) {
      const [code, net] = open[0];
      const aOwes = net > 0;
      debts.push({
        groupId,
        debtorId: aOwes ? a : b,
        creditorId: aOwes ? b : a,
        currency: code,
        amount: roundTo(Math.abs(net), code),
        amountUSD: Math.abs(usd),
        breakdown: { [code]: roundTo(Math.abs(net), code) },
      });
      return;
    }

    // Mixed currencies: combine in USD
    if (Math.abs(usd) < 0.005) return;
    const aOwes = usd > 0;
    const breakdown: Record<string, number> = {};
    open.forEach(([code, value]) => { breakdown[code] = roundTo(aOwes ? value : -value, code); });
    debts.push({
      groupId,
      debtorId: aOwes ? a : b,
      creditorId: aOwes ? b : a,
      currency: null,
      amount: Math.round(Math.abs(usd) * 100) / 100,
      amountUSD: Math.abs(usd),
      breakdown,
    });
  });

  return debts;
};

/**
 * One person's totals, converted with `toHome(amount, currency)` (currency null = USD).
 * Groups are netted first, so being owed €10 and owing €4 in the same group counts as owed €6.
 */
export const summarizeForUser = (
  debts: PairDebt[],
  userId: string,
  toHome: (amount: number, currency: string | null) => number
): { owed: number; owe: number; netByGroup: Record<string, number> } => {
  const netByGroup: Record<string, number> = {};
  debts.forEach((d) => {
    if (d.creditorId !== userId && d.debtorId !== userId) return;
    const value = toHome(d.amount, d.currency);
    netByGroup[d.groupId] = (netByGroup[d.groupId] || 0) + (d.creditorId === userId ? value : -value);
  });

  let owed = 0;
  let owe = 0;
  Object.values(netByGroup).forEach((net) => {
    if (net > 0.005) owed += net;
    else if (net < -0.005) owe += -net;
  });
  return { owed, owe, netByGroup };
};
