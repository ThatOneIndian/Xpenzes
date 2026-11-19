import { Stack, useRouter, useSegments } from "expo-router";
import React, { useEffect, useRef, useState } from "react";
import { StatusBar } from "expo-status-bar";
import { useAuthStore } from "../utils/authStore";
import { supabase } from "../utils/supabase";
import * as SplashScreen from 'expo-splash-screen';
import * as Linking from 'expo-linking';
import { usePrefsStore } from "../utils/prefsStore";
import { registerForPushNotifications, onNotificationTapped } from "../utils/push";
import { parseInviteCode, savePendingInvite, takePendingInvite } from "../utils/invite";

// --- FONT IMPORTS ---
import { useFonts } from 'expo-font';
import { Ionicons, FontAwesome } from '@expo/vector-icons';
import { 
  CormorantGaramond_300Light,
  CormorantGaramond_400Regular,
  CormorantGaramond_600SemiBold,
  CormorantGaramond_300Light_Italic
} from '@expo-google-fonts/cormorant-garamond';
import {
  Outfit_300Light,
  Outfit_400Regular,
  Outfit_500Medium,
  Outfit_600SemiBold
} from '@expo-google-fonts/outfit';
SplashScreen.preventAutoHideAsync().catch(() => {});

export default function RootLayout() {
  const { session, isInitialized, hasProfile, setSession } = useAuthStore();
  const segments = useSegments();
  const router = useRouter();
  const [appIsReady, setAppIsReady] = useState(false);

  // --- MERGED FONT LOADER ---
  const [fontsLoaded, fontError] = useFonts({
    ...Ionicons.font,
    ...FontAwesome.font,
    CormorantGaramond_300Light,
    CormorantGaramond_400Regular,
    CormorantGaramond_600SemiBold,
    CormorantGaramond_300Light_Italic,
    Outfit_300Light,
    Outfit_400Regular,
    Outfit_500Medium,
    Outfit_600SemiBold,
  });

  // 1. Initial Setup: Check env and start auth listener
  useEffect(() => {
    // Check if Supabase env variables are missing (Common OTA update issue)
    if (!process.env.EXPO_PUBLIC_SUPABASE_URL || !process.env.EXPO_PUBLIC_SUPABASE_KEY) {
      console.error("❌ CRITICAL ERROR: Supabase environment variables are missing! This will cause the app to crash.");
    }

    // Explicitly fetch the session once on mount to ensure isInitialized becomes true
    supabase.auth.getSession().then(({ data: { session } }) => {
      setSession(session);
    }).catch(err => {
      console.error("❌ Error fetching initial session:", err);
      // Even if it fails, we should mark as initialized to avoid hanging on a grey screen
      setSession(null); 
    });

    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, session) => {
      setSession(session); 
    });

    return () => subscription.unsubscribe();
  }, []);

  // 2. Hide splash screen when ready
  useEffect(() => {
    if (fontsLoaded && isInitialized) {
      setAppIsReady(true);
      SplashScreen.hideAsync().catch(() => {});
    }
    
    if (fontError) {
      console.error("❌ Font Loading Error:", fontError);
      // We still want to hide the splash screen so the user doesn't see a hang
      setAppIsReady(true);
      SplashScreen.hideAsync().catch(() => {});
    }
  }, [fontsLoaded, isInitialized, fontError]);

  // 3. Handle routing based on auth and profile state
  useEffect(() => {
    if (!appIsReady || hasProfile === null) return;

    const inAppGroup = segments[0] === '(app)';
    const inAuthGroup = segments[0] === '(auth)';
    const isOnCreateAccount = segments.includes('create-account');

    if (!session && !inAuthGroup) {
      router.replace('/(auth)/sign-in');
    } else if (session && !hasProfile && (!inAuthGroup || !isOnCreateAccount)) {
      router.replace('/(auth)/create-account');
    } else if (session && hasProfile && !inAppGroup) {
      router.replace('/(app)/(tabs)');
    }

  }, [session, appIsReady, hasProfile, segments]);

  // 4. Remember invite links opened while signed out, so they can be used after sign-in
  // Each opened link is handled once; otherwise a link opened by one user would be
  // re-used for whoever signs in next on this device.
  const openedUrl = Linking.useLinkingURL();
  const handledUrlRef = useRef<string | null>(null);
  useEffect(() => {
    if (!openedUrl || openedUrl === handledUrlRef.current) return;
    handledUrlRef.current = openedUrl;
    const code = parseInviteCode(openedUrl);
    // Signed in: expo-router opens /join/<code> directly. Signed out: remember it for after sign-in.
    if (code && !session) savePendingInvite(code);
  }, [openedUrl]);

  // 5. Once fully signed in: load preferences, enable push, and finish any saved invite
  const userId = session?.user?.id;
  useEffect(() => {
    if (!appIsReady || !userId || !hasProfile) return;

    usePrefsStore.getState().load(userId).catch((err) => console.warn('Could not load preferences:', err));
    registerForPushNotifications();

    takePendingInvite().then((code) => {
      if (code) router.push({ pathname: '/join/[code]', params: { code } });
    });
  }, [appIsReady, userId, hasProfile]);

  // 6. Tapping a push notification opens the notifications tab
  useEffect(() => onNotificationTapped(() => {
    router.push('/(app)/(tabs)/notifications');
  }), []);

  if (!appIsReady) {
    return null;
  }

  return (
    <React.Fragment>
      <StatusBar style="auto" />
      <Stack screenOptions={{ headerShown: false }}>
        <Stack.Screen name="(app)" />
        <Stack.Screen name="(auth)" />
      </Stack>
    </React.Fragment>
  );
}