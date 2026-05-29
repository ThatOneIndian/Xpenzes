import { useState } from 'react';
import { View, Text, StyleSheet, TextInput, TouchableOpacity, ScrollView, ActivityIndicator, Alert, Modal, FlatList } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useRouter, Stack } from 'expo-router';
import { Ionicons } from '@expo/vector-icons';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import Starfield from '../../components/Starfield';

type Friend = {
  id: string;
  full_name: string;
  username: string;
};

export default function CreateGroupScreen() {
  const router = useRouter();
  const { session } = useAuthStore();
  
  // --- FORM STATE ---
  const [groupName, setGroupName] = useState('');
  const [description, setDescription] = useState('');
  const [isSubmitting, setIsSubmitting] = useState(false);

  // --- INVITE SYSTEM STATE ---
  const [isModalVisible, setIsModalVisible] = useState(false);
  const [friendsList, setFriendsList] = useState<Friend[]>([]);
  const [selectedFriendIds, setSelectedFriendIds] = useState<string[]>([]);
  const [isFetchingFriends, setIsFetchingFriends] = useState(false);

  const handleOpenInviteModal = async () => {
    setIsModalVisible(true);
    if (!session?.user) return;
    
    setIsFetchingFriends(true);
    try {
      const { data: friendLinks, error: linkError } = await supabase
        .from('friends')
        .select('friend_id')
        .eq('user_id', session.user.id)
        .eq('status', 'accepted');

      if (linkError) throw linkError;

      if (!friendLinks || friendLinks.length === 0) {
        setFriendsList([]);
        return;
      }

      const friendIds = friendLinks.map(f => f.friend_id);
      const { data: profiles, error: profileError } = await supabase
        .from('profiles')
        .select('id, full_name, username')
        .in('id', friendIds);

      if (profileError) throw profileError;
      setFriendsList(profiles || []);
    } catch (error) {
      console.error("Error fetching friends:", error);
      Alert.alert("Error", "Could not load friends list.");
    } finally {
      setIsFetchingFriends(false);
    }
  };

  const toggleSelectFriend = (friendId: string) => {
    setSelectedFriendIds(prev => 
      prev.includes(friendId) ? prev.filter(id => id !== friendId) : [...prev, friendId]
    );
  };

  const handleCreateGroup = async () => {
    if (!groupName.trim()) {
      Alert.alert("Error", "Group Name is required.");
      return;
    }
    if (!session?.user) return;

    setIsSubmitting(true);
    try {
      const { data: groupRow, error: groupError } = await supabase
        .from('groups')
        .insert([{
          name: groupName.trim(),
          description: description.trim() || null,
          created_by: session.user.id
        }])
        .select()
        .single();

      if (groupError || !groupRow) throw groupError;

      const memberBatch = [
        {
          group_id: groupRow.id,
          user_id: session.user.id,
          status: 'accepted'
        }
      ];

      selectedFriendIds.forEach(friendId => {
        memberBatch.push({
          group_id: groupRow.id,
          user_id: friendId,
          status: 'pending'
        });
      });

      const { error: membersError } = await supabase
        .from('group_members')
        .insert(memberBatch);

      if (membersError) throw membersError;

      Alert.alert("Success", "Your new expense ecosystem is ready!");
      router.replace('/(app)/(tabs)/groups');
    } catch (error) {
      console.error("Group creation pipeline failure:", error);
      Alert.alert("Creation Error", "Could not provision group architecture.");
    } finally {
      setIsSubmitting(false);
    }
  };

  return (
    <SafeAreaView style={styles.container}>
      <Stack.Screen options={{ headerShown: false }} />
      <Starfield />

      <View style={styles.headerRow}>
        <TouchableOpacity onPress={() => router.back()} style={styles.backBtn}>
          <Ionicons name="arrow-back" size={24} color="#fff" />
        </TouchableOpacity>
        <Text style={styles.headerTitle}>Create Group</Text>
        <View style={{ width: 44 }} />
      </View>

      <ScrollView 
        contentContainerStyle={styles.content}
        keyboardShouldPersistTaps="always" 
        keyboardDismissMode="interactive"
      >
        <Text style={styles.label}>Group Name *</Text>
        <TextInput
          style={styles.input}
          placeholder="e.g., Japan Trip 2026"
          placeholderTextColor="rgba(255,255,255,0.38)"
          value={groupName}
          onChangeText={setGroupName}
        />

        <Text style={styles.label}>Description (Optional)</Text>
        <TextInput
          style={[styles.input, styles.multilineInput]}
          placeholder="What is this group for?"
          placeholderTextColor="rgba(255,255,255,0.38)"
          value={description}
          onChangeText={setDescription}
          multiline
        />

        {/* --- INVITE MEMBERS TRIGGER BUTTON --- */}
        <Text style={styles.label}>Invite Members</Text>
        <TouchableOpacity style={styles.inviteSelectorBox} onPress={handleOpenInviteModal}>
          <Ionicons name="people-outline" size={20} color="#7c9ef8" style={{ marginRight: 10 }} />
          <Text style={styles.inviteSelectorText}>
            {selectedFriendIds.length === 0 
              ? "Select Friends to Invite" 
              : `${selectedFriendIds.length} Friend(s) Selected`}
          </Text>
          <Ionicons name="chevron-forward" size={18} color="rgba(255,255,255,0.2)" style={{ marginLeft: 'auto' }} />
        </TouchableOpacity>

        <TouchableOpacity 
          style={[styles.submitButton, isSubmitting && { opacity: 0.6 }]} 
          onPress={handleCreateGroup}
          disabled={isSubmitting}
        >
          {isSubmitting ? <ActivityIndicator color="#0b0c1a" /> : <Text style={styles.submitButtonText}>Create Group & Send Invites</Text>}
        </TouchableOpacity>
      </ScrollView>

      {/* --- UNIFIED GLASSMORPHIC MODAL INTERFACE --- */}
      <Modal 
        visible={isModalVisible} 
        animationType="slide" 
        transparent={true} 
        onRequestClose={() => setIsModalVisible(false)}
      >
        <View style={styles.modalOverlayContainer}>
          <View style={styles.modalContainer}>
            
            <View style={styles.modalHeader}>
              <Text style={styles.modalTitle}>Select Friends</Text>
              <TouchableOpacity 
                style={styles.modalCloseButton} 
                onPress={() => setIsModalVisible(false)}
                activeOpacity={0.7}
              >
                <Ionicons name="close-circle" size={28} color="rgba(255,255,255,0.4)" />
              </TouchableOpacity>
            </View>

            {isFetchingFriends ? (
              <ActivityIndicator color="#7c9ef8" style={{ marginTop: 40 }} />
            ) : (
              <FlatList
                data={friendsList}
                keyExtractor={(item) => item.id}
                contentContainerStyle={{ padding: 20, paddingBottom: 60 }}
                ListEmptyComponent={<Text style={styles.emptyText}>No friends verified yet to invite.</Text>}
                renderItem={({ item }) => {
                  const isSelected = selectedFriendIds.includes(item.id);
                  return (
                    <TouchableOpacity 
                      style={[styles.friendCard, isSelected && styles.friendCardSelected]} 
                      onPress={() => toggleSelectFriend(item.id)}
                    >
                      <View style={{ flex: 1, paddingRight: 10 }}>
                        <Text style={styles.friendName} numberOfLines={1}>{item.full_name}</Text>
                        <Text style={styles.friendUsername} numberOfLines={1}>@{item.username}</Text>
                      </View>
                      <View style={[styles.checkbox, isSelected && styles.checkboxChecked]}>
                        {isSelected && <Ionicons name="checkmark" size={14} color="#0b0c1a" />}
                      </View>
                    </TouchableOpacity>
                  );
                }}
              />
            )}
          </View>
        </View>
      </Modal>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  headerRow: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', paddingHorizontal: 20, paddingTop: 10, paddingBottom: 10 },
  headerTitle: { fontFamily: 'Outfit_500Medium', fontSize: 20, color: '#fff' },
  backBtn: { width: 44, height: 44, justifyContent: 'center', alignItems: 'center' },
  content: { paddingHorizontal: 25, paddingTop: 20 },
  label: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,255,255,0.38)', textTransform: 'uppercase', letterSpacing: 1.2, marginBottom: 8, marginTop: 12 },
  input: { backgroundColor: '#12132a', color: '#fff', borderRadius: 12, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)', paddingHorizontal: 16, height: 50, fontSize: 16, fontFamily: 'Outfit_400Regular', marginBottom: 20 },
  multilineInput: { height: 100, paddingTop: 14, paddingBottom: 14, textAlignVertical: 'top' },
  submitButton: { backgroundColor: '#7c9ef8', height: 54, borderRadius: 14, justifyContent: 'center', alignItems: 'center', marginTop: 30, marginBottom: 50 },
  submitButtonText: { fontFamily: 'Outfit_600SemiBold', color: '#0b0c1a', fontSize: 16 },
  inviteSelectorBox: { flexDirection: 'row', alignItems: 'center', backgroundColor: '#12132a', borderRadius: 12, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)', paddingHorizontal: 16, height: 54, marginBottom: 10 },
  inviteSelectorText: { fontFamily: 'Outfit_500Medium', color: '#7c9ef8', fontSize: 16 },

  // Modal Structural Backdrops
  modalOverlayContainer: { 
    flex: 1, 
    backgroundColor: 'rgba(11,12,26,0.98)' 
  },
  modalContainer: { 
    flex: 1 
  },
  modalHeader: { 
    flexDirection: 'row', 
    justifyContent: 'space-between', 
    alignItems: 'center', 
    paddingHorizontal: 24,
    paddingBottom: 16,
    paddingTop: 54, 
    backgroundColor: '#12132a', 
    borderBottomWidth: 1, 
    borderBottomColor: 'rgba(255,255,255,0.07)' 
  },
  modalTitle: { 
    fontFamily: 'Outfit_600SemiBold', 
    fontSize: 20, 
    color: '#ffffff' 
  },
  modalCloseButton: {
    padding: 6, 
    marginRight: -6,
  },
  friendCard: { 
    flexDirection: 'row', 
    justifyContent: 'space-between', 
    alignItems: 'center', 
    backgroundColor: '#12132a', 
    padding: 16, 
    borderRadius: 14, 
    marginBottom: 12, 
    borderWidth: 1, 
    borderColor: 'rgba(255,255,255,0.05)' 
  },
  friendCardSelected: { borderColor: 'rgba(124,158,248,0.4)', backgroundColor: 'rgba(124,158,248,0.04)' },
  friendName: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
  friendUsername: { fontFamily: 'Outfit_300Light', fontSize: 13, color: 'rgba(255,255,255,0.45)', marginTop: 2 },
  emptyText: { fontFamily: 'Outfit_300Light', textAlign: 'center', color: 'rgba(255,255,255,0.38)', marginTop: 40, fontSize: 15 },
  checkbox: { width: 22, height: 22, borderRadius: 6, borderWidth: 2, borderColor: 'rgba(255,255,255,0.2)', justifyContent: 'center', alignItems: 'center' },
  checkboxChecked: { backgroundColor: '#7c9ef8', borderColor: '#7c9ef8' }
});