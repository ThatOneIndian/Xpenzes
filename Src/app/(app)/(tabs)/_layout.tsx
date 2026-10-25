import { Tabs, useFocusEffect } from 'expo-router';
import { Ionicons } from '@expo/vector-icons';
import { View, Text, StyleSheet } from 'react-native';
import { useState, useCallback, useEffect } from 'react';
import { supabase } from '../../../utils/supabase';
import { useAuthStore } from '../../../utils/authStore';
import { useSafeAreaInsets } from 'react-native-safe-area-context';

export default function TabsLayout() {
  const { session } = useAuthStore();
  // Space for the phone's gesture bar / home indicator so it doesn't cover the tab labels
  const insets = useSafeAreaInsets();
  const [unreadCount, setUnreadCount] = useState<number>(0);

  // Fetch count of unread notifications from Supabase
  const fetchUnreadCount = async () => {
    if (!session?.user) return;

    try {
      const { count, error } = await supabase
        .from('notifications')
        .select('*', { count: 'exact', head: true }) // optimized head-only row query
        .eq('user_id', session.user.id)
        .eq('is_read', false); // Assumes you have an 'is_read' boolean column

      if (!error && count !== null) {
        setUnreadCount(count);
      }
    } catch (err) {
      console.error('Error syncing unread badge:', err);
    }
  };

  // Sync count on screen focus shifts
  useFocusEffect(
    useCallback(() => {
      fetchUnreadCount();
    }, [session])
  );

  // Live badge: recount whenever this user's notifications change
  const userId = session?.user?.id;
  useEffect(() => {
    if (!userId) return;
    const channel = supabase
      .channel(`notifications-${userId}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'notifications', filter: `user_id=eq.${userId}` }, () => fetchUnreadCount())
      .subscribe();
    return () => { supabase.removeChannel(channel); };
  }, [userId]);

  return (
    <Tabs
      screenOptions={{
        headerShown: false,
        tabBarActiveTintColor: '#7c9ef8',
        tabBarInactiveTintColor: 'rgba(255, 255, 255, 0.35)',
        tabBarStyle: {
          backgroundColor: '#0b0c1a',
          borderTopWidth: 1,
          borderTopColor: 'rgba(255, 255, 255, 0.06)',
          height: 60 + insets.bottom,
          paddingBottom: 8 + insets.bottom,
          paddingTop: 8,
        },
        tabBarLabelStyle: {
          fontFamily: 'Outfit_500Medium',
          fontSize: 12,
        },
      }}
    >
      
      <Tabs.Screen
        name="index"
        options={{
          title: 'Home',
          tabBarIcon: ({ color, size }) => <Ionicons name="home" size={size} color={color} />,
        }}
      />
      <Tabs.Screen
        name="groups"
        options={{
          title: 'Groups',
          tabBarIcon: ({ color, size }) => <Ionicons name="people" size={size} color={color} />,
        }}
      />
      
      {/* --- NOTIFICATIONS TAB WITH CUSTOM BADGE AND COUNTER --- */}
      <Tabs.Screen
        name="notifications"
        options={{
          title: 'Notifications',
          tabBarIcon: ({ color, size }) => (
            <View style={styles.iconContainer}>
              <Ionicons name="notifications" size={size} color={color} />
              {unreadCount > 0 && (
                <View style={styles.badge}>
                  <Text style={styles.badgeText} numberOfLines={1}>
                    {unreadCount > 99 ? '99+' : unreadCount}
                  </Text>
                </View>
              )}
            </View> 
          ),
        }}
      />
      
      <Tabs.Screen
        name="settings"
        options={{
          title: 'Settings',
          tabBarIcon: ({ color, size }) => <Ionicons name="settings" size={size} color={color} />,
        }}
      />
    </Tabs>
  );
}

const styles = StyleSheet.create({
  iconContainer: {
    width: 24,
    height: 24,
    justifyContent: 'center',
    alignItems: 'center',
    position: 'relative',
  },
  badge: {
    position: 'absolute',
    top: -4,
    right: -6,
    backgroundColor: '#ff3b30', // Native iOS Alert Red
    borderRadius: 9,
    minWidth: 18,
    height: 18,
    justifyContent: 'center',
    alignItems: 'center',
    paddingHorizontal: 4,
    borderWidth: 1.5,
    borderColor: '#0b0c1a', // Dark border matches layout background to avoid visual bleeding
  },
  badgeText: {
    color: '#ffffff',
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 9,
    textAlign: 'center',
    lineHeight: 11,
  },
});