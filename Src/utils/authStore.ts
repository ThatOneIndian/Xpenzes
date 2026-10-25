import { create } from 'zustand';
import { Session } from '@supabase/supabase-js';
import { supabase } from './supabase';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { unregisterPushNotifications } from './push';

interface AuthState {
  session: Session | null;
  isInitialized: boolean;
  hasProfile: boolean | null;
  setSession: (session: Session | null) => Promise<void>;
  setHasProfile: (status: boolean) => void;
  signOut: () => Promise<void>;
}

export const useAuthStore = create<AuthState>((set) => ({
  session: null,
  isInitialized: false,
  hasProfile: null,
  
  setHasProfile: (status) => set({ hasProfile: status }),

  setSession: async (session) => {
    try {
      set({ session, hasProfile: session ? null : false });

      if (session) {
        const { data, error } = await supabase
          .from('profiles')
          .select('id')
          .eq('id', session.user.id)
          .single();

        if (error && error.code !== 'PGRST116') {
          console.error("❌ Error fetching profile:", error);
        }
        
        set({ hasProfile: !!data, isInitialized: true });
      } else {
        set({ hasProfile: false, isInitialized: true });
      }
    } catch (error) {
      console.error("❌ AuthStore setSession Error:", error);
      // Ensure we don't hang the app if there's a network error
      set({ isInitialized: true });
    }
  },
  signOut: async () => {
    // Stop pushes to this device while we still have a session to do it with
    await unregisterPushNotifications();

    // 1. Reset UI state
    set({ session: null, hasProfile: false });

    // 2. Clear Supabase auth session from storage safely without nuking user drafts/preferences
    try {
      const { error } = await supabase.auth.signOut();
      if (error) throw error;
    } catch (error) {
      console.log("Supabase signOut error:", error);
      // Server sign-out failed (e.g. offline); still clear the session on this device
      await supabase.auth.signOut({ scope: 'local' }).catch(() => {});
    }

    try {
      const allKeys = await AsyncStorage.getAllKeys();
      const authKeys = allKeys.filter(k => k.startsWith('sb-') || k.includes('auth-token') || k.includes('supabase'));
      if (authKeys.length > 0) {
        await AsyncStorage.multiRemove(authKeys);
      }
    } catch (err) {
      console.log("Error clearing auth keys from storage:", err);
    }
  },
}));