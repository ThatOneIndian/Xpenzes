import { useState, useCallback } from 'react';
import { View, Text, StyleSheet, FlatList, TouchableOpacity, ActivityIndicator, Alert, RefreshControl } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import { Ionicons } from '@expo/vector-icons';
import { Stack, useFocusEffect, useRouter } from 'expo-router';
import Starfield from '../../components/Starfield';

type Friend = { id: string; friendshipId: number; full_name: string; username: string; };

export default function FriendsScreen() {
  const { session } = useAuthStore();
  const router = useRouter();
  const [openingFriendId, setOpeningFriendId] = useState<string | null>(null);
  const [friends, setFriends] = useState<Friend[]>([]);
  const [isLoading, setIsLoading] = useState(true);
  const [isRefreshing, setIsRefreshing] = useState(false);

  const fetchFriends = async () => {
    if (!session?.user) return;
    if (!isRefreshing) setIsLoading(true);

    const { data: links, error } = await supabase
      .from('friends')
      .select('id, friend_id')
      .eq('user_id', session.user.id)
      .eq('status', 'accepted');

    if (error) {
      console.error(error);
      Alert.alert("Error", "Failed to fetch friends list.");
    } else if (links && links.length > 0) {
      const friendIds = links.map(l => l.friend_id);
      const { data: profiles } = await supabase
        .from('profiles')
        .select('id, full_name, username')
        .in('id', friendIds);

      const formatted = links.map(link => {
        const prof = profiles?.find(p => p.id === link.friend_id);
        return {
          id: link.friend_id,
          friendshipId: link.id,
          full_name: prof?.full_name || 'Unknown User',
          username: prof?.username || 'unknown'
        };
      });
      setFriends(formatted);
    } else {
      setFriends([]);
    }
    setIsLoading(false);
  };

  const onRefresh = useCallback(async () => {
    setIsRefreshing(true);
    await fetchFriends();
    setIsRefreshing(false);
  }, [session]);

  useFocusEffect(
    useCallback(() => {
      fetchFriends();
    }, [session])
  );

  // Opens a 1-on-1 expense with this friend (uses a hidden two-person group)
  const handleAddDirectExpense = async (friend: Friend) => {
    setOpeningFriendId(friend.id);
    const { data: groupId, error } = await supabase.rpc('get_or_create_direct_group', { p_friend: friend.id });
    setOpeningFriendId(null);
    if (error || !groupId) {
      Alert.alert("Error", error?.message || "Could not start an expense with this friend.");
      return;
    }
    router.push({ pathname: '/group/add-expense', params: { groupId: groupId as string } });
  };

  const handleRemoveFriend = (friend: Friend) => {
    Alert.alert(
      "Remove Friend",
      `Are you sure you want to remove ${friend.full_name}? This will dissolve your expense connection history with them.`,
      [
        { text: "Cancel", style: "cancel" },
        {
          text: "Remove",
          style: "destructive",
          onPress: async () => {
            // Delete bidirectional link rows safely
            await supabase.from('friends').delete().eq('user_id', session?.user?.id).eq('friend_id', friend.id);
            await supabase.from('friends').delete().eq('user_id', friend.id).eq('friend_id', session?.user?.id);
            fetchFriends();
          }
        }
      ]
    );
  };

  return (
    <SafeAreaView style={styles.container}>
      <Starfield />
      <Stack.Screen options={{ title: "My Friends", headerStyle: { backgroundColor: '#0b0c1a' }, headerTintColor: '#fff', headerTitleStyle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 24 } }} />

      {isLoading ? (
        <ActivityIndicator size="large" color="#7c9ef8" style={{ marginTop: 40 }} />
      ) : (
        <FlatList
          data={friends}
          keyExtractor={(item) => item.friendshipId.toString()}
          contentContainerStyle={styles.listContent}
          refreshControl={
            <RefreshControl refreshing={isRefreshing} onRefresh={onRefresh} tintColor="#7c9ef8" colors={['#7c9ef8']} progressBackgroundColor="#12132a" />
          }
          ListEmptyComponent={
            <Text style={styles.emptyText}>You haven't added any friends yet.</Text>
          }
          renderItem={({ item }) => (
            <View style={styles.friendCard}>
              <View style={styles.identityRow}>
                <View style={styles.avatar}>
                  <Text style={styles.avatarText}>{item.full_name.charAt(0).toUpperCase()}</Text>
                </View>
                <View>
                  <Text style={styles.nameText}>{item.full_name}</Text>
                  <Text style={styles.usernameText}>@{item.username}</Text>
                </View>
              </View>
              <View style={{ flexDirection: 'row', gap: 10 }}>
                <TouchableOpacity
                  style={styles.expenseBtn}
                  onPress={() => handleAddDirectExpense(item)}
                  disabled={openingFriendId === item.id}
                  accessibilityLabel={`Add an expense with ${item.full_name}`}
                >
                  {openingFriendId === item.id
                    ? <ActivityIndicator size="small" color="#7c9ef8" />
                    : <Ionicons name="cash-outline" size={20} color="#7c9ef8" />}
                </TouchableOpacity>
                <TouchableOpacity style={styles.removeBtn} onPress={() => handleRemoveFriend(item)}>
                  <Ionicons name="person-remove-outline" size={20} color="#FF3B30" />
                </TouchableOpacity>
              </View>
            </View>
          )}
        />
      )}
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  listContent: { padding: 20 },
  friendCard: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    backgroundColor: '#12132a',
    borderRadius: 16,
    padding: 14,
    marginBottom: 12,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.07)',
  },
  identityRow: { flexDirection: 'row', alignItems: 'center', flex: 1 },
  avatar: {
    width: 44,
    height: 44,
    borderRadius: 22,
    backgroundColor: 'rgba(124,158,248,0.15)',
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.3)',
    justifyContent: 'center',
    alignItems: 'center',
    marginRight: 12,
  },
  avatarText: { fontFamily: 'Outfit_600SemiBold', color: '#7c9ef8', fontSize: 18 },
  nameText: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
  usernameText: { fontFamily: 'Outfit_300Light', fontSize: 13, color: 'rgba(255,255,255,0.45)', marginTop: 1 },
  expenseBtn: {
    width: 40,
    height: 40,
    borderRadius: 20,
    backgroundColor: 'rgba(124,158,248,0.1)',
    justifyContent: 'center',
    alignItems: 'center',
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.25)',
  },
  removeBtn: {
    width: 40,
    height: 40,
    borderRadius: 20,
    backgroundColor: 'rgba(255,59,48,0.1)',
    justifyContent: 'center',
    alignItems: 'center',
    borderWidth: 1,
    borderColor: 'rgba(255,59,48,0.2)',
  },
  emptyText: { fontFamily: 'Outfit_300Light', color: 'rgba(255,255,255,0.38)', textAlign: 'center', marginTop: 40, fontStyle: 'italic' },
});