import 'react-native-url-polyfill/auto';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { createClient } from '@supabase/supabase-js';
import * as Linking from 'expo-linking';

const supabaseUrl = process.env.EXPO_PUBLIC_SUPABASE_URL;
const supabaseKey = process.env.EXPO_PUBLIC_SUPABASE_KEY;

if (!supabaseUrl || !supabaseKey) {
  console.warn("⚠️ Supabase environment variables are missing. Initialization will fail.");
}

//Setup the Client
export const supabase = createClient(
  supabaseUrl || '',
  supabaseKey || '', 
  {
    auth: {
      storage: AsyncStorage,
      autoRefreshToken: true,
      persistSession: true,
      detectSessionInUrl: false,
    },
  }
);

// Helper to extract session from URL (supports both hash fragment and query params)
export const createSessionFromUrl = async (url: string) => {
  try {
    console.log("Parsing URL for tokens:", url);
    
    // Check for tokens in hash fragment (#) or query params (?)
    let params: URLSearchParams | null = null;
    if (url.includes('#')) {
      params = new URLSearchParams(url.split('#')[1]);
    } else if (url.includes('?')) {
      params = new URLSearchParams(url.split('?')[1]);
    }

    if (!params) {
      console.log("No params found in URL:", url);
      return;
    }

    const access_token = params.get('access_token');
    const refresh_token = params.get('refresh_token');
    const code = params.get('code');

    if (access_token && refresh_token) {
      const { error } = await supabase.auth.setSession({
        access_token,
        refresh_token,
      });
      if (error) {
        console.error("Error setting session in Supabase:", error);
      } else {
        console.log("Session set successfully via tokens!");
      }
    } else if (code) {
      const { error } = await supabase.auth.exchangeCodeForSession(code);
      if (error) {
        console.error("Error exchanging code for session:", error);
      } else {
        console.log("Session set successfully via auth code!");
      }
    } else {
      console.log("No valid auth tokens or code found in URL.");
    }
  } catch (err) {
    console.error("Exception in createSessionFromUrl:", err);
  }
};

const handleUrl = (url: string | null) => {
  if (!url) return;
  createSessionFromUrl(url);
};

// Listen for deep links when the app is already open
Linking.addEventListener('url', ({ url }) => handleUrl(url));

// Check for deep link that opened the app from cold start
Linking.getInitialURL().then((url) => handleUrl(url));