// Shared currency helpers. All balances are computed in USD (using each expense's saved rate)
// and converted to the user's home currency only for display.

export const CURRENCIES = [
  { code: 'USD', symbol: '$' },
  { code: 'JPY', symbol: '¥' },
  { code: 'EUR', symbol: '€' },
  { code: 'GBP', symbol: '£' },
] as const;

export type CurrencyCode = (typeof CURRENCIES)[number]['code'];

// Rough "1 unit = X USD" values, used only when the live rate can't be fetched
export const FALLBACK_RATES: Record<string, number> = {
  USD: 1.0,
  JPY: 1 / 155.0,
  EUR: 1.08,
  GBP: 1.25,
};

export const currencySymbol = (code?: string | null) =>
  CURRENCIES.find((c) => c.code === (code || 'USD').toUpperCase())?.symbol || '$';

export const currencyDecimals = (code?: string | null) => ((code || 'USD').toUpperCase() === 'JPY' ? 0 : 2);

export const formatMoney = (amount: number, code: string = 'USD') => {
  const decimals = currencyDecimals(code);
  const sign = amount < 0 ? '-' : '';
  return `${sign}${currencySymbol(code)}${Math.abs(amount).toFixed(decimals)}`;
};

/** The "1 unit = X USD" rate saved on an expense, with a fallback for old rows. */
export const getExpenseRate = (expense?: { exchange_rate_to_usd?: any; currency?: string | null } | null): number => {
  if (!expense) return 1.0;
  const saved = Number(expense.exchange_rate_to_usd);
  if (saved > 0) return saved;
  return FALLBACK_RATES[(expense.currency || 'USD').toUpperCase()] || 1.0;
};

/** Live "1 unit = X USD" rate, falling back to a fixed estimate when offline. */
export const fetchRateToUSD = async (code: string): Promise<number> => {
  if (code === 'USD') return 1.0;
  try {
    const response = await fetch(`https://open.er-api.com/v6/latest/${code}`);
    const data = await response.json();
    const rate = Number(data?.rates?.USD);
    if (rate > 0) return rate;
    throw new Error('USD rate missing from payload');
  } catch (error) {
    console.warn(`Using fallback ${code}/USD rate:`, error);
    return FALLBACK_RATES[code] || 1.0;
  }
};
