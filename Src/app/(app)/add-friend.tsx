import { useState, useEffect } from 'react';
import { View, Text, StyleSheet, TextInput, TouchableOpacity, FlatList, ActivityIndicator, Alert } from 'react-native';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import Ionicons from '@expo/vector-icons/Ionicons';
import { useRouter } from 'expo-router';
import { SafeAreaView } from 'react-native-safe-area-context';

type Profile = {
  id: string;
  username: string;
  full_name: string;
};

export default function AddFriend() {
  const router = useRouter();
  const { session } = useAuthStore();
  
  const [searchQuery, setSearchQuery] = useState('');
  const [searchResults, setSearchResults] = useState<Profile[]>([]);
  const [isSearching, setIsSearching] = useState(false);

  // --- THE NEW AUTO-SEARCH ENGINE ---
  useEffect(() => {
    const fetchUsers = async () => {
      // Don't search if they haven't typed at least 2 characters
      if (searchQuery.trim().length < 2) {
         setSearchResults([]);
         return;
      }

      setIsSearching(true);
      
      const { data, error } = await supabase
        .from('profiles')
        .select('id, username, full_name')
        .ilike('username', `%${searchQuery.trim()}%`) 
        .neq('id', session?.user?.id) 
        .limit(5); // Only grab the top 5 closest matches

      if (error) {
        console.error("Search error:", error);
      } else {
        setSearchResults(data || []);
      }
      
      setIsSearching(false);
    };

    // DEBOUNCE: Wait 300ms after the user stops typing to run the search
    const delayDebounceFn = setTimeout(() => {
      fetchUsers();
    }, 300);

    return () => clearTimeout(delayDebounceFn);
  }, [searchQuery]); // This runs every time searchQuery changes

  const handleAddFriend = async (friendId: string, friendName: string) => {
    if (!session?.user) return;

    const { error } = await supabase
      .from('friends')
      .insert([
        { user_id: session.user.id, friend_id: friendId }
      ]);

    if (error) {
        if (error.code === '23505') {
            Alert.alert("Notice", `${friendName} is already in your friends list!`);
        } else {
            Alert.alert("Error", "Could not add friend.");
        }
    } else {
      Alert.alert("Success!", `Friend request sent to ${friendName}!`);
      router.back();
    }
  };

  const renderSearchResult = ({ item }: { item: Profile }) => (
    <View style={styles.resultCard}>
      <View>
        <Text style={styles.resultName}>{item.full_name}</Text>
        <Text style={styles.resultUsername}>@{item.username}</Text>
      </View>
      
      <TouchableOpacity 
        style={styles.addButton}
        onPress={() => handleAddFriend(item.id, item.full_name)}
      >
        <Ionicons name="person-add" size={18} color="#fff" />
        <Text style={styles.addButtonText}>Add</Text>
      </TouchableOpacity>
    </View>
  );

  return (
    <SafeAreaView style={styles.container}>
      
      <View style={styles.searchContainer}>
        <Ionicons name="search" size={20} color="#888" style={styles.searchIcon} />
        <TextInput 
          style={styles.searchInput}
          placeholder="Start typing a username..."
          value={searchQuery}
          onChangeText={setSearchQuery}
          autoCapitalize="none"
          autoFocus={true} // Automatically pops the keyboard open!
        />
      </View>

      {/* The "Dropdown" Area */}
      {isSearching ? (
        <ActivityIndicator size="large" color="#007AFF" style={{ marginTop: 40 }} />
      ) : (
        <FlatList
          data={searchResults}
          renderItem={renderSearchResult}
          keyExtractor={(item) => item.id}
          ListEmptyComponent={
            searchQuery.length >= 2 ? <Text style={styles.emptyText}>No users found.</Text> : null
          }
          contentContainerStyle={{ padding: 20 }}
        />
      )}
      
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#f4f4f4' },
  searchContainer: { flexDirection: 'row', alignItems: 'center', padding: 15, backgroundColor: '#fff', borderBottomWidth: 1, borderBottomColor: '#eee' },
  searchIcon: { marginRight: 10 },
  searchInput: { flex: 1, fontSize: 16, color: '#333' },
  resultCard: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', backgroundColor: '#fff', padding: 15, borderRadius: 12, marginBottom: 10, shadowColor: '#000', shadowOffset: { width: 0, height: 1 }, shadowOpacity: 0.1, shadowRadius: 2, elevation: 2 },
  resultName: { fontSize: 16, fontWeight: 'bold', color: '#333' },
  resultUsername: { fontSize: 14, color: '#888', marginTop: 2 },
  addButton: { flexDirection: 'row', backgroundColor: '#007AFF', paddingVertical: 8, paddingHorizontal: 15, borderRadius: 20, alignItems: 'center' },
  addButtonText: { color: '#fff', fontWeight: 'bold', marginLeft: 5 },
  emptyText: { textAlign: 'center', color: '#888', marginTop: 40, fontSize: 16 }
});