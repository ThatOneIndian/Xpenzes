import { useState, useCallback } from 'react';
import { View, Text, StyleSheet, FlatList, TouchableOpacity, ActivityIndicator, Alert, Modal, TextInput, RefreshControl, Keyboard, TouchableWithoutFeedback, ScrollView } from 'react-native';
import { useLocalSearchParams, Stack, useFocusEffect, useRouter } from 'expo-router';
import { supabase } from '../../../utils/supabase';
import { useAuthStore } from '../../../utils/authStore';
import { Ionicons } from '@expo/vector-icons';
import { SafeAreaView } from 'react-native-safe-area-context';
import Starfield from '../../../components/Starfield';

type Member = { id: number; user_id: string; full_name: string; };
type Friend = { id: string; full_name: string; username: string; };

const CURRENCIES = [
  { code: 'USD', symbol: '$' },
  { code: 'JPY', symbol: '¥' },
  { code: 'EUR', symbol: '€' },
  { code: 'GBP', symbol: '£' },
];

const formatCurrencyDisplay = (amount: number, currencyCode: string) => {
  const code = currencyCode?.toUpperCase() || 'USD';
  let symbol = '$';
  let fractionDigits = 2;

  if (code === 'JPY') {
    symbol = '¥';
    fractionDigits = 0; 
  } else if (code === 'EUR') {
    symbol = '€';
  } else if (code === 'GBP') {
    symbol = '£';
  }

  return `${symbol}${Number(amount).toFixed(fractionDigits)}`;
};

