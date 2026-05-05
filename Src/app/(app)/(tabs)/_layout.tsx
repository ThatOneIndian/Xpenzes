import { Tabs } from "expo-router";
import { Ionicons, MaterialIcons } from '@expo/vector-icons'

export default function TabsLayout() {
    return (
        <Tabs screenOptions={{ tabBarActiveTintColor: '#007AFF' }}>
  <Tabs.Screen
    name="index" // If your home file is still Home.tsx, change this to "home" if you renamed it!
    options={{
      title: 'Home',
      tabBarIcon: ({ color }) => <Ionicons name="home" size={24} color={color} />,
    }}
  />
  
  {/* UPDATE THIS SECTION */}
  <Tabs.Screen
    name="groups" // This MUST match the lowercase filename groups.tsx
    options={{
      title: 'Groups', // This is what the user sees in the Nav Bar!
      tabBarIcon: ({ color }) => <Ionicons name="people" size={24} color={color} />,
    }}
  />

  <Tabs.Screen
    name="notifications" // Match the lowercase notifications.tsx
    options={{
      title: 'Notifications',
      tabBarIcon: ({ color }) => <Ionicons name="notifications" size={24} color={color} />,
    }}
  />

  <Tabs.Screen
    name="settings" // Match the lowercase settings.tsx
    options={{
      title: 'Settings',
      tabBarIcon: ({ color }) => <Ionicons name="settings" size={24} color={color} />,
    }}
  />
</Tabs>
    );
}