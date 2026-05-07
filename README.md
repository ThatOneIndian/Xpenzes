# Xpenzes

A React Native mobile application for tracking shared expenses, managing groups, and splitting bills. Built with Expo, TypeScript, and Supabase.

## Features

* **Authentication & Profiles**: 
  * Google OAuth integration via Supabase with deep linking.
  * Protected app routing with automatic redirection based on auth state.
  * Automatic profile creation and metadata synchronization.
* **Navigation & UI**:
  * Expo Router file-based navigation with a polished bottom tab bar.
  * **Production-Ready UI**: Integrated `SafeAreaView` for consistent layouts on devices with notches and edge-to-edge displays.
  * **Icon Reliability**: Explicit font pre-loading ensures vector icons load instantly in production builds.
* **Friend Management**:
  * Search for users by username to send friend requests.
  * Dedicated notification center to accept or decline incoming requests.
* **Groups & Expense Tracking**:
  * Create groups and invite friends.
  * Dynamic group details with member management and activity ledger.
  * **Intelligent Bill Splitting**: Add expenses with support for equal splits or custom amounts.
  * **Debt Settlement**: Visual "Group Balances" view with a streamlined "Settle Up" flow to track payments between members.
* **Notifications**: Real-time alerts for friend requests, group invites, and payment activities.
* **State Management**: Robust global authentication and session handling using Zustand.

## Tech Stack

* **Framework**: React Native with [Expo SDK 53](https://expo.dev/)
* **Backend**: [Supabase](https://supabase.com/) (PostgreSQL, Auth, RLS, Storage)
* **Routing**: Expo Router v5
* **State Management**: [Zustand](https://github.com/pmndrs/zustand)
* **Icons**: `@expo/vector-icons` (Ionicons)
* **Styling**: Native StyleSheet with `react-native-safe-area-context` for adaptive layouts.

## Getting Started

1. Install dependencies:
   ```bash
   npm install
   ```

2. Set up your environment variables:
   Create a `.env.local` file in the root directory.
   Add your Supabase credentials:
   ```env
   EXPO_PUBLIC_SUPABASE_URL=your_supabase_url_here
   EXPO_PUBLIC_SUPABASE_KEY=your_supabase_anon_key_here
   ```

3. Start the Expo development server (clearing the cache is recommended):
   ```bash
   npx expo start -c
   ```
   *(Note: If you are testing on a physical Android device and the app fails to load, use the tunnel flag to bypass local network firewalls: `npx expo start --tunnel`)*

4. Open the app on your physical device using the Expo Go app, or press i / a to open on an iOS Simulator / Android Emulator.