export default function GroupDetailsScreen() {
  const router = useRouter();
  const { id, name } = useLocalSearchParams(); 
  const { session } = useAuthStore();
  
  const [currentGroupName, setCurrentGroupName] = useState((name as string) || '');
  const [groupDescription, setGroupDescription] = useState<string | null>(null);
  const [groupOwner, setGroupOwner] = useState<string>(''); 
  const [members, setMembers] = useState<Member[]>([]);
  const [isLoading, setIsLoading] = useState(true);
  const [expenses, setExpenses] = useState<any[]>([]);
  const [balances, setBalances] = useState<Record<string, Record<string, number>>>({});
  const [isRefreshing, setIsRefreshing] = useState(false);

  const [isSettleModalVisible, setIsSettleModalVisible] = useState(false);
  const [settleInputValue, setSettleInputValue] = useState('');
  const [settleData, setSettleData] = useState<{ memberName: string, maxAmount: number, payerId: string, splitUserId: string, isReceiving: boolean, currencyCode: string } | null>(null);

  const [isInviteModalVisible, setInviteModalVisible] = useState(false);
  const [availableFriends, setAvailableFriends] = useState<Friend[]>([]);
  const [isFetchingFriends, setIsFetchingFriends] = useState(false);

  const [isEditModalVisible, setIsEditModalVisible] = useState(false);
  const [editName, setEditName] = useState('');
  const [editDescription, setEditDescription] = useState('');
  const [isUpdating, setIsUpdating] = useState(false);

  const onRefresh = useCallback(async () => {
      setIsRefreshing(true);
      await fetchGroupDetails();
      setIsRefreshing(false);
  }, [id]);

  const handleOpenSettle = (member: any, balance: number, currencyCode: string) => {
    if (member.user_id === session?.user?.id) {
        Alert.alert("That's you!", "Tap on a friend's name to settle up with them.");
        return;
    }

    const amount = Math.abs(balance);
    let payerId, splitUserId, isReceiving;

    if (balance < 0) {
        payerId = member.user_id;
        splitUserId = session?.user?.id;
        isReceiving = true;
    } else {
        payerId = session?.user?.id;
        splitUserId = member.user_id;
        isReceiving = false;
    }

    setSettleData({ 
        memberName: member.full_name, 
        maxAmount: amount, 
        payerId: payerId as string, 
        splitUserId: splitUserId as string, 
        isReceiving,
        currencyCode
    });
    setSettleInputValue(amount.toFixed(currencyCode === 'JPY' ? 0 : 2)); 
    setIsSettleModalVisible(true);
  };

    const handleConfirmSettle = async () => {
      if (!settleData || !session?.user) return;
      
      const finalAmount = parseFloat(parseFloat(settleInputValue).toFixed(settleData.currencyCode === 'JPY' ? 0 : 2));
      
      if (isNaN(finalAmount) || finalAmount <= 0) {
          Alert.alert("Invalid Amount", "Please enter a valid amount.");
          return;
      }
      
      // Add a tiny buffer (epsilon) to the comparison to handle floating point noise
      if (finalAmount > settleData.maxAmount + 0.01) {
          Alert.alert("Overpayment", "You cannot settle more than the current balance.");
          return;
      }

    setIsUpdating(true); 

    const { data: newExpense, error: expenseError } = await supabase
        .from('expenses')
        .insert([{
            group_id: id,
            paid_by: settleData.payerId,
            description: `💸 Settle Up`,
            amount: finalAmount,
            currency: settleData.currencyCode
        }])
        .select().single();

    if (!expenseError && newExpense) {
        await supabase
            .from('expense_splits')
            .insert([{
                expenses_id: newExpense.id,
                user_id: settleData.splitUserId,
                amount_owed: finalAmount
            }]);

        const receiverId = settleData.payerId === session.user.id ? settleData.splitUserId : settleData.payerId;
        const formattedAmt = formatCurrencyDisplay(finalAmount, settleData.currencyCode);
        
        await supabase.from('notifications').insert([{
            user_id: receiverId,           
            sender_id: session.user.id,    
            type: 'settlement',            
            message: `Just settled up ${formattedAmt} with you in ${currentGroupName}.`
        }]);
    }

    setIsSettleModalVisible(false);
    setIsUpdating(false);
    fetchGroupDetails(); 
  };

  const fetchGroupDetails = async () => {
    if (!isRefreshing) setIsLoading(true);
    
    const { data: groupData } = await supabase.from('groups').select('name, created_by, description').eq('id', id).single();
    if (groupData) {
        setCurrentGroupName(groupData.name);
        setGroupOwner(groupData.created_by);
        setGroupDescription(groupData.description);
        setEditName(groupData.name);
        setEditDescription(groupData.description || '');
    }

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

        const newBalances: Record<string, Record<string, number>> = {};
        
        currentMembers.forEach((m: any) => {
            newBalances[m.user_id] = {};
        });

        expenseData.forEach((expense: any) => {
            const curr = expense.currency || 'USD';
            if (newBalances[expense.paid_by] !== undefined) {
                if (!newBalances[expense.paid_by][curr]) newBalances[expense.paid_by][curr] = 0;
                newBalances[expense.paid_by][curr] += Number(expense.amount);
            }
        });

        if (splitData) {
            splitData.forEach((split: any) => {
                const parentExpense = expenseData.find((e: any) => e.id === split.expenses_id);
                const curr = parentExpense?.currency || 'USD';

                if (newBalances[split.user_id] !== undefined) {
                    if (!newBalances[split.user_id][curr]) newBalances[split.user_id][curr] = 0;
                    newBalances[split.user_id][curr] -= Number(split.amount_owed);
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
        <Text style={styles.memberName} numberOfLines={1}>{item.full_name.split(' ')[0]}</Text>
      </View>
    );
  };

  const renderFriend = ({ item }: { item: Friend }) => (
    <View style={styles.friendCard}>
      <View style={{ flex: 1, paddingRight: 10 }}>
        <Text style={styles.friendName} numberOfLines={1}>{item.full_name}</Text>
        <Text style={styles.friendUsername} numberOfLines={1}>@{item.username}</Text>
      </View>
      <TouchableOpacity style={styles.addButton} onPress={() => handleInviteFriend(item.id, item.full_name)}>
        <Text style={styles.addButtonText}>Invite</Text>
      </TouchableOpacity>
    </View>
  );

  const renderHeader = () => (
    <>
      {groupDescription ? (
        <View style={styles.descriptionContainer}>
            <Text style={styles.descriptionText}>{groupDescription}</Text>
        </View>
      ) : null}

      <View style={styles.sectionHeader}>
        <Text style={styles.sectionTitle}>Members</Text>
        <TouchableOpacity style={styles.inviteButton} onPress={handleOpenInviteModal}>
          <Ionicons name="person-add" size={18} color="#7c9ef8" />
          <Text style={styles.inviteText}>Invite</Text>
        </TouchableOpacity>
      </View>

      {isLoading && !isRefreshing ? ( <ActivityIndicator size="large" color="#7c9ef8" style={{ marginTop: 20 }} /> ) : (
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

      <View style={styles.balancesContainer}>
        <Text style={styles.sectionTitle}>Group Balances</Text>
        
        {Object.keys(balances).length === 0 ? (
            <Text style={styles.emptyBalanceText}>No active debts.</Text>
        ) : (
            members.flatMap((member) => {
                const userBalances = balances[member.user_id] || {};
                const activeCurrencies = Object.keys(userBalances).filter(curr => Math.abs(userBalances[curr]) >= 0.01);
                
                return activeCurrencies.map((curr) => {
                    const balance = userBalances[curr];
                    const isOwed = balance > 0;

                    return (
                        <TouchableOpacity 
                            key={`balance-${member.user_id}-${curr}`} 
                            style={styles.balanceRow}
                            onPress={() => handleOpenSettle(member, balance, curr)}
                        >
                            <View style={styles.balanceUserInfo}>
                                <View style={[styles.tinyAvatar, { backgroundColor: isOwed ? 'rgba(52,199,89,0.15)' : 'rgba(255,59,48,0.15)', borderWidth: 1, borderColor: isOwed ? '#34C759' : '#FF3B30' }]}>
                                    <Text style={[styles.tinyAvatarText, { color: isOwed ? '#34C759' : '#FF3B30' }]}>{member.full_name.charAt(0).toUpperCase()}</Text>
                                </View>
                                <Text style={styles.balanceName} numberOfLines={1} ellipsizeMode="tail">
                                    {member.full_name}
                                </Text>
                            </View>
                            
                            <View style={styles.balanceAmountContainer}>
                                <Text 
                                    style={[styles.balanceAmount, { color: isOwed ? '#34C759' : '#FF3B30' }]}
                                    numberOfLines={1}
                                    adjustsFontSizeToFit
                                    minimumFontScale={0.75}
                                >
                                    {member.user_id === session?.user?.id 
                                        ? (isOwed ? "You're owed " : 'You owe ')
                                        : (isOwed ? "Is owed " : 'Owes ')}
                                    {formatCurrencyDisplay(Math.abs(balance), curr)}
                                </Text>
                            </View>
                        </TouchableOpacity>
                    );
                });
            })
        )}
      </View>
      <Text style={[styles.sectionTitle, {marginLeft: 20, marginTop: 25, marginBottom: 10}]}>Recent Expenses</Text>
    </>
  );

  return (
    <SafeAreaView style={styles.container}>
      <Starfield />
      <Stack.Screen 
        options={{ 
            title: currentGroupName,
            headerStyle: { backgroundColor: '#0b0c1a' },
            headerTintColor: '#ffffff',
            headerTitleStyle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 24 },
            headerRight: () => session?.user?.id === groupOwner ? (
                <TouchableOpacity onPress={() => setIsEditModalVisible(true)}>
                    <Text style={styles.headerEditText}>Edit</Text>
                </TouchableOpacity>
            ) : null
        }} 
      />

      <View style={[styles.ledgerSection, { marginTop: 0, borderTopLeftRadius: 0, borderTopRightRadius: 0, borderWidth: 0 }]}>
        <FlatList
          data={expenses}
          keyExtractor={(item) => item.id.toString()}
          showsVerticalScrollIndicator={false}
          contentContainerStyle={{ paddingBottom: 110 }}
          ListHeaderComponent={renderHeader}
          ListEmptyComponent={
            <View style={styles.emptyLedger}>
              <Ionicons name="receipt-outline" size={48} color="rgba(255,255,255,0.2)" />
              <Text style={styles.emptyLedgerText}>No expenses yet.</Text>
              <Text style={styles.emptyLedgerSubtext}>Add an expense to get started!</Text>
            </View>
          }
          refreshControl={
              <RefreshControl refreshing={isRefreshing} onRefresh={onRefresh} tintColor="#7c9ef8" colors={['#7c9ef8']} progressBackgroundColor="#12132a" />
          }
          renderItem={({ item }) => {
            const payer = members.find(m => m.user_id === item.paid_by);
            const payerName = payer ? payer.full_name.split(' ')[0] : 'Someone';

            return (
              <View style={styles.expenseCard}>
                <View style={styles.expenseIcon}>
                  <Ionicons name="receipt" size={20} color="#7c9ef8" />
                </View>
                <View style={styles.expenseDetails}>
                  <Text style={styles.expenseTitle} numberOfLines={1}>{item.description}</Text>
                  <Text style={styles.expenseSubtext}>{payerName} paid</Text>
                </View>
                <Text style={styles.expenseAmount}>
                    {formatCurrencyDisplay(item.amount, item.currency)}
                </Text>
              </View>
            );
          }}
        />
      </View>

      <TouchableOpacity 
        style={styles.addExpenseButton}
        onPress={() => router.push({ pathname: '/group/add-expense', params: { groupId: id } })}
      >
        <Ionicons name="add" size={24} color="#0b0c1a" />
        <Text style={styles.addExpenseButtonText}>Add Expense</Text>
      </TouchableOpacity>

      <Modal visible={isInviteModalVisible} animationType="slide" presentationStyle="pageSheet" onRequestClose={() => setInviteModalVisible(false)}>
        <View style={styles.modalContainer}>
          <View style={styles.modalHeader}>
            <Text style={styles.modalTitle}>Invite Friends</Text>
            <TouchableOpacity onPress={() => setInviteModalVisible(false)}><Ionicons name="close-circle" size={28} color="#888" /></TouchableOpacity>
          </View>
          {isFetchingFriends ? ( <ActivityIndicator size="large" color="#7c9ef8" style={{ marginTop: 40 }} /> ) : (
            <FlatList data={availableFriends} renderItem={renderFriend} keyExtractor={(item) => item.id} contentContainerStyle={{ padding: 20 }} ListEmptyComponent={<Text style={styles.emptyFriendsText}>No friends available to invite.</Text>} />
          )}
        </View>
      </Modal>

      <Modal visible={isEditModalVisible} animationType="slide" presentationStyle="pageSheet" onRequestClose={() => setIsEditModalVisible(false)}>
        {/* DISMISS KEYBOARD FIX FOR EDIT MODAL */}
        <TouchableWithoutFeedback onPress={Keyboard.dismiss} accessible={false}>
            <View style={styles.modalContainer}>
                <View style={styles.modalHeader}>
                    <TouchableOpacity onPress={() => setIsEditModalVisible(false)}>
                        <Text style={{ fontSize: 16, color: '#888' }}>Cancel</Text>
                    </TouchableOpacity>
                    <Text style={styles.modalTitle}>Edit Group</Text>
                    <TouchableOpacity onPress={handleUpdateGroup}>
                        {isUpdating ? <ActivityIndicator size="small" color="#7c9ef8" /> : <Text style={styles.headerEditText}>Save</Text>}
                    </TouchableOpacity>
                </View>

                {/* KEYBOARD SCROLL FIX */}
                <ScrollView keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false} contentContainerStyle={{ padding: 20 }}>
                    <Text style={styles.label}>Group Name</Text>
                    <TextInput style={styles.input} value={editName} onChangeText={setEditName} />
                    <Text style={styles.label}>Description</Text>
                    <TextInput style={[styles.input, { height: 80 }]} value={editDescription} onChangeText={setEditDescription} multiline />

                    <TouchableOpacity style={styles.deleteButton} onPress={handleDeleteGroup}>
                        <Ionicons name="trash-outline" size={20} color="#fff" />
                        <Text style={styles.deleteButtonText}>Delete Group</Text>
                    </TouchableOpacity>
                </ScrollView>
            </View>
        </TouchableWithoutFeedback>
      </Modal>

      <Modal visible={isSettleModalVisible} animationType="fade" transparent={true} onRequestClose={() => setIsSettleModalVisible(false)}>
          {/* DISMISS KEYBOARD FIX FOR SETTLE UP MODAL */}
          <TouchableOpacity 
            style={styles.modalOverlay} 
            activeOpacity={1} 
            onPress={Keyboard.dismiss}
          >
              <TouchableWithoutFeedback>
                  <View style={styles.settleCard}>
                      <Ionicons name="cash-outline" size={54} color="#34C759" style={{ alignSelf: 'center', marginBottom: 10 }}/>
                      <Text style={styles.settleTitle}>Settle Up</Text>
                      
                      <Text style={styles.settleMessage}>
                          {settleData?.isReceiving 
                              ? `How much did ${settleData?.memberName} pay you?` 
                              : `How much did you pay ${settleData?.memberName}?`}
                      </Text>

                      <View style={styles.settleInputContainer}>
                          <Text style={styles.settleCurrency}>
                              {CURRENCIES.find(c => c.code === settleData?.currencyCode)?.symbol || '$'}
                          </Text>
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
                              {isUpdating ? <ActivityIndicator color="#0b0c1a" /> : <Text style={styles.settleConfirmText}>Confirm</Text>}
                          </TouchableOpacity>
                      </View>
                  </View>
              </TouchableWithoutFeedback>
          </TouchableOpacity>
      </Modal>

    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  headerEditText: { fontFamily: 'Outfit_500Medium', color: '#7c9ef8', fontSize: 16 },
  
  descriptionContainer: { backgroundColor: '#12132a', padding: 15, marginHorizontal: 20, marginTop: 15, borderRadius: 12, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' },
  descriptionText: { fontFamily: 'Outfit_300Light', fontSize: 15, color: 'rgba(255,255,255,0.65)', fontStyle: 'italic', lineHeight: 22 },
  
  sectionHeader: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', paddingHorizontal: 20, paddingTop: 25, paddingBottom: 10 },
  sectionTitle: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,255,255,0.38)', textTransform: 'uppercase', letterSpacing: 1.5 },
  
  inviteButton: { flexDirection: 'row', alignItems: 'center', backgroundColor: 'rgba(124,158,248,0.1)', paddingHorizontal: 12, paddingVertical: 6, borderRadius: 20, borderWidth: 1, borderColor: 'rgba(124,158,248,0.2)' },
  inviteText: { fontFamily: 'Outfit_500Medium', color: '#7c9ef8', marginLeft: 4 },
  
  membersListContainer: { height: 95 },
  memberRow: { alignItems: 'center', marginRight: 15, width: 70, paddingTop: 8 },
  avatarPlaceholder: { width: 50, height: 50, borderRadius: 25, backgroundColor: 'rgba(124,158,248,0.15)', borderWidth: 1, borderColor: 'rgba(124,158,248,0.3)', justifyContent: 'center', alignItems: 'center', marginBottom: 5 },
  avatarText: { fontFamily: 'Outfit_600SemiBold', color: '#7c9ef8', fontSize: 20 },
  memberName: { fontFamily: 'Outfit_400Regular', fontSize: 12, color: 'rgba(255,255,255,0.65)', textAlign: 'center' },
  removeBadge: { position: 'absolute', top: -5, right: -5, backgroundColor: '#FF3B30', borderRadius: 10, width: 20, height: 20, justifyContent: 'center', alignItems: 'center', borderWidth: 2, borderColor: '#12132a' },
  
  ledgerSection: { flex: 1, backgroundColor: '#12132a', marginTop: 10, borderTopLeftRadius: 24, borderTopRightRadius: 24, padding: 20, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' },
  emptyLedger: { flex: 1, justifyContent: 'center', alignItems: 'center', paddingTop: 40 },
  emptyLedgerText: { fontFamily: 'Outfit_500Medium', fontSize: 18, color: 'rgba(255,255,255,0.65)', marginTop: 10 },
  emptyLedgerSubtext: { fontFamily: 'Outfit_300Light', fontSize: 14, color: 'rgba(255,255,255,0.38)', marginTop: 5 },
  
  addExpenseButton: { position: 'absolute', bottom: 30, alignSelf: 'center', backgroundColor: '#7c9ef8', flexDirection: 'row', alignItems: 'center', paddingVertical: 16, paddingHorizontal: 32, borderRadius: 30, shadowColor: '#7c9ef8', shadowOffset: { width: 0, height: 4 }, shadowOpacity: 0.3, shadowRadius: 8, elevation: 8 },
  addExpenseButtonText: { fontFamily: 'Outfit_600SemiBold', color: '#0b0c1a', fontSize: 16, marginLeft: 8 },
  
  balancesContainer: { backgroundColor: '#12132a', marginHorizontal: 1, marginTop: 15, padding: 15, borderRadius: 16, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' },
  emptyBalanceText: { fontFamily: 'Outfit_300Light', color: 'rgba(255,255,255,0.38)', fontStyle: 'italic', marginTop: 10 },
  balanceRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginTop: 12, paddingBottom: 12, borderBottomWidth: 1, borderBottomColor: 'rgba(255,255,255,0.05)' },
  balanceUserInfo: { flexDirection: 'row', alignItems: 'center', flex: 1, marginRight: 10 },
  tinyAvatar: { width: 28, height: 28, borderRadius: 14, justifyContent: 'center', alignItems: 'center', marginRight: 10 },
  tinyAvatarText: { fontFamily: 'Outfit_600SemiBold', fontSize: 12 },
  balanceName: { fontFamily: 'Outfit_500Medium', fontSize: 15, color: '#ffffff', flexShrink: 1 },
  balanceAmountContainer: { alignItems: 'flex-end', justifyContent: 'center', minWidth: 120, marginLeft: 5 },
  balanceAmount: { fontFamily: 'Outfit_600SemiBold', fontSize: 15, textAlign: 'right' },
  
  expenseCard: { flexDirection: 'row', alignItems: 'center', backgroundColor: 'rgba(255,255,255,0.03)', padding: 15, borderRadius: 16, marginBottom: 10, borderWidth: 1, borderColor: 'rgba(255,255,255,0.05)' },
  expenseIcon: { width: 40, height: 40, borderRadius: 20, backgroundColor: 'rgba(124,158,248,0.1)', justifyContent: 'center', alignItems: 'center', marginRight: 15 },
  expenseDetails: { flex: 1, paddingRight: 10 },
  expenseTitle: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
  expenseSubtext: { fontFamily: 'Outfit_300Light', fontSize: 13, color: 'rgba(255,255,255,0.65)', marginTop: 2 },
  expenseAmount: { fontFamily: 'Outfit_600SemiBold', fontSize: 16, color: '#ffffff' },

  modalContainer: { flex: 1, backgroundColor: '#0b0c1a' },
  modalHeader: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', padding: 20, backgroundColor: '#12132a', borderBottomWidth: 1, borderBottomColor: 'rgba(255,255,255,0.07)' },
  modalTitle: { fontFamily: 'Outfit_600SemiBold', fontSize: 18, color: '#ffffff' },
  friendCard: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', backgroundColor: '#12132a', padding: 15, borderRadius: 12, marginBottom: 10, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' },
  friendName: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
  friendUsername: { fontFamily: 'Outfit_300Light', fontSize: 14, color: 'rgba(255,255,255,0.65)', marginTop: 2 },
  addButton: { backgroundColor: 'rgba(124,158,248,0.15)', paddingVertical: 8, paddingHorizontal: 15, borderRadius: 20, borderWidth: 1, borderColor: 'rgba(124,158,248,0.3)' },
  addButtonText: { fontFamily: 'Outfit_600SemiBold', color: '#7c9ef8' },
  emptyFriendsText: { fontFamily: 'Outfit_300Light', textAlign: 'center', color: 'rgba(255,255,255,0.38)', marginTop: 40, fontSize: 16, lineHeight: 24 },
  
  label: { fontFamily: 'Outfit_600SemiBold', fontSize: 16, color: 'rgba(255,255,255,0.65)', marginBottom: 8, marginTop: 15 },
  input: { fontFamily: 'Outfit_400Regular', backgroundColor: 'rgba(255,255,255,0.05)', color: '#ffffff', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)', borderRadius: 12, padding: 12, fontSize: 16 },
  deleteButton: { backgroundColor: 'rgba(255,59,48,0.15)', borderWidth: 1, borderColor: 'rgba(255,59,48,0.3)', flexDirection: 'row', alignItems: 'center', justifyContent: 'center', padding: 15, borderRadius: 12, marginTop: 40 },
  deleteButtonText: { fontFamily: 'Outfit_600SemiBold', color: '#FF3B30', fontSize: 16, marginLeft: 8 },

  modalOverlay: { flex: 1, backgroundColor: 'rgba(11,12,26,0.8)', justifyContent: 'center', alignItems: 'center' },
  settleCard: { width: '80%', backgroundColor: '#12132a', borderRadius: 24, padding: 25, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)', shadowColor: '#000', shadowOffset: { width: 0, height: 8 }, shadowOpacity: 0.5, shadowRadius: 20, elevation: 10 },
  settleTitle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 28, textAlign: 'center', color: '#ffffff', marginBottom: 10 },
  settleMessage: { fontFamily: 'Outfit_300Light', fontSize: 16, textAlign: 'center', color: 'rgba(255,255,255,0.65)', marginBottom: 25, lineHeight: 22 },
  settleButtons: { flexDirection: 'row', justifyContent: 'space-between', gap: 10 },
  settleCancelBtn: { flex: 1, paddingVertical: 14, backgroundColor: 'rgba(255,255,255,0.05)', borderRadius: 12, alignItems: 'center', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)' },
  settleCancelText: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
  settleConfirmBtn: { flex: 1, paddingVertical: 14, backgroundColor: '#34C759', borderRadius: 12, alignItems: 'center' },
  settleConfirmText: { fontFamily: 'Outfit_600SemiBold', fontSize: 16, color: '#0b0c1a' },
  settleInputContainer: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', backgroundColor: 'rgba(255,255,255,0.03)', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)', borderRadius: 16, paddingHorizontal: 15, paddingVertical: 15, marginBottom: 25 },
  settleCurrency: { fontFamily: 'Outfit_600SemiBold', fontSize: 28, color: 'rgba(255,255,255,0.38)', marginRight: 5 },
  settleAmountInput: { fontFamily: 'Outfit_600SemiBold', fontSize: 32, color: '#ffffff', minWidth: 80, textAlign: 'center' },
});