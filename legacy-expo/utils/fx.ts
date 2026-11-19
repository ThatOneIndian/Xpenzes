import { supabase } from './supabase';
import { CURRENCIES, FALLBACK_RATES } from './currency';

export type RatesToUSD = Record<string, number>; // 1 unit = X USD

/**
 * Today's rates for every supported currency. Tries the live rate service, then the
 * rates the database refreshes daily (fx_rates), then built-in estimates.
 */
export const fetchAllRatesToUSD = async (): Promise<RatesToUSD> => {
  const rates: RatesToUSD = { ...FALLBACK_RATES };

  try {
    const response = await fetch('https://open.er-api.com/v6/latest/USD');
    const data = await response.json();
    if (data?.result === 'success' && data.rates) {
      CURRENCIES.forEach(({ code }) => {
        const perUSD = Number(data.rates[code]);
        if (perUSD > 0) rates[code] = 1 / perUSD;
      });
      return rates;
    }
    throw new Error('Rate service returned no rates');
  } catch (liveError) {
    console.warn('Live exchange rates unavailable, trying saved rates:', liveError);
  }

  try {
    const { data } = await supabase.from('fx_rates').select('currency, rate_to_usd');
    (data || []).forEach((row: any) => {
      const rate = Number(row.rate_to_usd);
      if (rate > 0) rates[row.currency] = rate;
    });
  } catch (dbError) {
    console.warn('Saved exchange rates unavailable, using estimates:', dbError);
  }
  return rates;
};

/** Today's "1 unit = X USD" rate for one currency. */
export const getRateToUSD = async (code: string): Promise<number> => {
  if (code === 'USD') return 1;
  const rates = await fetchAllRatesToUSD();
  return rates[code] || FALLBACK_RATES[code] || 1;
};
