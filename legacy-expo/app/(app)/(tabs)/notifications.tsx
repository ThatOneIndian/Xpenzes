import { useState, useCallback } from "react";
import { View, Text, StyleSheet, TouchableOpacity, ActivityIndicator, ScrollView, RefreshControl } from "react-native";
import { supabase } from "../../../utils/supabase";
import { useAuthStore } from "../../../utils/authStore";
import { useFocusEffect } from "expo-router";
import { Ionicons } from '@expo/vector-icons';
import { SafeAreaView } from "react-native-safe-area-context";
import Starfield from '../../../components/Starfield';

type FriendRequest = { id: number; user_id: string; full_name: string; username: string; };
type GroupInvite = { id: number; group_name: string; };
type AppNotification = { id: number; message: string; type: string; created_at: string; };

const NOTIF_STYLES: Record<string, { title: string; icon: 'cash' | 'receipt' | 'notifications'; color: string }> = {
    settlement: { title: 'Payment Received', icon: 'cash', color: '#34C759' },
    expense: { title: 'New Expense', icon: 'receipt', color: '#7c9ef8' },
    reminder: { title: 'Payment Reminder', icon: 'notifications', color: '#FF9F0A' },
};

export default function NotificationsScreen() {
    const { session } = useAuthStore();
    const [friendRequests, setFriendRequests] = useState<FriendRequest[]>([]);
    const [groupInvites, setGroupInvites] = useState<GroupInvite[]>([]);
    const [generalNotifs, setGeneralNotifs] = useState<AppNotification[]>([]);
    const [isLoading, setIsLoading] = useState(true);
    const [refreshing, setRefreshing] = useState(false);

    const onRefresh = useCallback(async () => {
        setRefreshing(true);
        await fetchNotifications();
        setRefreshing(false);
    }, []);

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
            const formattedGroups = pendingGroups.map((req: any) => {
                const groupObj = Array.isArray(req.groups) ? req.groups[0] : req.groups;
                return {
                    id: req.id,
                    group_name: groupObj?.name || 'Unknown Group'
                };
            });
            setGroupInvites(formattedGroups);
        }

        // 3. Fetch General Notifications (like settlements)
        const { data: notifs } = await supabase
            .from('notifications')
            .select('id, message, type, created_at')
            .eq('user_id', session.user.id)
            .order('created_at', { ascending: false });

        if (notifs) setGeneralNotifs(notifs);
        // NEW: Once notifications are fetched and rendered on screen, update them to read
        const { error } = await supabase
            .from('notifications')
            .update({ is_read: true })
            .eq('user_id', session.user.id)
            .eq('is_read', false);

        if (error) {
            console.error("Could not clear notification badges:", error);
        }
        setIsLoading(false);
    };

    useFocusEffect(useCallback(() => { fetchNotifications(); }, [session]));

    // --- Actions ---
    const handleAcceptFriend = async (requestId: number, senderId: string) => {
        if (!session?.user?.id) return;
        await supabase.from('friends').update({ status: 'accepted' }).eq('id', requestId);
        const { data: existingReciprocal } = await supabase
            .from('friends')
            .select('id')
            .eq('user_id', session.user.id)
            .eq('friend_id', senderId)
            .maybeSingle();

        if (existingReciprocal) {
            await supabase.from('friends').update({ status: 'accepted' }).eq('id', existingReciprocal.id);
        } else {
            await supabase.from('friends').insert([{ user_id: session.user.id, friend_id: senderId, status: 'accepted' }]);
        }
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
            <Starfield />
            <Text style={styles.headerTitle}>Notifications</Text>
            
            {isLoading ? (
                <ActivityIndicator size="large" color="#fff" style={{ marginTop: 40 }} />
            ) : (
                <ScrollView 
                    contentContainerStyle={styles.scrollContent}
                    refreshControl={
                        <RefreshControl
                            refreshing={refreshing}
                            onRefresh={onRefresh}
                            tintColor="#7c9ef8" 
                            colors={['#7c9ef8']} 
                            progressBackgroundColor="#12132a" 
                        />
                    }
                >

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
                                        <View>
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
                                        <View style={[styles.avatar, { backgroundColor: NOTIF_STYLES[item.type]?.color || '#7c9ef8' }]}>
                                            <Ionicons name={NOTIF_STYLES[item.type]?.icon || 'information'} size={20} color="#fff" />
                                        </View>
                                        <View style={{ flex: 1, paddingRight: 10 }}>
                                            <Text style={styles.nameText}>
                                                {NOTIF_STYLES[item.type]?.title || 'Update'}
                                            </Text>
                                            <Text style={styles.subText}>{item.message}</Text>
                                        </View>
                                    </View>
                                    <TouchableOpacity 
                                        style={styles.dismissBtn} 
                                        onPress={() => handleDismissNotif(item.id)}
                                    >
                                        <Ionicons name="close" size={22} color="#888" />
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
    safeArea: { flex: 1, backgroundColor: '#0b0c1a' },
    
    headerTitle: { 
        fontFamily: 'CormorantGaramond_600SemiBold',
        fontSize: 36, 
        paddingHorizontal: 25, 
        paddingTop: 20, 
        paddingBottom: 20, 
        color: '#ffffff' 
    },
    scrollContent: { paddingHorizontal: 20, paddingBottom: 40 },
    
    sectionCard: {
        backgroundColor: '#12132a',
        borderRadius: 20, 
        padding: 20,
        marginBottom: 20,
        borderWidth: 1,
        borderColor: 'rgba(255,255,255,0.07)',
    },
    sectionTitle: {
        fontFamily: 'Outfit_500Medium',
        fontSize: 13, 
        color: 'rgba(255,255,255,0.38)', 
        marginBottom: 15, 
        textTransform: 'uppercase', 
        letterSpacing: 1.5 
    },
    emptyText: { fontFamily: 'Outfit_300Light', color: 'rgba(255,255,255,0.38)', fontStyle: 'italic', marginBottom: 5 },
    
    innerCard: { 
        flexDirection: 'row', 
        justifyContent: 'space-between', 
        alignItems: 'center', 
        backgroundColor: 'rgba(255,255,255,0.03)', 
        borderWidth: 1,
        borderColor: 'rgba(255,255,255,0.05)',
        padding: 12, 
        borderRadius: 12, 
        marginBottom: 10 
    },
    
    infoRow: { flexDirection: 'row', alignItems: 'center', flex: 1 },
    avatar: { 
        width: 40, height: 40, borderRadius: 20, 
        backgroundColor: 'rgba(124,158,248,0.15)', 
        borderWidth: 1, borderColor: 'rgba(124,158,248,0.3)',
        justifyContent: 'center', alignItems: 'center', marginRight: 12 
    },
    avatarText: { fontFamily: 'Outfit_600SemiBold', color: '#7c9ef8', fontSize: 16 },
    nameText: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
    subText: { fontFamily: 'Outfit_300Light', fontSize: 14, color: 'rgba(255,255,255,0.65)' },
    
    actionButtons: { flexDirection: 'row', gap: 10 },
    // Soft green and red for the accept/decline buttons
    acceptBtn: { backgroundColor: 'rgba(94,207,177,0.15)', borderWidth: 1, borderColor: 'rgba(94,207,177,0.3)', padding: 8, borderRadius: 20 },
    declineBtn: { backgroundColor: 'rgba(255,59,48,0.15)', borderWidth: 1, borderColor: 'rgba(255,59,48,0.3)', padding: 8, borderRadius: 20 },
    dismissBtn: { padding: 5 },
});