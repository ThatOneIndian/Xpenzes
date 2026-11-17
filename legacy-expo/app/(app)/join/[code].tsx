import { useEffect, useState } from 'react';
import { View, Text, StyleSheet, ActivityIndicator, TouchableOpacity } from 'react-native';
import { useLocalSearchParams, useRouter } from 'expo-router';
import { SafeAreaView } from 'react-native-safe-area-context';
import { Ionicons } from '@expo/vector-icons';
import { supabase } from '../../../utils/supabase';
import Starfield from '../../../components/Starfield';

// Opened from an invite link: hoshizora-xpenzes://join/<code>
export default function JoinGroupScreen() {
  const router = useRouter();
  const { code } = useLocalSearchParams<{ code: string }>();
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!code) {
      setError('This invite link is missing its code.');
      return;
    }

    let cancelled = false;
    (async () => {
      const { data: groupId, error: joinError } = await supabase.rpc('join_group_by_invite', { p_code: code });
      if (cancelled) return;
      if (joinError || !groupId) {
        setError(joinError?.message || 'Could not join this group.');
        return;
      }
      router.replace({ pathname: '/group/[id]', params: { id: groupId as string } });
    })();

    return () => { cancelled = true; };
  }, [code]);

  return (
    <SafeAreaView style={styles.container}>
      <Starfield />
      <View style={styles.card}>
        {error ? (
          <>
            <Ionicons name="alert-circle-outline" size={48} color="#FF3B30" />
            <Text style={styles.title}>Couldn't join</Text>
            <Text style={styles.message}>{error}</Text>
            <TouchableOpacity style={styles.button} onPress={() => router.replace('/(app)/(tabs)/groups')}>
              <Text style={styles.buttonText}>Go to Groups</Text>
            </TouchableOpacity>
          </>
        ) : (
          <>
            <ActivityIndicator size="large" color="#7c9ef8" />
            <Text style={styles.message}>Joining group…</Text>
          </>
        )}
      </View>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a', justifyContent: 'center', padding: 24 },
  card: { backgroundColor: '#12132a', borderRadius: 24, padding: 28, alignItems: 'center', gap: 12, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' },
  title: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 28, color: '#ffffff' },
  message: { fontFamily: 'Outfit_400Regular', fontSize: 15, color: 'rgba(255,255,255,0.65)', textAlign: 'center', lineHeight: 22 },
  button: { marginTop: 8, backgroundColor: '#7c9ef8', paddingVertical: 14, paddingHorizontal: 28, borderRadius: 12 },
  buttonText: { fontFamily: 'Outfit_600SemiBold', color: '#0b0c1a', fontSize: 16 },
});
