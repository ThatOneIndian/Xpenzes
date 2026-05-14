import { useState, useEffect } from 'react';
import { View, Text, StyleSheet, TextInput, TouchableOpacity, FlatList, ActivityIndicator, Alert } from 'react-native';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import { Ionicons } from '@expo/vector-icons';
import { useRouter } from 'expo-router';
import { SafeAreaView } from 'react-native-safe-area-context';
import Starfield from '../../components/Starfield';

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
      <Starfield />
      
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
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  searchContainer: { 
    flexDirection: 'row', padding: 20, 
    backgroundColor: '#12132a', 
    borderBottomWidth: 1, borderBottomColor: 'rgba(255,255,255,0.07)' 
  },
  searchInput: { 
    flex: 1, fontFamily: 'Outfit_400Regular', 
    backgroundColor: 'rgba(255,255,255,0.05)', 
    color: '#ffffff', // Ensures typing is visible
    padding: 12, borderRadius: 12, marginRight: 10, fontSize: 16,
    borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)'
  },
  searchButton: { backgroundColor: '#7c9ef8', padding: 12, borderRadius: 12, justifyContent: 'center', alignItems: 'center' },
  
  resultCard: { 
    flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', 
    backgroundColor: '#12132a', padding: 15, borderRadius: 16, marginBottom: 10, 
    borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' 
  },
  resultName: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
  resultUsername: { fontFamily: 'Outfit_300Light', fontSize: 14, color: 'rgba(255,255,255,0.65)', marginTop: 2 },
  addButton: { 
    flexDirection: 'row', backgroundColor: 'rgba(124,158,248,0.15)', 
    borderWidth: 1, borderColor: 'rgba(124,158,248,0.3)',
    paddingVertical: 8, paddingHorizontal: 15, borderRadius: 20, alignItems: 'center' 
  },
  addButtonText: { fontFamily: 'Outfit_600SemiBold', color: '#7c9ef8', marginLeft: 5 },
  emptyText: { fontFamily: 'Outfit_300Light', textAlign: 'center', color: 'rgba(255,255,255,0.38)', marginTop: 40, fontSize: 16 },
  searchIcon: { marginRight: 10 },
});