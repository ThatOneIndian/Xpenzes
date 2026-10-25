import { useEffect, useState } from 'react';
import { View, Text, StyleSheet, TextInput, TouchableOpacity, ActivityIndicator, Alert, ScrollView, Keyboard, TouchableWithoutFeedback } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { Stack, useRouter } from 'expo-router';
import { Ionicons } from '@expo/vector-icons';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import { usePrefsStore } from '../../utils/prefsStore';
import { hasPasswordLogin } from '../../utils/account';
import { fetchMyDebts } from '../../utils/balancesApi';
import { summarizeForUser } from '../../utils/balances';
import { formatMoney } from '../../utils/currency';
import Starfield from '../../components/Starfield';

export default function DeleteAccountScreen() {
  const { session, signOut } = useAuthStore();
  const { homeCurrency, toHome } = usePrefsStore();
  const router = useRouter();
  const email = session?.user?.email || '';
  // Google-only accounts have no password, so they confirm by typing their email
  const hasPassword = hasPasswordLogin(session?.user);

  const [confirmation, setConfirmation] = useState('');
  const [isDeleting, setIsDeleting] = useState(false);
  // Open balances in the home currency
  const [balances, setBalances] = useState<{ owed: number; owe: number } | null>(null);

  useEffect(() => {
    if (!session?.user) return;
    const userId = session.user.id;
    fetchMyDebts(userId)
      .then((debts) => {
        const { owed, owe } = summarizeForUser(debts, userId, toHome);
        setBalances({ owed, owe });
      })
      .catch(() => setBalances({ owed: 0, owe: 0 }));
  }, [session?.user?.id]);

  const hasOpenBalance = !!balances && (balances.owed > 0.005 || balances.owe > 0.005);

  const runDelete = async () => {
    setIsDeleting(true);
    try {
      const { data, error } = await supabase.rpc('delete_my_account', { p_confirmation: confirmation });
      if (error) throw error;

      if (data === 'wrong_confirmation') {
        Alert.alert(
          hasPassword ? "Incorrect Password" : "Email Doesn't Match",
          hasPassword ? "That password is incorrect." : "Type the email address on your account exactly."
        );
        return;
      }
      if (data === 'too_many_attempts') {
        Alert.alert("Too Many Attempts", "Please wait 15 minutes and try again.");
        return;
      }
      if (data !== 'deleted') throw new Error('Unexpected response from the server.');

      // The account and its sessions are gone on the server; clear this device
      await signOut();
      router.replace('/(auth)/sign-in');
      Alert.alert("Account Deleted", "Your account has been deleted. Sorry to see you go!");
    } catch (err: any) {
      Alert.alert("Couldn't Delete Account", err?.message || "Something went wrong. Please try again.");
    } finally {
      setIsDeleting(false);
    }
  };

  const handleDelete = () => {
    if (!confirmation.trim()) {
      Alert.alert("Confirmation Needed", hasPassword ? "Enter your password to continue." : "Type your email to continue.");
      return;
    }
    Keyboard.dismiss();
    Alert.alert(
      "Delete Account?",
      "This permanently deletes your account. It can't be undone.",
      [
        { text: "Cancel", style: "cancel" },
        { text: "Delete", style: "destructive", onPress: runDelete },
      ]
    );
  };

  return (
    <TouchableWithoutFeedback onPress={Keyboard.dismiss} accessible={false}>
      <SafeAreaView style={styles.container} edges={['left', 'right', 'bottom']}>
        <Starfield />
        <Stack.Screen options={{ title: "Delete Account", headerStyle: { backgroundColor: '#0b0c1a' }, headerTintColor: '#fff', headerTitleStyle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 24 } }} />

        <ScrollView contentContainerStyle={styles.scrollContent} keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
          <View style={styles.formCard}>
            <View style={styles.warningIcon}>
              <Ionicons name="warning-outline" size={32} color="#FF3B30" />
            </View>
            <Text style={styles.title}>This can't be undone</Text>

            {balances === null ? (
              <ActivityIndicator color="#7c9ef8" style={{ marginVertical: 12 }} />
            ) : hasOpenBalance ? (
              <View style={styles.balanceWarning}>
                <Text style={styles.balanceWarningTitle}>You still have open balances</Text>
                {balances.owed > 0.005 && (
                  <Text style={styles.balanceLine}>Others owe you {formatMoney(balances.owed, homeCurrency)}</Text>
                )}
                {balances.owe > 0.005 && (
                  <Text style={styles.balanceLine}>You owe {formatMoney(balances.owe, homeCurrency)}</Text>
                )}
                <Text style={styles.balanceHint}>Settle up first. After deleting, you won't be able to.</Text>
              </View>
            ) : null}

            <Text style={styles.sectionHeading}>What happens</Text>
            <Text style={styles.bullet}>• You're signed out and can't sign back in to this account.</Text>
            <Text style={styles.bullet}>• Your name, username, friends, notifications and repeating expenses are removed.</Text>
            <Text style={styles.bullet}>• Expenses you shared stay in your groups as "Deleted user", so everyone else's balances stay correct.</Text>
            <Text style={styles.bullet}>• Groups where you're the only member are deleted. Groups you own are handed to another member.</Text>

            <Text style={styles.label}>{hasPassword ? 'Enter your password to confirm' : `Type ${email} to confirm`}</Text>
            <TextInput
              style={styles.input}
              value={confirmation}
              onChangeText={setConfirmation}
              secureTextEntry={hasPassword}
              autoCapitalize="none"
              autoCorrect={false}
              keyboardType={hasPassword ? 'default' : 'email-address'}
              textContentType={hasPassword ? 'password' : 'emailAddress'}
              placeholder={hasPassword ? '••••••••' : email}
              placeholderTextColor="rgba(255,255,255,0.2)"
            />

            <TouchableOpacity style={[styles.deleteBtn, isDeleting && { opacity: 0.6 }]} onPress={handleDelete} disabled={isDeleting}>
              {isDeleting ? <ActivityIndicator color="#ffffff" /> : <Text style={styles.deleteBtnText}>Delete My Account</Text>}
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
  formCard: { backgroundColor: '#12132a', borderRadius: 24, padding: 24, borderWidth: 1, borderColor: 'rgba(255,59,48,0.25)' },
  warningIcon: { alignSelf: 'center', width: 64, height: 64, borderRadius: 32, backgroundColor: 'rgba(255,59,48,0.12)', justifyContent: 'center', alignItems: 'center', marginBottom: 12 },
  title: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 28, color: '#ffffff', textAlign: 'center', marginBottom: 12 },
  balanceWarning: { backgroundColor: 'rgba(255,159,10,0.1)', borderWidth: 1, borderColor: 'rgba(255,159,10,0.3)', borderRadius: 14, padding: 14, marginBottom: 8 },
  balanceWarningTitle: { fontFamily: 'Outfit_600SemiBold', fontSize: 15, color: '#FF9F0A', marginBottom: 6 },
  balanceLine: { fontFamily: 'Outfit_500Medium', fontSize: 14, color: '#ffffff', marginTop: 2 },
  balanceHint: { fontFamily: 'Outfit_400Regular', fontSize: 13, color: 'rgba(255,255,255,0.6)', marginTop: 8 },
  sectionHeading: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,255,255,0.38)', textTransform: 'uppercase', letterSpacing: 1.2, marginTop: 12, marginBottom: 8 },
  bullet: { fontFamily: 'Outfit_400Regular', fontSize: 14, color: 'rgba(255,255,255,0.75)', lineHeight: 21, marginBottom: 6 },
  label: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,255,255,0.38)', textTransform: 'uppercase', letterSpacing: 1.2, marginBottom: 8, marginTop: 20 },
  input: { fontFamily: 'Outfit_400Regular', backgroundColor: 'rgba(255,255,255,0.04)', color: '#ffffff', borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)', borderRadius: 14, padding: 14, fontSize: 16 },
  deleteBtn: { backgroundColor: '#FF3B30', borderRadius: 14, paddingVertical: 16, alignItems: 'center', marginTop: 28 },
  deleteBtnText: { fontFamily: 'Outfit_600SemiBold', color: '#ffffff', fontSize: 16 },
});
