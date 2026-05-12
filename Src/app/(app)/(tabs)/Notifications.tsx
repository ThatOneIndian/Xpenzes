import { useState, useCallback } from "react";
import { View, Text, StyleSheet, TouchableOpacity, ActivityIndicator, Alert, ScrollView } from "react-native";
import { supabase } from "../../../utils/supabase";
import { useAuthStore } from "../../../utils/authStore";
import { useFocusEffect } from "expo-router";
import { Ionicons } from '@expo/vector-icons';
import { SafeAreaView } from "react-native-safe-area-context";

type FriendRequest = { id: number; user_id: string; full_name: string; username: string; };
type GroupInvite = { id: number; group_name: string; };
type AppNotification = { id: number; message: string; type: string; created_at: string; };

export default function NotificationsScreen() {
    const { session } = useAuthStore();
    const [friendRequests, setFriendRequests] = useState<FriendRequest[]>([]);
    const [groupInvites, setGroupInvites] = useState<GroupInvite[]>([]);
    const [generalNotifs, setGeneralNotifs] = useState<AppNotification[]>([]);
    const [isLoading, setIsLoading] = useState(true);

    const fetchNotifications = async () => {
        if (!session?.user) return;
        setIsLoading(true);

        // 1. Fetch Friend Requests
        const { data: pendingFriends } = await supabase.from('friends').select('id, user_id').eq('friend_id', session.user.id).eq('status', 'pending');
        if (pendingFriends && pendingFriends.length > 0) {
            const senderIds = pendingFriends.map(req => req.user_id);
            const { data: profiles } = await supabase.from('profiles').select('id, full_name, username').in('id', senderIds);
            
            const combinedData = pendingFriends.map(req => {
                const profile = profiles?.find(p => p.id === req.user_id);
                return { id: req.id, user_id: req.user_id, full_name: profile?.full_name || 'Unknown', username: profile?.username || 'unknown' };
            });
            setFriendRequests(combinedData);
        } else {
            setFriendRequests([]);
        }

        // 2. Fetch Group Invites
        const { data: pendingGroups } = await supabase
            .from('group_members')
            .select('id, groups(name)')
            .eq('user_id', session.user.id)
            .eq('status', 'pending');
            
        if (pendingGroups) {
            const formattedGroups = pendingGroups.map((req: any) => ({
                id: req.id,
                group_name: req.groups?.name || 'Unknown Group'
            }));
            setGroupInvites(formattedGroups);
        }

        // 3. Fetch General Notifications (like settlements)
        const { data: notifs } = await supabase
            .from('notifications')
            .select('id, message, type, created_at')
            .eq('user_id', session.user.id)
            .order('created_at', { ascending: false });

        if (notifs) setGeneralNotifs(notifs);

        setIsLoading(false);
    };

    useFocusEffect(useCallback(() => { fetchNotifications(); }, [session]));

    // --- Actions ---
    const handleAcceptFriend = async (requestId: number, senderId: string) => {
        await supabase.from('friends').update({ status: 'accepted' }).eq('id', requestId);
        await supabase.from('friends').insert([{ user_id: session?.user?.id, friend_id: senderId, status: 'accepted' }]);
        fetchNotifications();
    };

    const handleDeclineFriend = async (requestId: number) => {
        await supabase.from('friends').delete().eq('id', requestId);
        fetchNotifications();
    };

    const handleAcceptGroup = async (linkId: number) => {
        await supabase.from('group_members').update({ status: 'accepted' }).eq('id', linkId);
        fetchNotifications();
    };

    const handleDeclineGroup = async (linkId: number) => {
        await supabase.from('group_members').delete().eq('id', linkId);
        fetchNotifications();
    };

    const handleDismissNotif = async (notifId: number) => {
        // Optimistic UI update: instantly hide it for a snappy feel
        setGeneralNotifs(prev => prev.filter(n => n.id !== notifId));
        // Actually delete it from the database
        await supabase.from('notifications').delete().eq('id', notifId);
    };

    return (
        <SafeAreaView style={styles.safeArea}>
            <Text style={styles.headerTitle}>Notifications</Text>
            
            {isLoading ? (
                <ActivityIndicator size="large" color="#fff" style={{ marginTop: 40 }} />
            ) : (
                <ScrollView contentContainerStyle={styles.scrollContent}>
                    
                    {/* FRIEND REQUESTS SECTION */}
                    <View style={styles.sectionCard}>
                        <Text style={styles.sectionTitle}>Friend Requests</Text>
                        {friendRequests.length === 0 ? (
                            <Text style={styles.emptyText}>No pending friend requests.</Text>
                        ) : (
                            friendRequests.map((item) => (
                                <View key={`friend-${item.id}`} style={styles.innerCard}>
                                    <View style={styles.infoRow}>
                                        <View style={styles.avatar}><Text style={styles.avatarText}>{item.full_name.charAt(0).toUpperCase()}</Text></View>
                                        <View style={{ flex: 1, paddingRight: 10 }}>
                                            <Text style={styles.nameText}>{item.full_name}</Text>
                                            <Text style={styles.subText}>wants to be friends</Text>
                                        </View>
                                    </View>
                                    <View style={styles.actionButtons}>
                                        <TouchableOpacity style={styles.acceptBtn} onPress={() => handleAcceptFriend(item.id, item.user_id)}><Ionicons name="checkmark" size={20} color="#fff" /></TouchableOpacity>
                                        <TouchableOpacity style={styles.declineBtn} onPress={() => handleDeclineFriend(item.id)}><Ionicons name="close" size={20} color="#fff" /></TouchableOpacity>
                                    </View>
                                </View>
                            ))
                        )}
                    </View>

                    {/* GROUP INVITES SECTION */}
                    <View style={styles.sectionCard}>
                        <Text style={styles.sectionTitle}>Group Invites</Text>
                        {groupInvites.length === 0 ? (
                            <Text style={styles.emptyText}>No pending group invites.</Text>
                        ) : (
                            groupInvites.map((item) => (
                                <View key={`group-${item.id}`} style={styles.innerCard}>
                                    <View style={styles.infoRow}>
                                        <View style={[styles.avatar, { backgroundColor: '#FF9500' }]}><Ionicons name="people" size={20} color="#fff" /></View>
                                        <View style={{ flex: 1, paddingRight: 10 }}>
                                            <Text style={styles.nameText}>{item.group_name}</Text>
                                            <Text style={styles.subText}>invited you to join</Text>
                                        </View>
                                    </View>
                                    <View style={styles.actionButtons}>
                                        <TouchableOpacity style={styles.acceptBtn} onPress={() => handleAcceptGroup(item.id)}><Ionicons name="checkmark" size={20} color="#fff" /></TouchableOpacity>
                                        <TouchableOpacity style={styles.declineBtn} onPress={() => handleDeclineGroup(item.id)}><Ionicons name="close" size={20} color="#fff" /></TouchableOpacity>
                                    </View>
                                </View>
                            ))
                        )}
                    </View>

                    {/* ACTIVITY / SETTLEMENTS SECTION */}
                    <View style={styles.sectionCard}>
                        <Text style={styles.sectionTitle}>Recent Activity</Text>
                        {generalNotifs.length === 0 ? (
                            <Text style={styles.emptyText}>No recent activity.</Text>
                        ) : (
                            generalNotifs.map((item) => (
                                <View key={`notif-${item.id}`} style={styles.innerCard}>
                                    <View style={styles.infoRow}>
                                        <View style={[styles.avatar, { backgroundColor: '#34C759' }]}>
                                            <Ionicons name="cash" size={20} color="#fff" />
                                        </View>
                                        <View style={{ flex: 1, paddingRight: 10 }}>
                                            <Text style={styles.nameText}>
                                                {item.type === 'settlement' ? 'Payment Received' : 'Update'}
                                            </Text>
                                            <Text style={styles.subText}>{item.message}</Text>
                                        </View>
                                    </View>
                                    <TouchableOpacity 
                                        style={styles.dismissBtn} 
                                        onPress={() => handleDismissNotif(item.id)}
                                    >
                                        <Ionicons name="close-outline" size={24} color="#333" />
                                    </TouchableOpacity>
                                </View>
                            ))
                        )}
                    </View>

                </ScrollView>
            )}
        </SafeAreaView>
    );
}

