import { useState } from 'react';
import { View, Text, StyleSheet, TextInput, TouchableOpacity, FlatList, ActivityIndicator, Alert } from 'react-native';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import { Ionicons } from '@expo/vector-icons';
import { useRouter } from 'expo-router';
import { SafeAreaView } from 'react-native-safe-area-context';

// Define what a profile looks like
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

  // 1. Function to search for users in the database
  const handleSearch = async () => {
    if (!searchQuery.trim()) return;
    setIsSearching(true);

    // Search the profiles table for usernames that match what we typed
    // Note: We use .neq to make sure you don't search for yourself!
    const { data, error } = await supabase
      .from('profiles')
      .select('id, username, full_name')
      .ilike('username', `%${searchQuery.trim()}%`) // % acts as a wildcard
      .neq('id', session?.user?.id) 
      .limit(10);

    if (error) {
      console.error("Search error:", error);
      Alert.alert("Error", "Could not search for users.");
    } else {
      setSearchResults(data || []);
    }
    
    setIsSearching(false);
  };

  // 2. Function to add the selected user as a friend
  const handleAddFriend = async (friendId: string, friendName: string) => {
    if (!session?.user) return;

    const { error } = await supabase
      .from('friends')
      .insert([
        { 
          user_id: session.user.id, 
          friend_id: friendId 
        }
      ]);

    if (error) {
        // Error 23505 means we hit that UNIQUE constraint we added in SQL
        if (error.code === '23505') {
            Alert.alert("Notice", `${friendName} is already in your friends list!`);
        } else {
            console.error("Add friend error:", error);
            Alert.alert("Error", "Could not add friend.");
        }
    } else {
      Alert.alert("Success!", `Friend request sent to ${friendName}!`);
      router.back(); // Go back to the previous screen
    }
  };

  // 3. Render each search result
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
        <TextInput 
          style={styles.searchInput}
          placeholder="Search by username..."
          value={searchQuery}
          onChangeText={setSearchQuery}
          autoCapitalize="none"
          onSubmitEditing={handleSearch} // Triggers search when you hit 'Return' on keyboard
        />
        <TouchableOpacity style={styles.searchButton} onPress={handleSearch}>
          <Ionicons name="search" size={20} color="#fff" />
        </TouchableOpacity>
      </View>

      {isSearching ? (
        <ActivityIndicator size="large" color="#007AFF" style={{ marginTop: 40 }} />
      ) : (
        <FlatList
          data={searchResults}
          renderItem={renderSearchResult}
          keyExtractor={(item) => item.id}
          ListEmptyComponent={
            searchQuery ? <Text style={styles.emptyText}>No users found.</Text> : null
          }
          contentContainerStyle={{ padding: 20 }}
        />
      )}
      
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#f4f4f4' },
  searchContainer: { flexDirection: 'row', padding: 20, backgroundColor: '#fff', borderBottomWidth: 1, borderBottomColor: '#eee' },
  searchInput: { flex: 1, backgroundColor: '#f0f0f0', padding: 12, borderRadius: 8, marginRight: 10, fontSize: 16 },
  searchButton: { backgroundColor: '#007AFF', padding: 12, borderRadius: 8, justifyContent: 'center', alignItems: 'center' },
  resultCard: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', backgroundColor: '#fff', padding: 15, borderRadius: 12, marginBottom: 10, shadowColor: '#000', shadowOffset: { width: 0, height: 1 }, shadowOpacity: 0.1, shadowRadius: 2, elevation: 2 },
  resultName: { fontSize: 16, fontWeight: 'bold', color: '#333' },
  resultUsername: { fontSize: 14, color: '#888', marginTop: 2 },
  addButton: { flexDirection: 'row', backgroundColor: '#007AFF', paddingVertical: 8, paddingHorizontal: 15, borderRadius: 20, alignItems: 'center' },
  addButtonText: { color: '#fff', fontWeight: 'bold', marginLeft: 5 },
  emptyText: { textAlign: 'center', color: '#888', marginTop: 40, fontSize: 16 }
});