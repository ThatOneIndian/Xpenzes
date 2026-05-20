import { useState } from 'react';
import { Text, View, StyleSheet, TextInput, TouchableOpacity, Alert, Modal, FlatList, ActivityIndicator } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { supabase } from '../../utils/supabase';
import { useRouter, Stack } from 'expo-router';
import { useAuthStore } from '../../utils/authStore';
import { Ionicons } from '@expo/vector-icons';
import Starfield from '../../components/Starfield';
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
            <Stack.Screen options={{ headerShown: false }} />
            <Starfield />
            <View style={styles.headerRow}>
                <TouchableOpacity onPress={() => router.back()} style={styles.backBtn}>
                    <Ionicons name="arrow-back" size={24} color="#fff" />
                </TouchableOpacity>
                <Text style={styles.headerTitle}>Create a Group!</Text>
                <View style={{ width: 44 }} /> 
            </View>

            <View style={styles.container}>
                <View style={styles.inputContainer}>
                    <Text style={styles.label}>Group Name <Text style={styles.required}>*</Text></Text>
                    <TextInput 
                        style={styles.input}
                        placeholder="e.g., Japan Trip 2026"
                        placeholderTextColor="rgba(255,255,255,0.38)"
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
                        placeholderTextColor="rgba(255,255,255,0.38)"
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
    safeArea: { flex: 1, backgroundColor: '#0b0c1a' },
    container: { flex: 1, paddingHorizontal: 20, paddingTop: 20 },
    headerRow: { flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', paddingHorizontal: 20, paddingTop: 10, paddingBottom: 20 },
    headerTitle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 28, color: '#fff' },
    backBtn: { width: 44, height: 44, justifyContent: 'center', alignItems: 'flex-start' },
    header: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 32, marginBottom: 30, color: '#ffffff' },
    inputContainer: { marginBottom: 25 },
    label: { fontFamily: 'Outfit_500Medium', fontSize: 16, marginBottom: 8, color: 'rgba(255,255,255,0.65)' },
    required: { color: '#7c9ef8' },
    input: { fontFamily: 'Outfit_400Regular', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)', borderRadius: 12, padding: 12, fontSize: 16, backgroundColor: 'rgba(255,255,255,0.05)', color: '#ffffff' },
    addMemberButton: { flexDirection: 'row', paddingVertical: 15, borderWidth: 1, borderColor: 'rgba(124,158,248,0.3)', borderRadius: 12, borderStyle: 'dashed', alignItems: 'center', justifyContent: 'center', backgroundColor: 'rgba(124,158,248,0.05)' },
    addMemberText: { fontFamily: 'Outfit_500Medium', color: '#7c9ef8', marginLeft: 8, fontSize: 16 },
    selectionSummaryText: { fontFamily: 'Outfit_500Medium', marginTop: 10, color: '#5ecfb1', fontSize: 14, textAlign: 'right' },
    submitButton: { backgroundColor: '#7c9ef8', paddingVertical: 16, borderRadius: 12, alignItems: 'center', marginTop: 'auto', marginBottom: 20 },
    submitButtonDisabled: { backgroundColor: 'rgba(124,158,248,0.3)' },
    submitButtonText: { fontFamily: 'Outfit_600SemiBold', color: '#0b0c1a', fontSize: 16 },
    
    modalContainer: { flex: 1, backgroundColor: '#0b0c1a' },
    modalHeader: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', padding: 20, backgroundColor: '#12132a', borderBottomWidth: 1, borderBottomColor: 'rgba(255,255,255,0.07)' },
    modalTitle: { fontFamily: 'Outfit_600SemiBold', fontSize: 18, color: '#ffffff' },
    modalActionText: { fontFamily: 'Outfit_600SemiBold', fontSize: 16, color: '#7c9ef8' },
    
    friendCard: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', backgroundColor: '#12132a', padding: 15, borderRadius: 16, marginBottom: 10, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' },
    friendCardSelected: { borderColor: '#7c9ef8', backgroundColor: 'rgba(124,158,248,0.1)' },
    friendInfo: { flexDirection: 'row', alignItems: 'center' },
    avatar: { width: 40, height: 40, borderRadius: 20, backgroundColor: 'rgba(124,158,248,0.15)', justifyContent: 'center', alignItems: 'center', marginRight: 12, borderWidth: 1, borderColor: 'rgba(124,158,248,0.3)' },
    avatarText: { fontFamily: 'Outfit_600SemiBold', color: '#7c9ef8', fontSize: 16 },
    friendName: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
    friendUsername: { fontFamily: 'Outfit_300Light', fontSize: 14, color: 'rgba(255,255,255,0.65)' },
    emptyFriendsText: { fontFamily: 'Outfit_300Light', textAlign: 'center', color: 'rgba(255,255,255,0.38)', marginTop: 40, fontSize: 16 }
});