import { useState, useCallback } from 'react';
import { View, Text, StyleSheet, FlatList, TouchableOpacity, ActivityIndicator, Alert, Modal } from 'react-native';
import { useLocalSearchParams, Stack, useFocusEffect } from 'expo-router';
import { supabase } from '../../../utils/supabase';
import { useAuthStore } from '../../../utils/authStore';
import { Ionicons } from '@expo/vector-icons';

type Member = {
  user_id: string;
  full_name: string;
};

type Friend = {
  id: string;
  full_name: string;
  username: string;
};

export default function GroupDetailsScreen() {
  const { id, name } = useLocalSearchParams(); 
  const { session } = useAuthStore();
  
  const [members, setMembers] = useState<Member[]>([]);
  const [isLoading, setIsLoading] = useState(true);

  // --- NEW STATE FOR THE MODAL ---
  const [isInviteModalVisible, setInviteModalVisible] = useState(false);
  const [availableFriends, setAvailableFriends] = useState<Friend[]>([]);
  const [isFetchingFriends, setIsFetchingFriends] = useState(false);

  // 1. Fetch Group Members
  const fetchGroupDetails = async () => {
    setIsLoading(true);
    const { data, error } = await supabase
      .from('group_members')
      .select(`user_id, profiles (full_name)`)
      .eq('group_id', id);
    if (error) {
      Alert.alert("Error", "Could not load group members.");
    } else if (data) {
      const formattedMembers = data.map((item: any) => ({
        user_id: item.user_id,
        full_name: item.profiles?.full_name || 'Unknown User',
      }));
      setMembers(formattedMembers);
    }
    setIsLoading(false);
  };

  useFocusEffect(
    useCallback(() => {
      fetchGroupDetails();
    }, [id])
  );

  // 2. Fetch Friends (Who aren't in the group yet!)
  const handleOpenInviteModal = async () => {
    setInviteModalVisible(true);
    setIsFetchingFriends(true);

    if (!session?.user) return;

    // Step A: Find all your friends from the friends table
    const { data: friendLinks } = await supabase
      .from('friends')
      .select('friend_id')
      .eq('user_id', session.user.id)
      .eq('status', 'accepted');

    if (!friendLinks || friendLinks.length === 0) {
        setAvailableFriends([]);
        setIsFetchingFriends(false);
        return;
    }

    const friendIds = friendLinks.map(f => f.friend_id);

    // Step B: Grab their profile details
    const { data: profiles } = await supabase
      .from('profiles')
      .select('id, full_name, username')
      .in('id', friendIds);

    // Step C: Filter out the friends that are already in this group
    const existingMemberIds = members.map(m => m.user_id);
    const friendsToInvite = profiles?.filter(p => !existingMemberIds.includes(p.id)) || [];

    setAvailableFriends(friendsToInvite);
    setIsFetchingFriends(false);
  };

  // 3. Add the friend to the group
  const handleInviteFriend = async (friendId: string, friendName: string) => {
    console.log("Attempting to add friend ID:", friendId, "to group ID:", id); // Let's check the IDs!

    const { error } = await supabase
      .from('group_members')
      .insert([
        { group_id: id, user_id: friendId }
      ]);

    if (error) {
      console.error("SUPABASE ERROR:", error); // This will print the exact reason to your terminal!
      Alert.alert("Error", `Could not add ${friendName} to the group. Check VS Code terminal.`);
    } else {
      Alert.alert("Success", `${friendName} joined the group!`);
      // Refresh the UI
      fetchGroupDetails(); 
      setInviteModalVisible(false);
    }
  };

  const renderMember = ({ item }: { item: Member }) => (
    <View style={styles.memberRow}>
      <View style={styles.avatarPlaceholder}>
        <Text style={styles.avatarText}>{item.full_name.charAt(0).toUpperCase()}</Text>
      </View>
      <Text style={styles.memberName}>{item.full_name}</Text>
    </View>
  );

  const renderFriend = ({ item }: { item: Friend }) => (
    <View style={styles.friendCard}>
      <View>
        <Text style={styles.friendName}>{item.full_name}</Text>
        <Text style={styles.friendUsername}>@{item.username}</Text>
      </View>
      <TouchableOpacity 
        style={styles.addButton}
        onPress={() => handleInviteFriend(item.id, item.full_name)}
      >
        <Text style={styles.addButtonText}>Add to Group</Text>
      </TouchableOpacity>
    </View>
  );

  return (
    <View style={styles.container}>
      <Stack.Screen options={{ title: (name as string) || 'Group Details' }} />

      <View style={styles.sectionHeader}>
        <Text style={styles.sectionTitle}>Members</Text>
        <TouchableOpacity style={styles.inviteButton} onPress={handleOpenInviteModal}>
          <Ionicons name="person-add" size={18} color="#007AFF" />
          <Text style={styles.inviteText}>Invite</Text>
        </TouchableOpacity>
      </View>

      {isLoading ? (
        <ActivityIndicator size="large" color="#007AFF" style={{ marginTop: 20 }} />
      ) : (
        <View style={styles.membersListContainer}>
          <FlatList
            data={members}
            renderItem={renderMember}
            keyExtractor={(item) => item.user_id}
            horizontal={true}
            showsHorizontalScrollIndicator={false}
            contentContainerStyle={{ paddingHorizontal: 20 }}
          />
        </View>
      )}

      <View style={styles.ledgerSection}>
        <Text style={styles.sectionTitle}>Recent Expenses</Text>
        <View style={styles.emptyLedger}>
          <Ionicons name="receipt-outline" size={48} color="#ccc" />
          <Text style={styles.emptyLedgerText}>No expenses yet.</Text>
          <Text style={styles.emptyLedgerSubtext}>Add an expense to get started!</Text>
        </View>
      </View>

      <TouchableOpacity style={styles.addExpenseButton}>
        <Ionicons name="add" size={24} color="#fff" />
        <Text style={styles.addExpenseButtonText}>Add Expense</Text>
      </TouchableOpacity>

      {/* --- INVITE FRIENDS MODAL --- */}
      <Modal
        visible={isInviteModalVisible}
        animationType="slide"
        presentationStyle="pageSheet"
        onRequestClose={() => setInviteModalVisible(false)}
      >
        <View style={styles.modalContainer}>
          <View style={styles.modalHeader}>
            <Text style={styles.modalTitle}>Invite Friends</Text>
            <TouchableOpacity onPress={() => setInviteModalVisible(false)}>
              <Ionicons name="close-circle" size={28} color="#888" />
            </TouchableOpacity>
          </View>

          {isFetchingFriends ? (
            <ActivityIndicator size="large" color="#007AFF" style={{ marginTop: 40 }} />
          ) : (
            <FlatList
              data={availableFriends}
              renderItem={renderFriend}
              keyExtractor={(item) => item.id}
              contentContainerStyle={{ padding: 20 }}
              ListEmptyComponent={
                <Text style={styles.emptyFriendsText}>
                  All your friends are already in this group, or you need to add more friends from the Home tab!
                </Text>
              }
            />
          )}
        </View>
      </Modal>

    </View>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#f4f4f4' },
  sectionHeader: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', paddingHorizontal: 20, paddingTop: 20, paddingBottom: 10 },
  sectionTitle: { fontSize: 18, fontWeight: 'bold', color: '#333' },
  inviteButton: { flexDirection: 'row', alignItems: 'center', backgroundColor: '#e6f0ff', paddingHorizontal: 12, paddingVertical: 6, borderRadius: 20 },
  inviteText: { color: '#007AFF', fontWeight: '600', marginLeft: 4 },
  membersListContainer: { height: 80 },
  memberRow: { alignItems: 'center', marginRight: 15, width: 70 },
  avatarPlaceholder: { width: 50, height: 50, borderRadius: 25, backgroundColor: '#007AFF', justifyContent: 'center', alignItems: 'center', marginBottom: 5 },
  avatarText: { color: '#fff', fontSize: 20, fontWeight: 'bold' },
  memberName: { fontSize: 12, color: '#333', textAlign: 'center' },
  ledgerSection: { flex: 1, backgroundColor: '#fff', marginTop: 10, borderTopLeftRadius: 20, borderTopRightRadius: 20, padding: 20 },
  emptyLedger: { flex: 1, justifyContent: 'center', alignItems: 'center' },
  emptyLedgerText: { fontSize: 18, fontWeight: '600', color: '#555', marginTop: 10 },
  emptyLedgerSubtext: { fontSize: 14, color: '#888', marginTop: 5 },
  addExpenseButton: { position: 'absolute', bottom: 30, alignSelf: 'center', backgroundColor: '#007AFF', flexDirection: 'row', alignItems: 'center', paddingVertical: 15, paddingHorizontal: 30, borderRadius: 30, shadowColor: '#000', shadowOffset: { width: 0, height: 4 }, shadowOpacity: 0.3, shadowRadius: 5, elevation: 8 },
  addExpenseButtonText: { color: '#fff', fontSize: 18, fontWeight: 'bold', marginLeft: 8 },
  
  // Modal Styles
  modalContainer: { flex: 1, backgroundColor: '#f4f4f4' },
  modalHeader: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', padding: 20, backgroundColor: '#fff', borderBottomWidth: 1, borderBottomColor: '#ddd' },
  modalTitle: { fontSize: 20, fontWeight: 'bold' },
  friendCard: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', backgroundColor: '#fff', padding: 15, borderRadius: 12, marginBottom: 10, shadowColor: '#000', shadowOffset: { width: 0, height: 1 }, shadowOpacity: 0.1, shadowRadius: 2, elevation: 2 },
  friendName: { fontSize: 16, fontWeight: 'bold', color: '#333' },
  friendUsername: { fontSize: 14, color: '#888', marginTop: 2 },
  addButton: { backgroundColor: '#007AFF', paddingVertical: 8, paddingHorizontal: 15, borderRadius: 20 },
  addButtonText: { color: '#fff', fontWeight: 'bold' },
  emptyFriendsText: { textAlign: 'center', color: '#888', marginTop: 40, fontSize: 16, lineHeight: 24 }
});