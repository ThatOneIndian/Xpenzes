// Runs the cross-platform golden cases in shared/fixtures against the legacy implementation.
// The native iOS and Android apps run the same JSON files, so this keeps all three in agreement.
import { splitUnitsByWeight } from '../splitMath';
import { computePairDebts, summarizeForUser } from '../balances';
import { formatMoney, getExpenseRate, CURRENCIES, FALLBACK_RATES, currencyDecimals } from '../currency';
import { csvCell, toCsv } from '../csv';
import { guessCategory, getCategory, CATEGORIES } from '../categories';
import { buildInviteUrl, parseInviteCode } from '../invite';
import { parseReceiptText, calculateMemberSplits, rowsFromOcrLines } from '../receiptScanner';

jest.mock('@react-native-async-storage/async-storage', () => ({
  setItem: jest.fn(() => Promise.resolve()),
  getItem: jest.fn(() => Promise.resolve(null)),
  removeItem: jest.fn(() => Promise.resolve()),
}));

const fx = (name: string) => require(`../../../shared/fixtures/${name}.json`);
const num = (v: any) => (v === null || v === undefined ? v : Number(v));
const numMap = (m: Record<string, string>) => Object.fromEntries(Object.entries(m).map(([k, v]) => [k, Number(v)]));
const expenses = (rows: any[]) => rows.map((e) => ({ ...e, amount: num(e.amount), exchange_rate_to_usd: num(e.exchange_rate_to_usd) }));
const splits = (rows: any[]) => rows.map((s) => ({ ...s, amount_owed: num(s.amount_owed) }));

describe('fixtures: splitMath', () => {
  fx('splitMath').cases.forEach((c: any) => {
    it(c.name, () => {
      const result = splitUnitsByWeight(c.totalUnits, c.weights.map(([id, w]: [string, string]) => ({ id, weight: Number(w) })));
      expect(result).toEqual(c.expected);
    });
  });
});

describe('fixtures: balances', () => {
  const f = fx('balances');
  const key = (d: any) => `${d.groupId}|${d.debtorId}|${d.creditorId}`;

  // Cases marked legacy:false describe behavior the native apps changed on purpose (see the
  // case's note); the legacy implementation is kept as it shipped.
  const legacyCases = (cases: any[]) => cases.filter((c) => c.legacy !== false);

  legacyCases(f.computePairDebts).forEach((c: any) => {
    it(c.name, () => {
      const debts = computePairDebts(expenses(c.expenses), splits(c.splits));
      expect(debts.map(key).sort()).toEqual(c.expected.map(key).sort());
      c.expected.forEach((want: any) => {
        const got = debts.find((d) => key(d) === key(want))!;
        expect(got.currency).toBe(want.currency);
        expect(got.amount).toBeCloseTo(Number(want.amount), 6);
        if (want.breakdown) expect(got.breakdown).toEqual(numMap(want.breakdown));
      });
    });
  });

  legacyCases(f.summarizeForUser).forEach((c: any) => {
    it(c.name, () => {
      const rates = numMap(c.homeRates);
      const toHome = (amount: number, currency: string | null) => amount * ((currency && rates[currency]) || 1);
      const summary = summarizeForUser(computePairDebts(expenses(c.expenses), splits(c.splits)), c.userId, toHome);
      expect(summary.owed).toBeCloseTo(Number(c.expected.owed), 6);
      expect(summary.owe).toBeCloseTo(Number(c.expected.owe), 6);
    });
  });
});

