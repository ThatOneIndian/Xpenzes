import { useState, useCallback } from 'react';
import { View, Text, StyleSheet, TouchableOpacity, ScrollView } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useAuthStore } from '../../../utils/authStore';
import { useRouter, useFocusEffect } from 'expo-router';
import { Ionicons } from '@expo/vector-icons';
import { supabase } from '../../../utils/supabase';
import Starfield from '../../../components/Starfield';

export default function SettingsScreen() {
  const { session, signOut } = useAuthStore();
  const router = useRouter();
  const [profileName, setProfileName] = useState<string>('');

  useFocusEffect(
    useCallback(() => {
      async function loadProfile() {
        if (!session?.user) return;
        const { data } = await supabase
          .from('profiles')
          .select('full_name, username')
          .eq('id', session.user.id)
          .single();
        if (data?.full_name || data?.username) {
          setProfileName(data.full_name || `@${data.username}`);
        }
      }
      loadProfile();
    }, [session])
  );

  // Safely grab the user's name or fallback to the start of their email
  const displayName = profileName
    || session?.user?.user_metadata?.full_name 
    || session?.user?.email?.split('@')[0] 
    || 'User';
    
  const email = session?.user?.email || '';

  const handleSignOut = async () => {
    await signOut();
    router.replace('/(auth)/sign-in'); 
  };

  return (
    <SafeAreaView style={styles.container}>
      <Starfield />
      
      <View style={styles.headerContainer}>
        <Text style={styles.headerTitle}>Settings</Text>
      </View>

      <ScrollView 
        contentContainerStyle={styles.scrollContent}
        showsVerticalScrollIndicator={false}
      >
        {/* --- ACCOUNT INFO CARD --- */}
        <View style={styles.sectionCard}>
          <Text style={styles.sectionTitle}>Account</Text>
          <View style={styles.profileRow}>
            <View style={styles.avatar}>
              <Text style={styles.avatarText}>{displayName.charAt(0).toUpperCase()}</Text>
            </View>
            <View style={styles.profileTextContainer}>
              <Text style={styles.nameText} numberOfLines={1}>{displayName}</Text>
              <Text style={styles.emailText} numberOfLines={1}>{email}</Text>
            </View>
          </View>
        </View>

        {/* --- PREFERENCES / EDIT PROFILE CARD --- */}
        <View style={styles.sectionCard}>
          <Text style={styles.sectionTitle}>Preferences</Text>
          
          <TouchableOpacity 
            style={styles.actionRow} 
            onPress={() => router.push('/profile')}
          >
            <View style={styles.iconContainerBlue}>
              <Ionicons name="person-outline" size={20} color="#7c9ef8" />
            </View>
            <Text style={styles.actionText}>Edit Profile</Text>
            <View style={styles.chevronContainer}>
              <Ionicons name="chevron-forward" size={20} color="rgba(255,255,255,0.2)" />
            </View>
          </TouchableOpacity>
        </View>

        {/* --- ACTIONS CARD --- */}
        <View style={styles.sectionCard}>
          <Text style={styles.sectionTitle}>Actions</Text>
          
          <TouchableOpacity style={styles.actionRow} onPress={handleSignOut}>
            <View style={styles.iconContainerRed}>
              <Ionicons name="log-out-outline" size={20} color="#FF3B30" />
            </View>
            <Text style={[styles.actionText, { color: '#FF3B30' }]}>Sign Out</Text>
          </TouchableOpacity>
        </View>

      </ScrollView>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  headerContainer: { paddingHorizontal: 25, paddingTop: 20, paddingBottom: 10 },
  headerTitle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 36, color: '#ffffff' },
  scrollContent: { paddingHorizontal: 20, paddingTop: 10, paddingBottom: 40 },
  
  // Reusable Card Style
  sectionCard: {
    backgroundColor: '#12132a',
    borderRadius: 24,
    padding: 20,
    marginBottom: 20,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.07)',
  },
  sectionTitle: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 13,
    color: 'rgba(255,255,255,0.38)',
    textTransform: 'uppercase',
    letterSpacing: 1.5,
    marginBottom: 16,
  },

  // Profile Header Row
  profileRow: { flexDirection: 'row', alignItems: 'center' },
  avatar: {
    width: 56,
    height: 56,
    borderRadius: 28,
    backgroundColor: 'rgba(124,158,248,0.15)',
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.3)',
    justifyContent: 'center',
    alignItems: 'center',
    marginRight: 16,
  },
  avatarText: { fontFamily: 'Outfit_600SemiBold', fontSize: 24, color: '#7c9ef8' },
  profileTextContainer: { flex: 1 },
  nameText: { fontFamily: 'Outfit_600SemiBold', fontSize: 20, color: '#ffffff', marginBottom: 2 },
  emailText: { fontFamily: 'Outfit_300Light', fontSize: 14, color: 'rgba(255,255,255,0.65)' },

  // Action Rows (Buttons inside cards)
  actionRow: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingVertical: 8,
  },
  iconContainerBlue: {
    width: 36,
    height: 36,
    borderRadius: 10,
    backgroundColor: 'rgba(124,158,248,0.1)',
    justifyContent: 'center',
    alignItems: 'center',
    marginRight: 12,
  },
  iconContainerRed: {
    width: 36,
    height: 36,
    borderRadius: 10,
    backgroundColor: 'rgba(255,59,48,0.1)',
    justifyContent: 'center',
    alignItems: 'center',
    marginRight: 12,
  },
  actionText: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff', flex: 1 },
  chevronContainer: { justifyContent: 'center', alignItems: 'center' },
});