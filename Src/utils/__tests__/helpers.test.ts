import { toCsv, csvCell } from '../csv';
import { guessCategory, getCategory } from '../categories';
import { formatMoney, getExpenseRate } from '../currency';
import { buildInviteUrl, parseInviteCode } from '../invite';

jest.mock('@react-native-async-storage/async-storage', () => ({
  setItem: jest.fn(() => Promise.resolve()),
  getItem: jest.fn(() => Promise.resolve(null)),
  removeItem: jest.fn(() => Promise.resolve()),
}));

describe('csv', () => {
  it('quotes cells with commas, quotes and newlines', () => {
    expect(csvCell('Dinner, drinks')).toBe('"Dinner, drinks"');
    expect(csvCell('The "good" place')).toBe('"The ""good"" place"');
    expect(csvCell('a\nb')).toBe('"a\nb"');
  });

  it('neutralizes spreadsheet formulas but keeps negative numbers', () => {
    expect(csvCell('=HYPERLINK("x")')).toBe(`"'=HYPERLINK(""x"")"`);
    expect(csvCell('-12.50')).toBe('-12.50');
  });

  it('joins rows with CRLF', () => {
    expect(toCsv([['a', 1], ['b', null]])).toBe('a,1\r\nb,');
  });
});

describe('categories', () => {
  it('guesses from descriptions and merchants', () => {
    expect(guessCategory('Uber to airport')).toBe('transport');
    expect(guessCategory('SAKURA IZAKAYA')).toBe('food');
    expect(guessCategory('Trader Joe\'s')).toBe('groceries');
    expect(guessCategory('October rent')).toBe('rent');
    expect(guessCategory('Mystery thing')).toBeNull();
  });

  it('falls back to General for unknown ids', () => {
    expect(getCategory('nope').id).toBe('general');
    expect(getCategory('settlement').id).toBe('settlement');
  });
});

describe('currency', () => {
  it('formats with the right symbol and decimals', () => {
    expect(formatMoney(12.5, 'USD')).toBe('$12.50');
    expect(formatMoney(1200.4, 'JPY')).toBe('¥1200');
    expect(formatMoney(-3, 'EUR')).toBe('-€3.00');
  });

  it('prefers the saved rate and falls back for old rows', () => {
    expect(getExpenseRate({ exchange_rate_to_usd: 0.9, currency: 'EUR' })).toBe(0.9);
    expect(getExpenseRate({ exchange_rate_to_usd: null, currency: 'GBP' })).toBe(1.25);
    expect(getExpenseRate(null)).toBe(1);
  });
});

describe('invite links', () => {
  it('round-trips a code through a URL', () => {
    const url = buildInviteUrl('a1b2c3d4e5');
    expect(url).toBe('hoshizora-xpenzes://join/a1b2c3d4e5');
    expect(parseInviteCode(url)).toBe('a1b2c3d4e5');
    expect(parseInviteCode('exp+xpenzes://expo-development-client/?url=x')).toBeNull();
    expect(parseInviteCode(null)).toBeNull();
  });
});
