import { useState, useCallback } from 'react';
import { View, Text, StyleSheet, TouchableOpacity, ScrollView, Modal, TextInput, Alert } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useAuthStore } from '../../../utils/authStore';
import { useRouter, useFocusEffect } from 'expo-router';
import { Ionicons } from '@expo/vector-icons';
import { supabase } from '../../../utils/supabase';
import Starfield from '../../../components/Starfield';
import { getSavedGeminiKey, saveGeminiKey } from '../../../utils/receiptScanner';

export default function SettingsScreen() {
  const { session, signOut } = useAuthStore();
  const router = useRouter();
  const [profileName, setProfileName] = useState<string>('');
  const [hasApiKey, setHasApiKey] = useState(false);
  const [keyInput, setKeyInput] = useState('');
  const [isKeyModalVisible, setIsKeyModalVisible] = useState(false);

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

      getSavedGeminiKey().then((key) => {
        setHasApiKey(Boolean(key));
        if (key) setKeyInput(key);
      });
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

          <TouchableOpacity 
            style={[styles.actionRow, { marginTop: 14 }]} 
            onPress={() => setIsKeyModalVisible(true)}
          >
            <View style={styles.iconContainerPurple}>
              <Ionicons name="camera-outline" size={20} color="#a78bfa" />
            </View>
            <View style={{ flex: 1 }}>
              <Text style={styles.actionText}>Receipt Scanner AI</Text>
              <Text style={styles.actionSubtext}>
                {hasApiKey ? 'Gemini Vision Configured ✓' : 'Add free Gemini API Key'}
              </Text>
            </View>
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

      {/* Gemini API Key Modal */}
      <Modal visible={isKeyModalVisible} transparent animationType="fade" onRequestClose={() => setIsKeyModalVisible(false)}>
        <View style={styles.modalBackdrop}>
          <View style={styles.keyModalCard}>
            <View style={styles.keyIconWrapper}>
              <Ionicons name="camera" size={28} color="#a78bfa" />
            </View>
            <Text style={styles.keyModalTitle}>Receipt Scanner AI Key</Text>
            <Text style={styles.keyModalDesc}>
              Enter your Google Gemini API key to enable instant receipt scanning. Get a free key at <Text style={{ color: '#7c9ef8' }}>aistudio.google.com</Text>.
            </Text>

            <TextInput
              style={styles.keyInput}
              value={keyInput}
              onChangeText={setKeyInput}
              placeholder="Paste your AIzaSy... key here"
              placeholderTextColor="rgba(255,255,255,0.3)"
              autoCapitalize="none"
              autoCorrect={false}
              secureTextEntry
            />

            <View style={styles.keyModalActions}>
              <TouchableOpacity style={styles.keyCancelBtn} onPress={() => setIsKeyModalVisible(false)}>
                <Text style={styles.keyCancelText}>Cancel</Text>
              </TouchableOpacity>
              <TouchableOpacity
                style={styles.keySaveBtn}
                onPress={async () => {
                  if (!keyInput.trim()) {
                    Alert.alert('Notice', 'API key cleared.');
                    await saveGeminiKey('');
                    setHasApiKey(false);
                    setIsKeyModalVisible(false);
                    return;
                  }
                  await saveGeminiKey(keyInput.trim());
                  setHasApiKey(true);
                  setIsKeyModalVisible(false);
                  Alert.alert('Success', 'Gemini API key saved successfully.');
                }}
              >
                <Text style={styles.keySaveText}>Save Key</Text>
              </TouchableOpacity>
            </View>
          </View>
        </View>
      </Modal>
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
  iconContainerPurple: {
    width: 36,
    height: 36,
    borderRadius: 10,
    backgroundColor: 'rgba(167,139,250,0.12)',
    justifyContent: 'center',
    alignItems: 'center',
    marginRight: 12,
  },
  actionText: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
  actionSubtext: { fontFamily: 'Outfit_300Light', fontSize: 12, color: 'rgba(255,255,255,0.45)', marginTop: 2 },
  chevronContainer: { flex: 1, alignItems: 'flex-end' },

  // Key Modal
  modalBackdrop: {
    flex: 1,
    backgroundColor: 'rgba(0,0,0,0.75)',
    justifyContent: 'center',
    alignItems: 'center',
    padding: 20,
  },
  keyModalCard: {
    width: '100%',
    backgroundColor: '#12132a',
    borderRadius: 24,
    padding: 24,
    alignItems: 'center',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.1)',
  },
  keyIconWrapper: {
    width: 60,
    height: 60,
    borderRadius: 30,
    backgroundColor: 'rgba(167,139,250,0.15)',
    justifyContent: 'center',
    alignItems: 'center',
    marginBottom: 16,
  },
  keyModalTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 20,
    color: '#ffffff',
    marginBottom: 8,
  },
  keyModalDesc: {
    fontFamily: 'Outfit_300Light',
    fontSize: 13,
    color: 'rgba(255,255,255,0.65)',
    textAlign: 'center',
    lineHeight: 20,
    marginBottom: 20,
  },
  keyInput: {
    width: '100%',
    backgroundColor: 'rgba(255,255,255,0.05)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.1)',
    borderRadius: 12,
    padding: 14,
    fontFamily: 'Outfit_400Regular',
    fontSize: 14,
    color: '#ffffff',
    marginBottom: 20,
  },
  keyModalActions: {
    flexDirection: 'row',
    gap: 12,
    width: '100%',
  },
  keyCancelBtn: {
    flex: 1,
    paddingVertical: 14,
    borderRadius: 12,
    backgroundColor: 'rgba(255,255,255,0.06)',
    alignItems: 'center',
  },
  keyCancelText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 15,
    color: '#ffffff',
  },
  keySaveBtn: {
    flex: 1,
    paddingVertical: 14,
    borderRadius: 12,
    backgroundColor: '#7c9ef8',
    alignItems: 'center',
  },
  keySaveText: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#0b0c1a',
  },
});