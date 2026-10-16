import { useState, useEffect } from 'react'; // <-- SWITCH TO useEffect HERE
import { View, Text, StyleSheet, TextInput, TouchableOpacity, ActivityIndicator, Alert, ScrollView, Keyboard, TouchableWithoutFeedback } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import { Stack, useRouter } from 'expo-router'; // Added useRouter to navigate back smoothly
import Starfield from '../../components/Starfield';

export default function ProfileScreen() {
  const { session } = useAuthStore();
  const router = useRouter();

  const [fullName, setFullName] = useState(session?.user?.user_metadata?.full_name || '');
  const [username, setUsername] = useState('');
  const [email, setEmail] = useState(session?.user?.email || '');
  const [password, setPassword] = useState('');
  const [isUpdating, setIsUpdating] = useState(false);

  // FIXED: Changed from useState to a proper useEffect profile data hook
  useEffect(() => {
    async function loadProfile() {
      if (!session?.user) return;
      const { data, error } = await supabase
        .from('profiles')
        .select('username, full_name')
        .eq('id', session.user.id)
        .single();
        
      if (data && !error) {
        if (data.username) setUsername(data.username);
        if (data.full_name) setFullName(data.full_name);
      }
    }
    loadProfile();
  }, [session]);

  const handleSaveProfile = async () => {
    if (!fullName.trim() || !username.trim() || !email.trim()) {
      Alert.alert("Missing Fields", "Name, Username, and Email are required properties.");
      return;
    }

    if (!session?.user) return;

    setIsUpdating(true);
    try {
      const cleanUsername = username.trim().toLowerCase();

      // Check if username is taken by someone else
      const { data: existingUser } = await supabase
        .from('profiles')
        .select('id')
        .eq('username', cleanUsername)
        .neq('id', session.user.id)
        .maybeSingle();

      if (existingUser) {
        Alert.alert("Username Taken", "This username is already taken by another user.");
        setIsUpdating(false);
        return;
      }

      // 1. Update the Public Profile Table row 
      const { error: profileError } = await supabase
        .from('profiles')
        .update({
          full_name: fullName.trim(),
          username: cleanUsername
        })
        .eq('id', session.user.id);

      if (profileError) throw profileError;

      // 2. Build our Authentication instance update manifest payload
      const updateData: any = {
        options: { data: { full_name: fullName.trim() } }
      };

      // Only include email if user actually changed it
      const currentEmail = (session.user.email || '').trim().toLowerCase();
      const newEmail = email.trim().toLowerCase();
      if (newEmail !== currentEmail) {
        updateData.email = newEmail;
      }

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

      // 3. FIXED: Force Supabase to completely rebuild the local session metadata context cache
      await supabase.auth.refreshSession();

      Alert.alert("Success", "Account details updated successfully.", [
        {
          text: "OK",
          onPress: () => router.back() // Returns them to settings with updated state displaying instantly
        }
      ]);
      setPassword(''); 
    } catch (err: any) {
      console.error(err);
      Alert.alert("Update Error", err.message || "An unexpected error occurred saving configurations.");
    } finally {
      setIsUpdating(false);
    }
  };

  return (
    <TouchableWithoutFeedback onPress={Keyboard.dismiss} accessible={false}>
      <SafeAreaView style={styles.container}>
        <Starfield />
        <Stack.Screen options={{ title: "Edit Profile", headerStyle: { backgroundColor: '#0b0c1a' }, headerTintColor: '#fff', headerTitleStyle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 24 } }} />

        <ScrollView contentContainerStyle={styles.scrollContent} keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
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
    </TouchableWithoutFeedback>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  scrollContent: { padding: 20 },
  formCard: { backgroundColor: '#12132a', borderRadius: 24, padding: 24, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' },
  label: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,255,255,0.38)', textTransform: 'uppercase', letterSpacing: 1.2, marginBottom: 8, marginTop: 16 },
  input: { fontFamily: 'Outfit_400Regular', backgroundColor: 'rgba(255,255,255,0.04)', color: '#ffffff', borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)', borderRadius: 14, padding: 14, fontSize: 16 },
  saveBtn: { backgroundColor: '#7c9ef8', borderRadius: 14, paddingVertical: 16, alignItems: 'center', marginTop: 32, shadowColor: '#7c9ef8', shadowOffset: { width: 0, height: 4 }, shadowOpacity: 0.2, shadowRadius: 6, elevation: 4 },
  saveBtnText: { fontFamily: 'Outfit_600SemiBold', color: '#0b0c1a', fontSize: 16 },
});