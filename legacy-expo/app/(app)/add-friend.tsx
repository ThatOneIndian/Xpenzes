import { useState, useCallback } from 'react';
import { View, Text, StyleSheet, TextInput, FlatList, TouchableOpacity, ActivityIndicator, Alert } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useRouter, Stack } from 'expo-router'; 
import { Ionicons } from '@expo/vector-icons';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import Starfield from '../../components/Starfield';

export default function AddFriendScreen() {
  const router = useRouter();
  const { session } = useAuthStore();
  const [query, setQuery] = useState('');
  const [results, setResults] = useState<any[]>([]);
  const [isSearching, setIsSearching] = useState(false);

  const handleSearch = useCallback(async (text: string) => {
    setQuery(text);
    const cleanText = text.trim().replace(/^@/, '');
    if (cleanText.length < 2) { setResults([]); return; }
    
    setIsSearching(true);
    const { data } = await supabase
      .from('profiles')
      .select('id, full_name, username')
      .or(`username.ilike.%${cleanText}%,full_name.ilike.%${cleanText}%`)
      .neq('id', session?.user?.id)
      .limit(10);

    setResults(data || []);
    setIsSearching(false);
  }, [session]);

  const addFriend = async (friendId: string) => {
    if (!session?.user) return;

    // Check if a relationship already exists
    const { data: existing } = await supabase
      .from('friends')
      .select('id, status')
      .or(`and(user_id.eq.${session.user.id},friend_id.eq.${friendId}),and(user_id.eq.${friendId},friend_id.eq.${session.user.id})`);

    if (existing && existing.length > 0) {
      const isAccepted = existing.some(e => e.status === 'accepted');
      Alert.alert("Notice", isAccepted ? "You are already friends with this user." : "A friend request is already pending.");
      return;
    }

    const { error } = await supabase.from('friends').insert([{
        user_id: session.user.id,
        friend_id: friendId,
        status: 'pending'
    }]);
    if (error) Alert.alert("Error", error.message || "Could not send request.");
    else Alert.alert("Success", "Friend request sent!");
  };

  return (
    <SafeAreaView style={styles.container}>
      <Stack.Screen options={{ headerShown: false }} />
      <Starfield />
      
      <View style={styles.headerRow}>
        <TouchableOpacity onPress={() => router.back()} style={styles.backBtn}>
            <Ionicons name="arrow-back" size={24} color="#fff" />
        </TouchableOpacity>
        <Text style={styles.headerTitle}>Add Friend</Text>
        <View style={{ width: 44 }} /> 
      </View>

      <View style={styles.content}>
        <View style={styles.searchContainer}>
          <Ionicons name="search" size={20} color="rgba(255,255,255,0.38)" style={{ marginLeft: 12 }} />
          <TextInput 
            style={styles.searchInput}
            placeholder="Search by name or @username..."
            placeholderTextColor="rgba(255,255,255,0.38)"
            value={query}
            onChangeText={handleSearch}
            autoCapitalize="none"
          />
        </View>

        {isSearching ? (
          <ActivityIndicator color="#7c9ef8" style={{ marginTop: 20 }} />
        ) : (
          <FlatList 
            data={results}
            keyExtractor={(item) => item.id}
            keyboardShouldPersistTaps="always" // Ensures interactions process instantly without closing keyboard
            keyboardDismissMode="on-drag"      // Naturally closes keyboard when scrolling list items
            renderItem={({ item }) => (
              <View style={styles.userCard}>
                <View style={{flex: 1}}>
                  <Text style={styles.userName}>{item.full_name}</Text>
                  <Text style={styles.userHandle}>@{item.username}</Text>
                </View>
                <TouchableOpacity style={styles.addButton} onPress={() => addFriend(item.id)}>
                   <Text style={styles.addButtonText}>Add</Text>
                </TouchableOpacity>
              </View>
            )}
          />
        )}
      </View>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  headerRow: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', paddingHorizontal: 20, paddingTop: 10, paddingBottom: 20 },
  headerTitle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 28, color: '#fff' },
  backBtn: { width: 44, height: 44, justifyContent: 'center', alignItems: 'center' },
  content: { flex: 1, paddingHorizontal: 20 },
  searchContainer: { flexDirection: 'row', alignItems: 'center', backgroundColor: '#12132a', borderRadius: 14, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)', height: 50 },
  searchInput: { flex: 1, color: '#fff', paddingHorizontal: 12, fontSize: 16, fontFamily: 'Outfit_400Regular' },
  userCard: { flexDirection: 'row', alignItems: 'center', backgroundColor: '#12132a', padding: 16, borderRadius: 16, marginTop: 15, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' },
  userName: { fontFamily: 'Outfit_500Medium', color: '#fff', fontSize: 16 },
  userHandle: { fontFamily: 'Outfit_300Light', color: 'rgba(255,255,255,0.5)', fontSize: 13 },
  addButton: { paddingVertical: 8, paddingHorizontal: 16, borderRadius: 20, backgroundColor: 'rgba(124,158,248,0.15)' },
  addButtonText: { color: '#7c9ef8', fontFamily: 'Outfit_600SemiBold' }
});