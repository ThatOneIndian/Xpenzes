import { useState, useCallback } from 'react';
import { View, Text, StyleSheet, FlatList, TouchableOpacity, ActivityIndicator, Alert, Modal, TextInput } from 'react-native';
import { useLocalSearchParams, Stack, useFocusEffect, useRouter } from 'expo-router';
import { supabase } from '../../../utils/supabase';
import { useAuthStore } from '../../../utils/authStore';
import Ionicons from '@expo/vector-icons/Ionicons';
import { SafeAreaView } from 'react-native-safe-area-context';

type Member = { id: number; user_id: string; full_name: string; };
type Friend = { id: string; full_name: string; username: string; };

export default function GroupDetailsScreen() {
  const router = useRouter();
  const { id, name } = useLocalSearchParams(); 
  const { session } = useAuthStore();
  
  // --- Group Data State ---
  const [currentGroupName, setCurrentGroupName] = useState((name as string) || '');
  const [groupDescription, setGroupDescription] = useState<string | null>(null);
  const [groupOwner, setGroupOwner] = useState<string>(''); 
  const [members, setMembers] = useState<Member[]>([]);
  const [isLoading, setIsLoading] = useState(true);
  const [expenses, setExpenses] = useState<any[]>([]);
  const [balances, setBalances] = useState<Record<string, number>>({});

// --- SETTLE UP STATE ---
  const [isSettleModalVisible, setIsSettleModalVisible] = useState(false);
  const [settleInputValue, setSettleInputValue] = useState('');
  const [settleData, setSettleData] = useState<{ memberName: string, maxAmount: number, payerId: string, splitUserId: string, isReceiving: boolean } | null>(null);

  // --- Modal States ---
  const [isInviteModalVisible, setInviteModalVisible] = useState(false);
  const [availableFriends, setAvailableFriends] = useState<Friend[]>([]);
  const [isFetchingFriends, setIsFetchingFriends] = useState(false);

  const [isEditModalVisible, setIsEditModalVisible] = useState(false);
  const [editName, setEditName] = useState('');
  const [editDescription, setEditDescription] = useState('');
  const [isUpdating, setIsUpdating] = useState(false);

  // --- SETTLE UP LOGIC ---
  const handleOpenSettle = (member: any, balance: number) => {
    if (member.user_id === session?.user?.id) {
        Alert.alert("That's you!", "Tap on a friend's name to settle up with them.");
        return;
    }

    const amount = Math.abs(balance);
    let payerId, splitUserId, isReceiving;

    if (balance < 0) {
        // They owe money. They are paying YOU.
        payerId = member.user_id;
        splitUserId = session?.user?.id;
        isReceiving = true;
    } else {
        // They are owed money. YOU are paying THEM.
        payerId = session?.user?.id;
        splitUserId = member.user_id;
        isReceiving = false;
    }

    setSettleData({ memberName: member.full_name, maxAmount: amount, payerId: payerId as string, splitUserId: splitUserId as string, isReceiving });
    setSettleInputValue(amount.toFixed(2)); // Default to the full amount
    setIsSettleModalVisible(true);
  };

  const handleConfirmSettle = async () => {
    if (!settleData || !session?.user) return;
    
    // Validate the custom amount!
    const finalAmount = parseFloat(settleInputValue);
    if (isNaN(finalAmount) || finalAmount <= 0) {
        Alert.alert("Invalid Amount", "Please enter a valid payment amount.");
        return;
    }
    if (finalAmount > settleData.maxAmount) {
        Alert.alert("Overpayment", "You cannot settle more than the current balance.");
        return;
    }

    setIsUpdating(true); 

    // 1. Create the payment receipt using the custom amount
    const { data: newExpense, error: expenseError } = await supabase
        .from('expenses')
        .insert([{
            group_id: id,
            paid_by: settleData.payerId,
            description: `💸 Settle Up`,
            amount: finalAmount
        }])
        .select().single();

    // 2. Assign the split to reduce the debt
    if (!expenseError && newExpense) {
        await supabase
            .from('expense_splits')
            .insert([{
                expenses_id: newExpense.id,
                user_id: settleData.splitUserId,
                amount_owed: finalAmount
            }]);

        // 3. Send the Notification!
        const receiverId = settleData.payerId === session.user.id ? settleData.splitUserId : settleData.payerId;
        
        await supabase.from('notifications').insert([{
            user_id: receiverId,           
            sender_id: session.user.id,    
            type: 'settlement',            
            message: `Just settled up $${finalAmount.toFixed(2)} with you in ${currentGroupName}.`
        }]);
    }

    setIsSettleModalVisible(false);
    setIsUpdating(false);
    fetchGroupDetails(); 
  };

  // --- Fetching Logic ---
  const fetchGroupDetails = async () => {
    setIsLoading(true);
    
    const { data: groupData } = await supabase.from('groups').select('name, created_by, description').eq('id', id).single();
    if (groupData) {
        setCurrentGroupName(groupData.name);
        setGroupOwner(groupData.created_by);
        setGroupDescription(groupData.description);
        setEditName(groupData.name);
        setEditDescription(groupData.description || '');
    }

    // THE FIX: Create a temporary array outside the 'if' block so the math engine can see it!
    let currentMembers: any[] = []; 

    const { data: memberData } = await supabase.from('group_members').select(`id, user_id, profiles (full_name)`).eq('group_id', id).eq('status', 'accepted'); 
    if (memberData) {
      currentMembers = memberData.map((item: any) => ({
        id: item.id,
        user_id: item.user_id,
        full_name: item.profiles?.full_name || 'Unknown User',
      }));
      setMembers(currentMembers);
    }

    const { data: expenseData } = await supabase
      .from('expenses')
      .select('*')
      .eq('group_id', id)
      .order('created_at', { ascending: false });
      
    if (expenseData && expenseData.length > 0) {
        setExpenses(expenseData);

        const expenseIds = expenseData.map((e: any) => e.id);
        
        const { data: splitData } = await supabase
            .from('expense_splits')
            .select('*')
            .in('expenses_id', expenseIds);

        const newBalances: Record<string, number> = {};
        
        currentMembers.forEach((m: any) => newBalances[m.user_id] = 0);

        expenseData.forEach((expense: any) => {
            if (newBalances[expense.paid_by] !== undefined) {
                newBalances[expense.paid_by] += Number(expense.amount);
            }
        });

        if (splitData) {
            splitData.forEach((split: any) => {
                if (newBalances[split.user_id] !== undefined) {
                    newBalances[split.user_id] -= Number(split.amount_owed);
                }
            });
        }

        setBalances(newBalances);
    } else {
        setExpenses([]);
        setBalances({});
    }

    setIsLoading(false);
  };

  useFocusEffect(useCallback(() => { fetchGroupDetails(); }, [id]));

  // --- Owner Actions (Edit & Delete) ---
  const handleUpdateGroup = async () => {
    if (!editName.trim()) return Alert.alert("Error", "Group name cannot be empty.");
    setIsUpdating(true);

    const { error } = await supabase
        .from('groups')
        .update({ name: editName.trim(), description: editDescription.trim() })
        .eq('id', id);

    if (error) {
        Alert.alert("Error", "Could not update group.");
    } else {
        setCurrentGroupName(editName.trim());
        setGroupDescription(editDescription.trim());
        setIsEditModalVisible(false);
    }
    setIsUpdating(false);
  };

  const handleDeleteGroup = () => {
    Alert.alert(
        "Delete Group", 
        "Are you sure you want to permanently delete this group? All expenses and receipts will be destroyed. This cannot be undone.", 
        [
            { text: "Cancel", style: "cancel" },
            { 
                text: "Delete", 
                style: "destructive", 
                onPress: async () => {
                    // Because we turned on "Cascade Delete" in Supabase, 
                    // deleting the group instantly wipes out the members, expenses, and splits automatically!
                    const { error } = await supabase.from('groups').delete().eq('id', id);
                    
                    if (error) {
                        Alert.alert("Error", "Could not delete the group.");
                    } else {
                        router.replace('/(app)/(tabs)/groups'); 
                    }
                }
            }
        ]
    );
  };

  const handleRemoveMember = async (linkId: number, memberName: string) => {
    Alert.alert("Remove Member", `Are you sure you want to kick ${memberName} out of the group?`, [
      { text: "Cancel", style: "cancel" },
      { text: "Remove", style: "destructive", onPress: async () => {
          await supabase.from('group_members').delete().eq('id', linkId);
          fetchGroupDetails(); 
      }}
    ]);
  };

// --- Invite Friends Logic ---
  const handleOpenInviteModal = async () => { 
    setInviteModalVisible(true);
    setIsFetchingFriends(true);
    if (!session?.user) return;

    const { data: friendLinks } = await supabase.from('friends').select('friend_id').eq('user_id', session.user.id).eq('status', 'accepted');
    if (!friendLinks || friendLinks.length === 0) { setAvailableFriends([]); setIsFetchingFriends(false); return; }

    const friendIds = friendLinks.map(f => f.friend_id);
    const { data: profiles } = await supabase.from('profiles').select('id, full_name, username').in('id', friendIds);
    
    const { data: allExisting } = await supabase.from('group_members').select('user_id').eq('group_id', id);
    const existingMemberIds = allExisting?.map(m => m.user_id) || [];
    
    const friendsToInvite = profiles?.filter(p => !existingMemberIds.includes(p.id)) || [];
    setAvailableFriends(friendsToInvite);
    setIsFetchingFriends(false);
  };

  const handleInviteFriend = async (friendId: string, friendName: string) => {
    const { error } = await supabase.from('group_members').insert([{ group_id: id, user_id: friendId, status: 'pending' }]);
    if (error) { Alert.alert("Error", `Could not invite ${friendName}.`); } 
    else { Alert.alert("Success", `Invite sent to ${friendName}!`); setInviteModalVisible(false); }
  };

  // --- Renderers ---
  const renderMember = ({ item }: { item: Member }) => {
    const isOwnerLooking = session?.user?.id === groupOwner;
    const isSelf = session?.user?.id === item.user_id;

    return (
      <View style={styles.memberRow}>
        <View style={styles.avatarPlaceholder}>
          <Text style={styles.avatarText}>{item.full_name.charAt(0).toUpperCase()}</Text>
          {isOwnerLooking && !isSelf && (
            <TouchableOpacity style={styles.removeBadge} onPress={() => handleRemoveMember(item.id, item.full_name)}>
              <Ionicons name="close" size={12} color="#fff" />
            </TouchableOpacity>
          )}
        </View>
        <Text style={styles.memberName}>{item.full_name}</Text>
      </View>
    );
  };

  const renderFriend = ({ item }: { item: Friend }) => (
    <View style={styles.friendCard}>
      <View>
        <Text style={styles.friendName}>{item.full_name}</Text>
        <Text style={styles.friendUsername}>@{item.username}</Text>
      </View>
      <TouchableOpacity style={styles.addButton} onPress={() => handleInviteFriend(item.id, item.full_name)}>
        <Text style={styles.addButtonText}>Invite</Text>
      </TouchableOpacity>
    </View>
  );

  return (
    <SafeAreaView style={styles.container}>
      {/* DYNAMIC HEADER WITH EDIT BUTTON */}
      <Stack.Screen 
        options={{ 
            title: currentGroupName,
            headerRight: () => session?.user?.id === groupOwner ? (
                <TouchableOpacity onPress={() => setIsEditModalVisible(true)}>
                    <Text style={styles.headerEditText}>Edit</Text>
                </TouchableOpacity>
            ) : null
        }} 
      />

      {groupDescription ? (
        <View style={styles.descriptionContainer}>
            <Text style={styles.descriptionText}>{groupDescription}</Text>
        </View>
      ) : null}

      <View style={styles.sectionHeader}>
        <Text style={styles.sectionTitle}>Members</Text>
        <TouchableOpacity style={styles.inviteButton} onPress={handleOpenInviteModal}>
          <Ionicons name="person-add" size={18} color="#007AFF" />
          <Text style={styles.inviteText}>Invite</Text>
        </TouchableOpacity>
      </View>

      {isLoading ? ( <ActivityIndicator size="large" color="#007AFF" style={{ marginTop: 20 }} /> ) : (
        <View style={styles.membersListContainer}>
          <FlatList
            data={members}
            renderItem={renderMember}
            keyExtractor={(item) => item.id.toString()}
            horizontal={true}
            showsHorizontalScrollIndicator={false}
            contentContainerStyle={{ paddingHorizontal: 20 }}
          />
        </View>
      )}
{/* NEW: GROUP BALANCES SECTION */}
      <View style={styles.balancesContainer}>
        <Text style={styles.sectionTitle}>Group Balances</Text>
        
        {Object.keys(balances).length === 0 ? (
            <Text style={styles.emptyBalanceText}>No balances yet.</Text>
        ) : (
            members.map((member) => {
                const balance = balances[member.user_id] || 0;
                
                // If they are exactly at $0.00, we don't need to show them!
                if (Math.abs(balance) < 0.01) return null; 

                const isOwed = balance > 0;

                return (
                    <TouchableOpacity 
                        key={`balance-${member.user_id}`} 
                        style={styles.balanceRow}
                        onPress={() => handleOpenSettle(member, balance)}
                    >
                        <View style={styles.balanceUserInfo}>
                            <View style={[styles.tinyAvatar, { backgroundColor: isOwed ? '#34C759' : '#FF3B30' }]}>
                                <Text style={styles.tinyAvatarText}>{member.full_name.charAt(0).toUpperCase()}</Text>
                            </View>
                            <Text style={styles.balanceName}>{member.full_name}</Text>
                        </View>
                        
                        <Text style={[styles.balanceAmount, { color: isOwed ? '#34C759' : '#FF3B30' }]}>
                            {isOwed ? "You're Owed " : 'You Owe '}
                            ${Math.abs(balance).toFixed(2)}
                        </Text>
                    </TouchableOpacity>
                );
            })
        )}
      </View>
      <View style={styles.ledgerSection}>
        <Text style={styles.sectionTitle}>Recent Expenses</Text>
        
        {expenses.length === 0 ? (
            <View style={styles.emptyLedger}>
              <Ionicons name="receipt-outline" size={48} color="#ccc" />
              <Text style={styles.emptyLedgerText}>No expenses yet.</Text>
              <Text style={styles.emptyLedgerSubtext}>Add an expense to get started!</Text>
            </View>
        ) : (
            <FlatList
              data={expenses}
              keyExtractor={(item) => item.id.toString()}
              showsVerticalScrollIndicator={false}
              contentContainerStyle={{ paddingBottom: 100 }} // Gives room for the floating button
              renderItem={({ item }) => {
                // Find the name of the person who paid by matching the ID
                const payer = members.find(m => m.user_id === item.paid_by);
                const payerName = payer ? payer.full_name.split(' ')[0] : 'Someone';

                return (
                  <View style={styles.expenseCard}>
                    <View style={styles.expenseIcon}>
                      <Ionicons name="receipt" size={20} color="#007AFF" />
                    </View>
                    <View style={styles.expenseDetails}>
                      <Text style={styles.expenseTitle}>{item.description}</Text>
                      <Text style={styles.expenseSubtext}>{payerName} paid</Text>
                    </View>
                    <Text style={styles.expenseAmount}>${Number(item.amount).toFixed(2)}</Text>
                  </View>
                );
              }}
            />
        )}
      </View>

      <TouchableOpacity 
        style={styles.addExpenseButton}
        onPress={() => router.push({
          pathname: '/group/add-expense',
          params: { groupId: id }
        })}
      >
        <Ionicons name="add" size={24} color="#fff" />
        <Text style={styles.addExpenseButtonText}>Add Expense</Text>
      </TouchableOpacity>

      {/* --- INVITE MODAL --- */}
      <Modal visible={isInviteModalVisible} animationType="slide" presentationStyle="pageSheet" onRequestClose={() => setInviteModalVisible(false)}>
        <View style={styles.modalContainer}>
          <View style={styles.modalHeader}>
            <Text style={styles.modalTitle}>Invite Friends</Text>
            <TouchableOpacity onPress={() => setInviteModalVisible(false)}><Ionicons name="close-circle" size={28} color="#888" /></TouchableOpacity>
          </View>
          {isFetchingFriends ? ( <ActivityIndicator size="large" color="#007AFF" style={{ marginTop: 40 }} /> ) : (
            <FlatList data={availableFriends} renderItem={renderFriend} keyExtractor={(item) => item.id} contentContainerStyle={{ padding: 20 }} ListEmptyComponent={<Text style={styles.emptyFriendsText}>No friends available to invite.</Text>} />
          )}
        </View>
      </Modal>

      {/* --- EDIT GROUP MODAL --- */}
      <Modal visible={isEditModalVisible} animationType="slide" presentationStyle="pageSheet" onRequestClose={() => setIsEditModalVisible(false)}>
        <View style={styles.modalContainer}>
            <View style={styles.modalHeader}>
                <TouchableOpacity onPress={() => setIsEditModalVisible(false)}>
                    <Text style={{ fontSize: 16, color: '#888' }}>Cancel</Text>
                </TouchableOpacity>
                <Text style={styles.modalTitle}>Edit Group</Text>
                <TouchableOpacity onPress={handleUpdateGroup}>
                    {isUpdating ? <ActivityIndicator size="small" color="#007AFF" /> : <Text style={styles.headerEditText}>Save</Text>}
                </TouchableOpacity>
            </View>

            <View style={{ padding: 20 }}>
                <Text style={styles.label}>Group Name</Text>
                <TextInput style={styles.input} value={editName} onChangeText={setEditName} />

                <Text style={styles.label}>Description</Text>
                <TextInput style={[styles.input, { height: 80 }]} value={editDescription} onChangeText={setEditDescription} multiline />

                {/* Big Red Delete Button */}
                <TouchableOpacity style={styles.deleteButton} onPress={handleDeleteGroup}>
                    <Ionicons name="trash-outline" size={20} color="#fff" />
                    <Text style={styles.deleteButtonText}>Delete Group</Text>
                </TouchableOpacity>
            </View>
        </View>
      </Modal>

     {/* --- SETTLE UP POP-UP --- */}
      <Modal visible={isSettleModalVisible} animationType="fade" transparent={true} onRequestClose={() => setIsSettleModalVisible(false)}>
          <View style={styles.modalOverlay}>
              <View style={styles.settleCard}>
                  <Ionicons name="cash-outline" size={54} color="#34C759" style={{ alignSelf: 'center', marginBottom: 10 }}/>
                  <Text style={styles.settleTitle}>Settle Up</Text>
                  
                  <Text style={styles.settleMessage}>
                      {settleData?.isReceiving 
                          ? `How much did ${settleData?.memberName} pay you?` 
                          : `How much did you pay ${settleData?.memberName}?`}
                  </Text>

                  <View style={styles.settleInputContainer}>
                      <Text style={styles.settleCurrency}>$</Text>
                      <TextInput 
                          style={styles.settleAmountInput}
                          value={settleInputValue}
                          onChangeText={setSettleInputValue}
                          keyboardType="decimal-pad"
                          selectTextOnFocus={true} 
                      />
                  </View>
                  
                  <View style={styles.settleButtons}>
                      <TouchableOpacity style={styles.settleCancelBtn} onPress={() => setIsSettleModalVisible(false)}>
                          <Text style={styles.settleCancelText}>Cancel</Text>
                      </TouchableOpacity>
                      <TouchableOpacity style={styles.settleConfirmBtn} onPress={handleConfirmSettle}>
                          {isUpdating ? <ActivityIndicator color="#fff" /> : <Text style={styles.settleConfirmText}>Confirm</Text>}
                      </TouchableOpacity>
                  </View>
              </View>
          </View>
      </Modal>

    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#f4f4f4' },
  headerEditText: { color: '#007AFF', fontSize: 16, fontWeight: '600' },
  descriptionContainer: { backgroundColor: '#fff', padding: 15, marginHorizontal: 20, marginTop: 15, borderRadius: 10, shadowColor: '#000', shadowOffset: { width: 0, height: 1 }, shadowOpacity: 0.05, shadowRadius: 2, elevation: 2 },
  descriptionText: { fontSize: 15, color: '#555', fontStyle: 'italic', lineHeight: 22 },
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
  modalContainer: { flex: 1, backgroundColor: '#f4f4f4' },
  modalHeader: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', padding: 20, backgroundColor: '#fff', borderBottomWidth: 1, borderBottomColor: '#ddd' },
  modalTitle: { fontSize: 20, fontWeight: 'bold' },
  friendCard: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', backgroundColor: '#fff', padding: 15, borderRadius: 12, marginBottom: 10, shadowColor: '#000', shadowOffset: { width: 0, height: 1 }, shadowOpacity: 0.1, shadowRadius: 2, elevation: 2 },
  friendName: { fontSize: 16, fontWeight: 'bold', color: '#333' },
  friendUsername: { fontSize: 14, color: '#888', marginTop: 2 },
  addButton: { backgroundColor: '#007AFF', paddingVertical: 8, paddingHorizontal: 15, borderRadius: 20 },
  addButtonText: { color: '#fff', fontWeight: 'bold' },
  emptyFriendsText: { textAlign: 'center', color: '#888', marginTop: 40, fontSize: 16, lineHeight: 24 },
  removeBadge: { position: 'absolute', top: -5, right: -5, backgroundColor: '#FF3B30', borderRadius: 10, width: 20, height: 20, justifyContent: 'center', alignItems: 'center', borderWidth: 2, borderColor: '#fff' },
  
  // EDIT FORM STYLES
  label: { fontSize: 16, fontWeight: '600', color: '#333', marginBottom: 8, marginTop: 15 },
  input: { backgroundColor: '#fff', borderWidth: 1, borderColor: '#ccc', borderRadius: 8, padding: 12, fontSize: 16 },
  deleteButton: { backgroundColor: '#FF3B30', flexDirection: 'row', alignItems: 'center', justifyContent: 'center', padding: 15, borderRadius: 8, marginTop: 40 },
  deleteButtonText: { color: '#fff', fontSize: 16, fontWeight: 'bold', marginLeft: 8 },

  expenseCard: { flexDirection: 'row', alignItems: 'center', backgroundColor: '#f9f9f9', padding: 15, borderRadius: 12, marginBottom: 10 },
  expenseIcon: { width: 40, height: 40, borderRadius: 20, backgroundColor: '#e6f0ff', justifyContent: 'center', alignItems: 'center', marginRight: 15 },
  expenseDetails: { flex: 1 },
  expenseTitle: { fontSize: 16, fontWeight: '600', color: '#333' },
  expenseSubtext: { fontSize: 13, color: '#888', marginTop: 2 },
  expenseAmount: { fontSize: 16, fontWeight: 'bold', color: '#333' },
  // BALANCE STYLES
  balancesContainer: { backgroundColor: '#fff', marginHorizontal: 20, marginTop: 15, padding: 15, borderRadius: 12, shadowColor: '#000', shadowOffset: { width: 0, height: 1 }, shadowOpacity: 0.05, shadowRadius: 2, elevation: 2 },
  emptyBalanceText: { color: '#888', fontStyle: 'italic', marginTop: 10 },
  balanceRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginTop: 12, paddingBottom: 12, borderBottomWidth: 1, borderBottomColor: '#f0f0f0' },
  balanceUserInfo: { flexDirection: 'row', alignItems: 'center' },
  tinyAvatar: { width: 28, height: 28, borderRadius: 14, justifyContent: 'center', alignItems: 'center', marginRight: 10 },
  tinyAvatarText: { color: '#fff', fontSize: 12, fontWeight: 'bold' },
  balanceName: { fontSize: 15, fontWeight: '600', color: '#333' },
  balanceAmount: { fontSize: 15, fontWeight: 'bold' },

  // SETTLE UP MODAL STYLES
  modalOverlay: { flex: 1, backgroundColor: 'rgba(0,0,0,0.4)', justifyContent: 'center', alignItems: 'center' },
  settleCard: { width: '80%', backgroundColor: '#fff', borderRadius: 20, padding: 25, shadowColor: '#000', shadowOffset: { width: 0, height: 4 }, shadowOpacity: 0.2, shadowRadius: 10, elevation: 5 },
  settleTitle: { fontSize: 22, fontWeight: 'bold', textAlign: 'center', color: '#333', marginBottom: 10 },
  settleMessage: { fontSize: 16, textAlign: 'center', color: '#555', marginBottom: 25, lineHeight: 22 },
  settleButtons: { flexDirection: 'row', justifyContent: 'space-between', gap: 10 },
  settleCancelBtn: { flex: 1, paddingVertical: 12, backgroundColor: '#f0f0f0', borderRadius: 10, alignItems: 'center' },
  settleCancelText: { fontSize: 16, fontWeight: '600', color: '#555' },
  settleConfirmBtn: { flex: 1, paddingVertical: 12, backgroundColor: '#34C759', borderRadius: 10, alignItems: 'center' },
  settleConfirmText: { fontSize: 16, fontWeight: 'bold', color: '#fff' },
  settleInputContainer: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', backgroundColor: '#f9f9f9', borderWidth: 1, borderColor: '#ccc', borderRadius: 12, paddingHorizontal: 15, paddingVertical: 10, marginBottom: 25 },
  settleCurrency: { fontSize: 24, fontWeight: 'bold', color: '#333', marginRight: 5 },
  settleAmountInput: { fontSize: 28, fontWeight: 'bold', color: '#333', minWidth: 80, textAlign: 'center' },
});