import { create } from 'zustand';
import { supabase } from './supabase';
import { fetchRateToUSD } from './currency';

interface PrefsState {
  homeCurrency: string;
  /** 1 unit of home currency = X USD */
  homeRateToUSD: number;
  load: (userId: string) => Promise<void>;
  setHomeCurrency: (userId: string, code: string) => Promise<void>;
  /** Converts a USD amount into the home currency */
  fromUSD: (usd: number) => number;
}

export const usePrefsStore = create<PrefsState>((set, get) => ({
  homeCurrency: 'USD',
  homeRateToUSD: 1,

  load: async (userId) => {
    const { data } = await supabase.from('profiles').select('home_currency').eq('id', userId).single();
    const code = data?.home_currency || 'USD';
    set({ homeCurrency: code, homeRateToUSD: await fetchRateToUSD(code) });
  },

  setHomeCurrency: async (userId, code) => {
    const previous = get().homeCurrency;
    set({ homeCurrency: code, homeRateToUSD: await fetchRateToUSD(code) });
    // .select() makes a blocked update (0 rows changed) show up as an error instead of silently "succeeding"
    const { data, error } = await supabase
      .from('profiles')
      .update({ home_currency: code })
      .eq('id', userId)
      .select('home_currency');
    if (error || !data || data.length === 0) {
      set({ homeCurrency: previous, homeRateToUSD: await fetchRateToUSD(previous) });
      throw error;
    }
  },

  fromUSD: (usd) => usd / (get().homeRateToUSD || 1),
}));
