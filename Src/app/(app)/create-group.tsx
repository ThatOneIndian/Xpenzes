import { useState } from 'react';
import { Text, View, StyleSheet, TextInput, TouchableOpacity, Alert, Modal, FlatList, ActivityIndicator } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { supabase } from '../../utils/supabase';
import { useRouter } from 'expo-router';
import { useAuthStore } from '../../utils/authStore';
import Ionicons from '@expo/vector-icons/Ionicons';

type Friend = { id: string; full_name: string; username: string; };

export default function CreateGroup() {
    const router = useRouter();
    const { session } = useAuthStore();

    // Form State
    const [groupName, setGroupName] = useState('');
    const [description, setDescription] = useState(''); // Description is back!
    const [isSubmitting, setIsSubmitting] = useState(false);

    // Friends & Invite State
    const [isModalVisible, setModalVisible] = useState(false);
    const [availableFriends, setAvailableFriends] = useState<Friend[]>([]);
    const [selectedFriendIds, setSelectedFriendIds] = useState<string[]>([]);
    const [isLoadingFriends, setIsLoadingFriends] = useState(false);

    const handleOpenFriendsModal = async () => {
        setModalVisible(true);
        if (availableFriends.length > 0) return; 
        
        setIsLoadingFriends(true);
        if (!session?.user) return;

        const { data: friendLinks } = await supabase
            .from('friends')
            .select('friend_id')
            .eq('user_id', session.user.id)
            .eq('status', 'accepted');

        if (friendLinks && friendLinks.length > 0) {
            const friendIds = friendLinks.map(f => f.friend_id);
            const { data: profiles } = await supabase
                .from('profiles')
                .select('id, full_name, username')
                .in('id', friendIds);
            
            setAvailableFriends(profiles || []);
        }
        setIsLoadingFriends(false);
    };

    const toggleFriendSelection = (id: string) => {
        if (selectedFriendIds.includes(id)) {
            setSelectedFriendIds(selectedFriendIds.filter(friendId => friendId !== id));
        } else {
            setSelectedFriendIds([...selectedFriendIds, id]);
        }
    };

    const handleCreateGroup = async () => {
        if (!session?.user) return;
        setIsSubmitting(true);

        // STEP 1: Insert the new group WITH the description
        const { data: newGroup, error: groupError } = await supabase
            .from('groups')
            .insert([{ 
                name: groupName.trim(), 
                description: description.trim(), 
                created_by: session.user.id 
            }])
            .select()
            .single();

        if (groupError) {
            Alert.alert("Error", "Could not create group. Please try again.");
            setIsSubmitting(false);
            return;
        }

        const membersToInsert = [
            { group_id: newGroup.id, user_id: session.user.id, status: 'accepted' }
        ];

        selectedFriendIds.forEach(friendId => {
            membersToInsert.push({
                group_id: newGroup.id,
                user_id: friendId,
                status: 'pending' 
            });
        });

        const { error: memberError } = await supabase
            .from('group_members')
            .insert(membersToInsert);

        if (memberError) {
            Alert.alert("Warning", "Group created, but had trouble sending some invites.");
        }

        setIsSubmitting(false);
        router.back();
    };

    const renderFriendRow = ({ item }: { item: Friend }) => {
        const isSelected = selectedFriendIds.includes(item.id);

        return (
            <TouchableOpacity 
                style={[styles.friendCard, isSelected && styles.friendCardSelected]} 
                onPress={() => toggleFriendSelection(item.id)}
            >
                <View style={styles.friendInfo}>
                    <View style={styles.avatar}>
                        <Text style={styles.avatarText}>{item.full_name.charAt(0).toUpperCase()}</Text>
                    </View>
                    <View>
                        <Text style={styles.friendName}>{item.full_name}</Text>
                        <Text style={styles.friendUsername}>@{item.username}</Text>
                    </View>
                </View>
                <Ionicons 
                    name={isSelected ? "checkmark-circle" : "ellipse-outline"} 
                    size={28} 
                    color={isSelected ? "#007AFF" : "#ccc"} 
                />
            </TouchableOpacity>
        );
    };

    return(
        <SafeAreaView style={styles.safeArea}>
            <View style={styles.container}>
                <Text style={styles.header}>Create a Group!</Text>

                <View style={styles.inputContainer}>
                    <Text style={styles.label}>Group Name <Text style={styles.required}>*</Text></Text>
                    <TextInput 
                        style={styles.input}
                        placeholder="e.g., Japan Trip 2026"
                        value={groupName}
                        onChangeText={setGroupName}
                    />
                </View>

                {/* THE DESCRIPTION UI IS BACK! */}
                <View style={styles.inputContainer}>
                    <Text style={styles.label}>Description (Optional)</Text>
                    <TextInput 
                        style={styles.input}
                        placeholder="What is this group for?"
                        value={description}
                        onChangeText={setDescription}
                        multiline={true}
                    />
                </View>

                <View style={styles.inputContainer}>
                    <Text style={styles.label}>Invite Members</Text>
                    
                    <TouchableOpacity style={styles.addMemberButton} onPress={handleOpenFriendsModal}>
                        <Ionicons name="people-outline" size={20} color="#007AFF" />
                        <Text style={styles.addMemberText}>Select Friends to Invite</Text>
                    </TouchableOpacity>

                    {/* THE CRASH FIX: Changed && to a ternary operator */}
                    {selectedFriendIds.length > 0 ? (
                        <Text style={styles.selectionSummaryText}>
                            {selectedFriendIds.length} friend{selectedFriendIds.length > 1 ? 's' : ''} selected
                        </Text>
                    ) : null}
                </View>

                <TouchableOpacity 
                    style={[styles.submitButton, (!groupName || isSubmitting) ? styles.submitButtonDisabled : null]} 
                    onPress={handleCreateGroup}
                    disabled={!groupName || isSubmitting}
                >
                    {isSubmitting ? (
                        <ActivityIndicator color="#fff" />
                    ) : (
                        <Text style={styles.submitButtonText}>Create Group & Send Invites</Text>
                    )}
                </TouchableOpacity>
            </View>

            <Modal visible={isModalVisible} animationType="slide" presentationStyle="pageSheet" onRequestClose={() => setModalVisible(false)}>
                <View style={styles.modalContainer}>
                    <View style={styles.modalHeader}>
                        <TouchableOpacity onPress={() => setModalVisible(false)}>
                            <Text style={styles.modalActionText}>Done</Text>
                        </TouchableOpacity>
                        <Text style={styles.modalTitle}>Select Friends</Text>
                        <View style={{ width: 40 }} />
                    </View>

                    {isLoadingFriends ? (
                        <ActivityIndicator size="large" color="#007AFF" style={{ marginTop: 40 }} />
                    ) : (
                        <FlatList
                            data={availableFriends}
                            renderItem={renderFriendRow}
                            keyExtractor={(item) => item.id}
                            contentContainerStyle={{ padding: 20 }}
                            ListEmptyComponent={<Text style={styles.emptyFriendsText}>You need to add friends from the Home tab first!</Text>}
                        />
                    )}
                </View>
            </Modal>
        </SafeAreaView>
    );
}

