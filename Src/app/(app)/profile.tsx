import { useState } from 'react';
import { View, Text, StyleSheet, TextInput, TouchableOpacity, ActivityIndicator, Alert, ScrollView } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import { Stack } from 'expo-router';
import Starfield from '../../components/Starfield';

export default function ProfileScreen() {
  const { session } = useAuthStore();

  const [fullName, setFullName] = useState(session?.user?.user_metadata?.full_name || '');
  const [username, setUsername] = useState('');
  const [email, setEmail] = useState(session?.user?.email || '');
  const [password, setPassword] = useState('');
  const [isUpdating, setIsUpdating] = useState(false);

  // Initialize username directly from profile table
  useState(() => {
    async function loadProfile() {
      if (!session?.user) return;
      const { data } = await supabase.from('profiles').select('username, full_name').eq('id', session.user.id).single();
      if (data) {
        setUsername(data.username || '');
        if (!fullName) setFullName(data.full_name || '');
      }
    }
    loadProfile();
  });

  const handleSaveProfile = async () => {
    if (!fullName.trim() || !username.trim() || !email.trim()) {
      Alert.alert("Missing Fields", "Name, Username, and Email are required properties.");
      return;
    }

    setIsUpdating(true);
    try {
      // 1. Update Public Metadata Profile Schema
      const { error: profileError } = await supabase
        .from('profiles')
        .update({
          full_name: fullName.trim(),
          username: username.trim().toLowerCase()
        })
        .eq('id', session?.user?.id);

      if (profileError) throw profileError;

      // 2. Sync to Core App Authenticator Layer
      const updateData: any = {
        email: email.trim(),
        options: { data: { full_name: fullName.trim() } }
      };

      if (password.trim().length > 0) {
        if (password.length < 6) {
          Alert.alert("Weak Password", "Passwords must contain at least 6 characters.");
          setIsUpdating(false);
          return;
        }
        updateData.password = password.trim();
      }

      const { error: authError } = await supabase.auth.updateUser(updateData);
      if (authError) throw authError;

      Alert.alert("Success", "Account details updated successfully.");
      setPassword(''); // clear password context securely
    } catch (err: any) {
      console.error(err);
      Alert.alert("Update Error", err.message || "An unexpected error occurred saving configurations.");
    } finally {
      setIsUpdating(false);
    }
  };

  return (
    <SafeAreaView style={styles.container}>
      <Starfield />
      <Stack.Screen options={{ title: "Edit Profile", headerStyle: { backgroundColor: '#0b0c1a' }, headerTintColor: '#fff', headerTitleStyle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 24 } }} />

      <ScrollView contentContainerStyle={styles.scrollContent} keyboardShouldPersistTaps="handled">
        <View style={styles.formCard}>
          <Text style={styles.label}>Full Name</Text>
          <TextInput style={styles.input} value={fullName} onChangeText={setFullName} placeholder="Enter your full name" placeholderTextColor="rgba(255,255,255,0.2)" />

          <Text style={styles.label}>Username</Text>
          <TextInput style={styles.input} value={username} onChangeText={setUsername} autoCapitalize="none" autoCorrect={false} placeholder="username" placeholderTextColor="rgba(255,255,255,0.2)" />

          <Text style={styles.label}>Email Address</Text>
          <TextInput style={styles.input} value={email} onChangeText={setEmail} keyboardType="email-address" autoCapitalize="none" autoCorrect={false} />

          <Text style={styles.label}>New Password (Leave blank to keep current)</Text>
          <TextInput style={styles.input} value={password} onChangeText={setPassword} secureTextEntry={true} autoCapitalize="none" placeholder="••••••••" placeholderTextColor="rgba(255,255,255,0.2)" />

          <TouchableOpacity style={styles.saveBtn} onPress={handleSaveProfile} disabled={isUpdating}>
            {isUpdating ? <ActivityIndicator color="#0b0c1a" /> : <Text style={styles.saveBtnText}>Save Account Changes</Text>}
          </TouchableOpacity>
        </View>
      </ScrollView>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  scrollContent: { padding: 20 },
  formCard: {
    backgroundColor: '#12132a',
    borderRadius: 24,
    padding: 24,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.07)',
  },
  label: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 13,
    color: 'rgba(255,255,255,0.38)',
    textTransform: 'uppercase',
    letterSpacing: 1.2,
    marginBottom: 8,
    marginTop: 16,
  },
  input: {
    fontFamily: 'Outfit_400Regular',
    backgroundColor: 'rgba(255,255,255,0.04)',
    color: '#ffffff',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    borderRadius: 14,
    padding: 14,
    fontSize: 16,
  },
  saveBtn: {
    backgroundColor: '#7c9ef8',
    borderRadius: 14,
    paddingVertical: 16,
    alignItems: 'center',
    marginTop: 32,
    shadowColor: '#7c9ef8',
    shadowOffset: { width: 0, height: 4 },
    shadowOpacity: 0.2,
    shadowRadius: 6,
    elevation: 4,
  },
  saveBtnText: { fontFamily: 'Outfit_600SemiBold', color: '#0b0c1a', fontSize: 16 },
});