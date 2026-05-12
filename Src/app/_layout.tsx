import { Stack, useRouter, useSegments } from "expo-router";
import React, { useEffect, useState } from "react";
import { StatusBar } from "expo-status-bar";
import { useAuthStore } from "../utils/authStore";
import { supabase } from "../utils/supabase";
import { useFonts } from 'expo-font';
import Ionicons from '@expo/vector-icons/Ionicons';
import FontAwesome from "@expo/vector-icons/FontAwesome";
import * as SplashScreen from 'expo-splash-screen';

// Prevent the splash screen from auto-hiding before asset loading is complete.
SplashScreen.preventAutoHideAsync().catch(() => {
  /* reloading the app might cause this to error, so we catch it */
});

export default function RootLayout() {
  const { session, isInitialized, hasProfile, setSession } = useAuthStore();
  const segments = useSegments();
  const router = useRouter();
  const [appIsReady, setAppIsReady] = useState(false);

  // Load fonts - Include FontAwesome as well just in case
  const [fontsLoaded, fontError] = useFonts({
    ...Ionicons.font,
    ...FontAwesome.font,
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
    
    if (!session && inAppGroup) {
      router.replace('/(auth)/sign-in');
    } else if (session && !hasProfile && (!inAuthGroup || !isOnCreateAccount)) {
      router.replace('/(auth)/create-account');
    } else if (session && hasProfile && !inAppGroup) {
      router.replace('/(app)/(tabs)');
    }
    
  }, [session, appIsReady, hasProfile, segments]);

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