const styles = StyleSheet.create({
    safeArea: { flex: 1, backgroundColor: '#fff' },
    container: { flex: 1, paddingHorizontal: 20, paddingTop: 20 },
    header: { fontSize: 28, fontWeight: "bold", marginBottom: 30, color: '#333' },
    inputContainer: { marginBottom: 25 },
    label: { fontSize: 16, fontWeight: '600', marginBottom: 8, color: '#555' },
    required: { color: 'red' },
    input: { borderWidth: 1, borderColor: '#ccc', borderRadius: 8, padding: 12, fontSize: 16, backgroundColor: '#f9f9f9' },
    addMemberButton: { flexDirection: 'row', paddingVertical: 15, borderWidth: 1, borderColor: '#007AFF', borderRadius: 8, borderStyle: 'dashed', alignItems: 'center', justifyContent: 'center', backgroundColor: '#f0f8ff' },
    addMemberText: { color: '#007AFF', fontWeight: '600', marginLeft: 8, fontSize: 16 },
    selectionSummaryText: { marginTop: 8, color: '#34C759', fontWeight: 'bold', fontSize: 14, textAlign: 'right' },
    submitButton: { backgroundColor: '#007AFF', paddingVertical: 15, borderRadius: 10, alignItems: 'center', marginTop: 'auto', marginBottom: 20 },
    submitButtonDisabled: { backgroundColor: '#a0c8ff' },
    submitButtonText: { color: '#fff', fontSize: 18, fontWeight: 'bold' },
    modalContainer: { flex: 1, backgroundColor: '#f4f4f4' },
    modalHeader: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', padding: 20, backgroundColor: '#fff', borderBottomWidth: 1, borderBottomColor: '#ddd' },
    modalTitle: { fontSize: 18, fontWeight: 'bold' },
    modalActionText: { fontSize: 16, color: '#007AFF', fontWeight: '600' },
    friendCard: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', backgroundColor: '#fff', padding: 15, borderRadius: 12, marginBottom: 10, shadowColor: '#000', shadowOffset: { width: 0, height: 1 }, shadowOpacity: 0.1, shadowRadius: 2, elevation: 2, borderWidth: 2, borderColor: 'transparent' },
    friendCardSelected: { borderColor: '#007AFF', backgroundColor: '#f0f8ff' },
    friendInfo: { flexDirection: 'row', alignItems: 'center' },
    avatar: { width: 40, height: 40, borderRadius: 20, backgroundColor: '#007AFF', justifyContent: 'center', alignItems: 'center', marginRight: 12 },
    avatarText: { color: '#fff', fontSize: 16, fontWeight: 'bold' },
    friendName: { fontSize: 16, fontWeight: 'bold', color: '#333' },
    friendUsername: { fontSize: 14, color: '#888' },
    emptyFriendsText: { textAlign: 'center', color: '#888', marginTop: 40, fontSize: 16 }
});