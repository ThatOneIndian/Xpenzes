import { useState } from 'react';
import { View, Text, StyleSheet, TextInput, TouchableOpacity, ActivityIndicator, Alert, ScrollView, Keyboard, TouchableWithoutFeedback } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { Stack, useRouter } from 'expo-router';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import { hasPasswordLogin } from '../../utils/account';
import Starfield from '../../components/Starfield';

const MIN_LENGTH = 8;

export default function ChangePasswordScreen() {
  const { session } = useAuthStore();
  const router = useRouter();
  const email = session?.user?.email || '';
  // Google-only accounts have no password yet, so they set one instead of changing it
  const hasPassword = hasPasswordLogin(session?.user);

  const [currentPassword, setCurrentPassword] = useState('');
  const [newPassword, setNewPassword] = useState('');
  const [confirmPassword, setConfirmPassword] = useState('');
  const [isSaving, setIsSaving] = useState(false);

  const handleSave = async () => {
    if (hasPassword && !currentPassword) {
      Alert.alert("Missing Password", "Enter your current password.");
      return;
    }
    if (newPassword.length < MIN_LENGTH) {
      Alert.alert("Too Short", `Your new password needs at least ${MIN_LENGTH} characters.`);
      return;
    }
    if (newPassword !== confirmPassword) {
      Alert.alert("Passwords Don't Match", "The new password and confirmation must be the same.");
      return;
    }
    if (hasPassword && newPassword === currentPassword) {
      Alert.alert("Same Password", "Choose a password that's different from your current one.");
      return;
    }

    setIsSaving(true);
    try {
      if (hasPassword) {
        // Check the current password by signing in with it (Supabase rate-limits wrong guesses)
        const { error: verifyError } = await supabase.auth.signInWithPassword({ email, password: currentPassword });
        if (verifyError) {
          Alert.alert("Incorrect Password", "Your current password is incorrect.");
          return;
        }
      }

      const { error } = await supabase.auth.updateUser({ password: newPassword });
      if (error) throw error;

      setCurrentPassword('');
      setNewPassword('');
      setConfirmPassword('');
      Alert.alert(
        hasPassword ? "Password Changed" : "Password Set",
        hasPassword ? "Your password has been updated." : `You can now also sign in with ${email} and this password.`,
        [{ text: "OK", onPress: () => router.back() }]
      );
    } catch (err: any) {
      const message = String(err?.message || '');
      Alert.alert(
        "Couldn't Update Password",
        /reauthenticat/i.test(message)
          ? "For security, please sign out and sign back in, then try again."
          : message || "Something went wrong. Please try again."
      );
    } finally {
      setIsSaving(false);
    }
  };

  return (
    <TouchableWithoutFeedback onPress={Keyboard.dismiss} accessible={false}>
      <SafeAreaView style={styles.container} edges={['left', 'right', 'bottom']}>
        <Starfield />
        <Stack.Screen options={{ title: hasPassword ? "Change Password" : "Set Password", headerStyle: { backgroundColor: '#0b0c1a' }, headerTintColor: '#fff', headerTitleStyle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 24 } }} />

        <ScrollView contentContainerStyle={styles.scrollContent} keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
          <View style={styles.formCard}>
            {!hasPassword && (
              <Text style={styles.hint}>
                You signed up with Google, so your account doesn't have a password yet. Set one to also sign in with your email.
              </Text>
            )}

            {hasPassword && (
              <>
                <Text style={styles.label}>Current Password</Text>
                <TextInput
                  style={styles.input}
                  value={currentPassword}
                  onChangeText={setCurrentPassword}
                  secureTextEntry
                  autoCapitalize="none"
                  autoComplete="current-password"
                  textContentType="password"
                  placeholder="••••••••"
                  placeholderTextColor="rgba(255,255,255,0.2)"
                />
              </>
            )}

            <Text style={styles.label}>New Password</Text>
            <TextInput
              style={styles.input}
              value={newPassword}
              onChangeText={setNewPassword}
              secureTextEntry
              autoCapitalize="none"
              autoComplete="new-password"
              textContentType="newPassword"
              placeholder={`At least ${MIN_LENGTH} characters`}
              placeholderTextColor="rgba(255,255,255,0.2)"
            />

            <Text style={styles.label}>Confirm New Password</Text>
            <TextInput
              style={styles.input}
              value={confirmPassword}
              onChangeText={setConfirmPassword}
              secureTextEntry
              autoCapitalize="none"
              autoComplete="new-password"
              textContentType="newPassword"
              placeholder="Type it again"
              placeholderTextColor="rgba(255,255,255,0.2)"
              onSubmitEditing={handleSave}
            />

            <TouchableOpacity style={[styles.saveBtn, isSaving && { opacity: 0.6 }]} onPress={handleSave} disabled={isSaving}>
              {isSaving ? <ActivityIndicator color="#0b0c1a" /> : <Text style={styles.saveBtnText}>{hasPassword ? 'Change Password' : 'Set Password'}</Text>}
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
  hint: { fontFamily: 'Outfit_400Regular', fontSize: 14, color: 'rgba(255,255,255,0.65)', lineHeight: 21 },
  label: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,255,255,0.38)', textTransform: 'uppercase', letterSpacing: 1.2, marginBottom: 8, marginTop: 16 },
  input: { fontFamily: 'Outfit_400Regular', backgroundColor: 'rgba(255,255,255,0.04)', color: '#ffffff', borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)', borderRadius: 14, padding: 14, fontSize: 16 },
  saveBtn: { backgroundColor: '#7c9ef8', borderRadius: 14, paddingVertical: 16, alignItems: 'center', marginTop: 32 },
  saveBtnText: { fontFamily: 'Outfit_600SemiBold', color: '#0b0c1a', fontSize: 16 },
});
