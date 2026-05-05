import { useState, useCallback } from "react";
import { View, Text, StyleSheet, FlatList, TouchableOpacity, ActivityIndicator, Alert } from "react-native";
import { supabase } from "../../../utils/supabase";
import { useAuthStore } from "../../../utils/authStore";
import { useFocusEffect } from "expo-router";
import { Ionicons } from '@expo/vector-icons';
import { SafeAreaView } from "react-native-safe-area-context";

type FriendRequest = {
  id: number;
  user_id: string; // The person who sent it
  full_name: string;
  username: string;
};

export default function NotificationsScreen() {
    const { session } = useAuthStore();
    const [requests, setRequests] = useState<FriendRequest[]>([]);
    const [isLoading, setIsLoading] = useState(true);

    const fetchRequests = async () => {
        if (!session?.user) return;
        setIsLoading(true);

        // 1. Find all pending requests sent TO you
        const { data: pendingRequests, error: requestError } = await supabase
            .from('friends')
            .select('id, user_id')
            .eq('friend_id', session.user.id)
            .eq('status', 'pending');

        if (requestError) {
            console.error(requestError);
            setIsLoading(false);
            return;
        }

        if (!pendingRequests || pendingRequests.length === 0) {
            setRequests([]);
            setIsLoading(false);
            return;
        }

        // 2. Grab the profile info for the people who sent those requests
        const senderIds = pendingRequests.map(req => req.user_id);
        const { data: profiles } = await supabase
            .from('profiles')
            .select('id, full_name, username')
            .in('id', senderIds);

        // 3. Combine the data for the UI
        const combinedData = pendingRequests.map(req => {
            const profile = profiles?.find(p => p.id === req.user_id);
            return {
                id: req.id,
                user_id: req.user_id,
                full_name: profile?.full_name || 'Unknown',
                username: profile?.username || 'unknown',
            };
        });

        setRequests(combinedData);
        setIsLoading(false);
    };

    useFocusEffect(
        useCallback(() => {
            fetchRequests();
        }, [session])
    );

    const handleAccept = async (requestId: number, senderId: string) => {
        if (!session?.user) return;

        // 1. Update the original request to 'accepted'
        const { error: updateError } = await supabase
            .from('friends')
            .update({ status: 'accepted' })
            .eq('id', requestId);

        if (updateError) {
            Alert.alert("Error", "Could not accept request.");
            return;
        }

        // 2. Insert the reciprocal row so the friendship goes both ways!
        await supabase
            .from('friends')
            .insert([{ 
                user_id: session.user.id, 
                friend_id: senderId, 
                status: 'accepted' 
            }]);

        Alert.alert("Success", "Friend request accepted!");
        fetchRequests(); // Refresh the list
    };

    const handleDecline = async (requestId: number) => {
        // Delete the request from the database entirely
        const { error } = await supabase
            .from('friends')
            .delete()
            .eq('id', requestId);

        if (error) {
            Alert.alert("Error", "Could not decline request.");
        } else {
            fetchRequests(); // Refresh the list
        }
    };

    const renderRequest = ({ item }: { item: FriendRequest }) => (
        <View style={styles.requestCard}>
            <View style={styles.userInfo}>
                <View style={styles.avatar}>
                    <Text style={styles.avatarText}>{item.full_name.charAt(0).toUpperCase()}</Text>
                </View>
                <View>
                    <Text style={styles.nameText}>{item.full_name}</Text>
                    <Text style={styles.usernameText}>@{item.username}</Text>
                </View>
            </View>
            
            <View style={styles.actionButtons}>
                <TouchableOpacity style={styles.acceptButton} onPress={() => handleAccept(item.id, item.user_id)}>
                    <Ionicons name="checkmark" size={20} color="#fff" />
                </TouchableOpacity>
                <TouchableOpacity style={styles.declineButton} onPress={() => handleDecline(item.id)}>
                    <Ionicons name="close" size={20} color="#fff" />
                </TouchableOpacity>
            </View>
        </View>
    );

    return (
        <SafeAreaView style={styles.container}>
            <Text style={styles.headerTitle}>Notifications</Text>
            
            {isLoading ? (
                <ActivityIndicator size="large" color="#007AFF" style={{ marginTop: 40 }} />
            ) : (
                <FlatList
                    data={requests}
                    renderItem={renderRequest}
                    keyExtractor={(item) => item.id.toString()}
                    ListEmptyComponent={<Text style={styles.emptyText}>No new notifications.</Text>}
                    contentContainerStyle={{ padding: 20 }}
                />
            )}
        </SafeAreaView>
    );
}

const styles = StyleSheet.create({
    container: { flex: 1, backgroundColor: '#f4f4f4' },
    headerTitle: { fontSize: 28, fontWeight: 'bold', paddingHorizontal: 20, paddingTop: 10, paddingBottom: 20 },
    requestCard: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', backgroundColor: '#fff', padding: 15, borderRadius: 12, marginBottom: 12, shadowColor: '#000', shadowOffset: { width: 0, height: 1 }, shadowOpacity: 0.1, shadowRadius: 2, elevation: 2 },
    userInfo: { flexDirection: 'row', alignItems: 'center' },
    avatar: { width: 40, height: 40, borderRadius: 20, backgroundColor: '#007AFF', justifyContent: 'center', alignItems: 'center', marginRight: 12 },
    avatarText: { color: '#fff', fontSize: 16, fontWeight: 'bold' },
    nameText: { fontSize: 16, fontWeight: 'bold', color: '#333' },
    usernameText: { fontSize: 14, color: '#888' },
    actionButtons: { flexDirection: 'row', gap: 10 },
    acceptButton: { backgroundColor: '#34C759', padding: 8, borderRadius: 20 },
    declineButton: { backgroundColor: '#FF3B30', padding: 8, borderRadius: 20 },
    emptyText: { textAlign: 'center', color: '#888', marginTop: 40, fontSize: 16 }
});