describe('fixtures: currency', () => {
  const f = fx('currency');
  // Currencies added after the Expo app (TWD) are native-only; the legacy app checks the rest.
  const legacyCodes = CURRENCIES.map((c) => c.code);
  const known = (code: string | null) => code == null || legacyCodes.includes(code);
  it('currency table matches', () => {
    const legacyRows = f.currencies.filter((c: any) => known(c.code));
    expect(legacyRows.map((c: any) => [c.code, c.symbol])).toEqual(CURRENCIES.map((c) => [c.code, c.symbol]));
    legacyRows.forEach((c: any) => {
      expect(currencyDecimals(c.code)).toBe(c.decimals);
      expect(FALLBACK_RATES[c.code]).toBeCloseTo(Number(c.fallbackRateToUSD), 8);
    });
  });
  f.formatMoney.filter((c: any) => known(c.currency)).forEach((c: any) => {
    it(`formatMoney ${c.amount} ${c.currency}`, () => expect(formatMoney(Number(c.amount), c.currency)).toBe(c.expected));
  });
  f.getExpenseRate.forEach((c: any) => {
    it(`getExpenseRate: ${c.name}`, () => {
      const expense = c.expense ? { ...c.expense, exchange_rate_to_usd: num(c.expense.exchange_rate_to_usd) } : null;
      expect(getExpenseRate(expense)).toBeCloseTo(Number(c.expected), 8);
    });
  });
});

describe('fixtures: csv', () => {
  const f = fx('csv');
  f.csvCell.forEach((c: any) => it(`csvCell ${JSON.stringify(c.input)}`, () => expect(csvCell(c.input)).toBe(c.expected)));
  f.toCsv.forEach((c: any) => it('toCsv', () => expect(toCsv(c.rows)).toBe(c.expected)));
});

describe('fixtures: categories', () => {
  const f = fx('categories');
  it('category list matches', () => {
    expect(f.categories).toEqual(CATEGORIES.map((c) => ({ id: c.id, label: c.label })));
  });
  f.guessCategory.forEach((c: any) => it(`guess ${c.input}`, () => expect(guessCategory(c.input)).toBe(c.expected)));
  f.getCategory.forEach((c: any) => it(`get ${c.input}`, () => expect(getCategory(c.input).id).toBe(c.expected)));
});

describe('fixtures: invite', () => {
  const f = fx('invite');
  f.buildInviteUrl.forEach((c: any) => it(`build ${c.code}`, () => expect(buildInviteUrl(c.code)).toBe(c.expected)));
  f.parseInviteCode.forEach((c: any) => it(`parse ${c.url}`, () => expect(parseInviteCode(c.url)).toBe(c.expected)));
});

describe('fixtures: receipt', () => {
  const f = fx('receipt');

  // TWD (native-only) receipts are skipped by the legacy parser.
  f.parseReceiptText.filter((c: any) => c.expected.currency !== 'TWD').forEach((c: any) => {
    it(`parse: ${c.name}`, () => {
      const r = parseReceiptText(c.text);
      expect(r.merchant || '').toBe(c.expected.merchant);
      expect(r.items.map((i) => [i.name, i.price])).toEqual(c.expected.items.map(([n, p]: [string, string]) => [n, Number(p)]));
      expect(r.tax).toBeCloseTo(Number(c.expected.tax), 6);
      expect(r.tip).toBeCloseTo(Number(c.expected.tip), 6);
      expect(r.total).toBeCloseTo(Number(c.expected.total), 6);
      expect(r.currency).toBe(c.expected.currency);
    });
  });

  f.calculateMemberSplits.forEach((c: any) => {
    it(`splits: ${c.name}`, () => {
      const items = c.items.map(([id, price, who]: [string, string, string[]]) => ({ id, name: id, price: Number(price), assignedMemberIds: who }));
      const r = calculateMemberSplits(items, Number(c.tax), Number(c.tip), c.taxDistribution, c.decimalPlaces);
      expect(r.memberShares).toEqual(numMap(c.expected.memberShares));
      if (c.expected.subtotal !== undefined) expect(r.subtotal).toBeCloseTo(Number(c.expected.subtotal), 6);
      if (c.expected.totalCalculated !== undefined) expect(r.totalCalculated).toBeCloseTo(Number(c.expected.totalCalculated), 6);
    });
  });

  f.rowsFromOcrLines.forEach((c: any) => {
    it(`rows: ${c.name}`, () => {
      const lines = c.lines.map(([text, left, top, height]: [string, number | null, number | null, number | null]) =>
        left === null ? { text } : { text, frame: { left, top: top!, width: text.length * 10, height: height! } });
      expect(rowsFromOcrLines(lines)).toBe(c.expected);
    });
  });
});
