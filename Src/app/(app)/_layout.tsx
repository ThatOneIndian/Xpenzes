import { Stack } from 'expo-router';

export default function AppLayout() {
  return (
    <Stack
      screenOptions={{
        // Global header configuration to blend smoothly with your space theme
        headerStyle: {
          backgroundColor: '#0b0c1a', 
        },
        headerTintColor: '#ffffff', // Ensures the '<' back arrow and text are crisp white
        headerTitleStyle: {
          fontFamily: 'CormorantGaramond_600SemiBold',
          fontSize: 24,
        },
        headerShadowVisible: false, // Disables the default native bottom divider border line
        headerBackTitle: 'Back', // Overrides the ugly folder paths like '(tabs)' with a uniform string
      }}
    >
      {/* 1. Main Bottom Tab Group */}
      <Stack.Screen name="(tabs)" options={{ headerShown: false }} />

      {/* 2. Group Dynamics */}
      <Stack.Screen 
        name="group/[id]" 
        options={{ 
          title: 'Group Details', 
          headerShown: true,
        }} 
      />

      {/* 3. Modal Presentation Overlays */}
      <Stack.Screen 
        name="create-group" 
        options={{ 
          title: 'Create Group',
          presentation: 'modal',
          headerShown: false,
        }} 
      />
      
      <Stack.Screen 
        name="add-friend" 
        options={{ 
          title: 'Add Friend',
          presentation: 'modal',
          headerShown: false, // Kept false so your custom search bar header works perfectly
        }} 
      />

      {/* --- REGISTER MISSING SCREENS TO FIX CLIPPING AND TITLES --- */}
      <Stack.Screen 
        name="profile" 
        options={{ 
          title: 'Edit Profile',
          headerShown: true,
        }} 
      />

      <Stack.Screen 
        name="friends" 
        options={{ 
          title: 'My Friends',
          headerShown: true,
        }} 
      />

      <Stack.Screen
        name="group/add-expense"
        options={{
          title: 'Add Expense',
          headerShown: true,
        }}
      />

      <Stack.Screen 
        name="change-password" 
        options={{ title: 'Change Password', headerShown: true }} 
      />

      <Stack.Screen 
        name="delete-account" 
        options={{ title: 'Delete Account', headerShown: true }} 
      />

      {/* Opened from invite links (hoshizora-xpenzes://join/<code>) */}
      <Stack.Screen
        name="join/[code]"
        options={{ headerShown: false }}
      />
    </Stack>
  );
}