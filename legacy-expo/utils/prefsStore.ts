import { create } from 'zustand';
import { supabase } from './supabase';
import { FALLBACK_RATES } from './currency';
import { fetchAllRatesToUSD, RatesToUSD } from './fx';

interface PrefsState {
  homeCurrency: string;
  /** 1 unit of home currency = X USD */
  homeRateToUSD: number;
  /** Today's rates for every supported currency (1 unit = X USD) */
  ratesToUSD: RatesToUSD;
  load: (userId: string) => Promise<void>;
  setHomeCurrency: (userId: string, code: string) => Promise<void>;
  /** Converts a USD amount into the home currency */
  fromUSD: (usd: number) => number;
  /** Converts an amount in any currency (null = USD) into the home currency at today's rate */
  toHome: (amount: number, currency: string | null) => number;
  /** Today's "1 unit = X USD" rate for a currency */
  rateFor: (currency: string) => number;
}

export const usePrefsStore = create<PrefsState>((set, get) => ({
  homeCurrency: 'USD',
  homeRateToUSD: 1,
  ratesToUSD: { ...FALLBACK_RATES },

  load: async (userId) => {
    const [{ data }, rates] = await Promise.all([
      supabase.from('profiles').select('home_currency').eq('id', userId).single(),
      fetchAllRatesToUSD(),
    ]);
    const code = data?.home_currency || 'USD';
    set({ homeCurrency: code, ratesToUSD: rates, homeRateToUSD: rates[code] || 1 });
  },

  setHomeCurrency: async (userId, code) => {
    const previous = get().homeCurrency;
    set({ homeCurrency: code, homeRateToUSD: get().rateFor(code) });
    // .select() makes a blocked update (0 rows changed) show up as an error instead of silently "succeeding"
    const { data, error } = await supabase
      .from('profiles')
      .update({ home_currency: code })
      .eq('id', userId)
      .select('home_currency');
    if (error || !data || data.length === 0) {
      set({ homeCurrency: previous, homeRateToUSD: get().rateFor(previous) });
      throw error || new Error('Your home currency could not be saved.');
    }
  },

  rateFor: (currency) => get().ratesToUSD[currency] || FALLBACK_RATES[currency] || 1,

  fromUSD: (usd) => usd / (get().homeRateToUSD || 1),

  toHome: (amount, currency) => {
    if (currency === get().homeCurrency) return amount;
    const usd = currency ? amount * get().rateFor(currency) : amount;
    return usd / (get().homeRateToUSD || 1);
  },
}));