const styles = StyleSheet.create({
    // Main App Background
    safeArea: { flex: 1, backgroundColor: '#87ceeb' },
    
    // Header
    headerTitle: { 
        fontSize: 32, // Make it a bit bigger for that "Apple" look
        fontWeight: 'bold', 
        paddingHorizontal: 25, 
        paddingTop: 20, // Give it breathing room from the notch
        paddingBottom: 20, 
        color: '#333' 
    },

    scrollContent: { 
        paddingHorizontal: 20, 
        paddingBottom: 40 
    },
    
    // The New White Section Boxes
    sectionCard: {
        backgroundColor: '#fff',
        borderRadius: 20, // Rounder corners look friendlier
        padding: 20,
        marginBottom: 20,
        // Softer shadows
        shadowColor: '#000',
        shadowOffset: { width: 0, height: 4 },
        shadowOpacity: 0.1,
        shadowRadius: 8,
        elevation: 5
    },

    sectionTitle: {
        fontSize: 14, // Slightly smaller, all-caps subheader
        fontWeight: '800', 
        color: '#666', 
        marginBottom: 15, 
        textTransform: 'uppercase', 
        letterSpacing: 1.5 
    },
    emptyText: { color: '#888', fontStyle: 'italic', marginBottom: 5 },
    
    // The Individual Notification Rows (inside the white boxes)
    innerCard: { 
        flexDirection: 'row', 
        justifyContent: 'space-between', 
        alignItems: 'center', 
        backgroundColor: '#f9f9f9', // Light gray so it stands out against the white box
        borderWidth: 1,
        borderColor: '#eee',
        padding: 12, 
        borderRadius: 10, 
        marginBottom: 10 
    },
    
    // User Info Layouts
    infoRow: { flexDirection: 'row', alignItems: 'center' },
    avatar: { width: 40, height: 40, borderRadius: 20, backgroundColor: '#007AFF', justifyContent: 'center', alignItems: 'center', marginRight: 12 },
    avatarText: { color: '#fff', fontSize: 16, fontWeight: 'bold' },
    nameText: { fontSize: 16, fontWeight: 'bold', color: '#333' },
    subText: { fontSize: 14, color: '#888' },
    
    // Buttons
    actionButtons: { flexDirection: 'row', gap: 10 },
    acceptBtn: { backgroundColor: '#34C759', padding: 8, borderRadius: 20 },
    declineBtn: { backgroundColor: '#FF3B30', padding: 8, borderRadius: 20 },
    dismissBtn: { padding: 8 },
});