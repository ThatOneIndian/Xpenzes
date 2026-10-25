import { useState, useCallback, useEffect, useRef, useMemo } from 'react';
import { View, Text, StyleSheet, FlatList, TouchableOpacity, ActivityIndicator, Alert, Modal, TextInput, RefreshControl, Keyboard, TouchableWithoutFeedback, ScrollView, Image, Share } from 'react-native';
import { useLocalSearchParams, Stack, useFocusEffect, useRouter } from 'expo-router';
import AsyncStorage from '@react-native-async-storage/async-storage';
import { File, Paths } from 'expo-file-system';
import * as Sharing from 'expo-sharing';
import * as Clipboard from 'expo-clipboard';
import QRCode from 'react-native-qrcode-svg';
import { supabase } from '../../../utils/supabase';
import { useAuthStore } from '../../../utils/authStore';
import { usePrefsStore } from '../../../utils/prefsStore';
import { currencySymbol, currencyDecimals, formatMoney, getExpenseRate } from '../../../utils/currency';
import { CATEGORIES, getCategory } from '../../../utils/categories';
import { getReceiptPhotoUrl, removeReceiptPhotos } from '../../../utils/receiptStorage';
import { buildInviteUrl } from '../../../utils/invite';
import { toCsv } from '../../../utils/csv';
import { Ionicons } from '@expo/vector-icons';
import { SafeAreaView } from 'react-native-safe-area-context';
import Starfield from '../../../components/Starfield';

type Member = { id: number; user_id: string; full_name: string; };
type Friend = { id: string; full_name: string; username: string; };
type RecurringExpense = { id: number; description: string; amount: number; currency: string; frequency: 'weekly' | 'monthly'; next_run: string; paid_by: string; };

type CurrencyBreakdown = Record<string, number>;

type DebtRelation = {
  id: string;
  debtorId: string;
  debtorName: string;
  creditorId: string;
  creditorName: string;
  amountUSD: number;
  breakdown: CurrencyBreakdown; // <-- Tracks distinct original currency totals
};

export default function GroupDetailsScreen() {
  const router = useRouter();
  const { id: rawGroupId, name } = useLocalSearchParams<{ id: string; name: string }>();
  const groupId = Array.isArray(rawGroupId) ? rawGroupId[0] : rawGroupId;
  const { session } = useAuthStore();
  const { homeCurrency, homeRateToUSD } = usePrefsStore();
  const toHome = (usd: number) => usd / (homeRateToUSD || 1);

  // --- CORE SYSTEM STATE ---
  const [currentGroupName, setCurrentGroupName] = useState(name || '');
  const [groupDescription, setGroupDescription] = useState<string | null>(null);
  const [groupOwner, setGroupOwner] = useState<string>('');
  const [isDirect, setIsDirect] = useState(false);
  const [inviteCode, setInviteCode] = useState<string | null>(null);
  const [recurring, setRecurring] = useState<RecurringExpense[]>([]);

  // --- SEARCH / FILTER / EXTRAS ---
  const [searchQuery, setSearchQuery] = useState('');
  const [categoryFilter, setCategoryFilter] = useState<string | null>(null);
  const [remindedDebtIds, setRemindedDebtIds] = useState<string[]>([]);
  const [receiptPhotoUrl, setReceiptPhotoUrl] = useState<string | null>(null);
  const [isLoadingReceipt, setIsLoadingReceipt] = useState(false);
  const [isExporting, setIsExporting] = useState(false);
  const [members, setMembers] = useState<Member[]>([]);
  const [expenses, setExpenses] = useState<any[]>([]);
  const [allSplits, setAllSplits] = useState<any[]>([]);
  const [simplifiedDebts, setSimplifiedDebts] = useState<DebtRelation[]>([]);
  const [isLoading, setIsLoading] = useState(true);
  const [isRefreshing, setIsRefreshing] = useState(false);

  // --- MODALS STATE ---
  const [isSettleModalVisible, setIsSettleModalVisible] = useState(false);
  const [settleInputValue, setSettleInputValue] = useState('');
  const [settleData, setSettleData] = useState<DebtRelation | null>(null);
  const [isInviteModalVisible, setInviteModalVisible] = useState(false);
  const [availableFriends, setAvailableFriends] = useState<Friend[]>([]);
  const [isFetchingFriends, setIsFetchingFriends] = useState(false);
  const [isEditModalVisible, setIsEditModalVisible] = useState(false);
  const [editName, setEditName] = useState('');
  const [editDescription, setEditDescription] = useState('');
  const [isUpdating, setIsUpdating] = useState(false);
  const [selectedExpense, setSelectedExpense] = useState<any | null>(null);
  const [isDeletingExpense, setIsDeletingExpense] = useState(false);

  const onRefresh = useCallback(async () => {
      setIsRefreshing(true);
      await fetchGroupDetails();
      setIsRefreshing(false);
  }, [groupId]);

  const handleOpenSettle = (debt: DebtRelation) => {
    const currentUserId = session?.user?.id;

    if (currentUserId !== debt.debtorId && currentUserId !== debt.creditorId) {
        Alert.alert("Permission Denied", "Outside parties do not have clearance to settle this balance.");
        return;
    }

    setSettleData(debt);
    // Settle in the user's home currency
    setSettleInputValue(toHome(debt.amountUSD).toFixed(currencyDecimals(homeCurrency)));
    setIsSettleModalVisible(true);
  };

  const handleConfirmSettle = async () => {
    if (!settleData || !session?.user) return;

    const homeDecimals = currencyDecimals(homeCurrency);
    const finalAmount = parseFloat(parseFloat(settleInputValue).toFixed(homeDecimals));

    if (isNaN(finalAmount) || finalAmount <= 0) {
        Alert.alert("Invalid Amount", "Please enter a valid numeric value.");
        return;
    }

    // Allow one unit of rounding (one cent, or one yen) over the debt
    const roundingToleranceUSD = Math.max(0.01, homeRateToUSD / Math.pow(10, homeDecimals));
    if (finalAmount * homeRateToUSD > settleData.amountUSD + roundingToleranceUSD) {
        Alert.alert("Overpayment Error", "You cannot settle more than the current verified debt line.");
        return;
    }

    setIsUpdating(true);

    // Save the settlement expense and its split in one transaction (all or nothing)
    const { error: saveError } = await supabase.rpc('create_expense_with_splits', {
        p_expense: {
            group_id: groupId,
            paid_by: settleData.debtorId,
            description: `💸 Settle: ${settleData.debtorName} ➔ ${settleData.creditorName}`,
            amount: finalAmount,
            currency: homeCurrency,
            exchange_rate_to_usd: homeRateToUSD,
            category: 'settlement'
        },
        p_splits: [{ user_id: settleData.creditorId, amount_owed: finalAmount }]
    });

    if (saveError) {
        console.error("Settlement failure:", saveError);
        setIsUpdating(false);
        // Keep the modal open so the user can retry
        Alert.alert("Settlement Failed", saveError.message || "Could not record the payment. Please try again.");
        return;
    }

    const receiverId = settleData.debtorId === session.user.id ? settleData.creditorId : settleData.debtorId;

    // The payment is already saved; a failed notification shouldn't undo it
    const { error: notifError } = await supabase.from('notifications').insert([{
        user_id: receiverId,
        sender_id: session.user.id,
        type: 'settlement',
        message: `Just posted a settlement payment of ${formatMoney(finalAmount, homeCurrency)} with you in ${displayGroupName}.`
    }]);
    if (notifError) {
        console.warn("Settlement saved, but notification failed:", notifError);
    }

    setIsSettleModalVisible(false);
    setIsUpdating(false);
    fetchGroupDetails();
  };

  // Sends the person who owes you a nudge (push + notification)
  const handleRemind = async (debt: DebtRelation) => {
    if (!session?.user) return;
    const myName = members.find(m => m.user_id === session.user.id)?.full_name.split(' ')[0] || 'A friend';
    const { error } = await supabase.from('notifications').insert([{
      user_id: debt.debtorId,
      sender_id: session.user.id,
      type: 'reminder',
      message: `${myName} sent a friendly reminder: you owe ${formatMoney(toHome(debt.amountUSD), homeCurrency)} in ${displayGroupName}.`
    }]);
    if (error) {
      Alert.alert("Couldn't Send", "The reminder could not be sent. Please try again.");
      return;
    }
    setRemindedDebtIds(prev => [...prev, debt.id]);
    Alert.alert("Reminder Sent", `${debt.debtorName.split(' ')[0]} has been reminded.`);
  };

  // Maps an active currency breakdown map row into a cleanly joined text line item helper string
  const compileFormulaString = (breakdown: CurrencyBreakdown) => {
    const segments = Object.entries(breakdown)
      .filter(([currCode, amt]) => Math.abs(amt) >= (currCode === 'JPY' ? 1 : 0.01))
      .map(([currCode, amt]) => `${formatMoney(amt, currCode)} ${currCode}`);
    return segments.join(' + ');
  };

  // Direct (1-on-1) groups are named after the other person
  const otherMember = members.find(m => m.user_id !== session?.user?.id);
  const displayGroupName = isDirect ? `You & ${otherMember?.full_name.split(' ')[0] || 'Friend'}` : currentGroupName;

  const fetchGroupDetails = async (silent = false) => {
    if (!session?.user || !groupId) return;
    if (!silent && !isRefreshing) setIsLoading(true);

    const { data: groupData } = await supabase.from('groups').select('name, created_by, description, is_direct, invite_code').eq('id', groupId).single();
    if (groupData) {
        setCurrentGroupName(groupData.name);
        setGroupOwner(groupData.created_by);
        setGroupDescription(groupData.description);
        setIsDirect(!!groupData.is_direct);
        setInviteCode(groupData.invite_code || null);
        setEditName(groupData.name);
        setEditDescription(groupData.description || '');
    }

    const { data: recurringData } = await supabase
      .from('recurring_expenses')
      .select('id, description, amount, currency, frequency, next_run, paid_by')
      .eq('group_id', groupId)
      .order('next_run', { ascending: true });
    setRecurring((recurringData as RecurringExpense[]) || []);

    const { data: memberData } = await supabase.from('group_members').select(`id, user_id, profiles (full_name)`).eq('group_id', groupId).eq('status', 'accepted'); 
    const formattedMembers = memberData?.map((item: any) => {
      const profObj = Array.isArray(item.profiles) ? item.profiles[0] : item.profiles;
      return {
        id: item.id,
        user_id: item.user_id,
        full_name: profObj?.full_name || 'Unknown User',
      };
    }) || [];
    setMembers(formattedMembers);

    const { data: expenseData } = await supabase
      .from('expenses')
      .select('*')
      .eq('group_id', groupId)
      .order('created_at', { ascending: false });
      
    if (expenseData && expenseData.length > 0) {
        setExpenses(expenseData);
        const expenseIds = expenseData.map((e: any) => e.id);
        
        const { data: splitData } = await supabase.from('expense_splits').select('*').in('expenses_id', expenseIds);
        setAllSplits(splitData || []);

        // Map containing individual currency matrix trackers alongside the master USD translation layer
        const netOwedMatrix: Record<string, Record<string, { totalUSD: number, currencies: CurrencyBreakdown }>> = {};
        
        formattedMembers.forEach(m1 => {
            netOwedMatrix[m1.user_id] = {};
            formattedMembers.forEach(m2 => {
              netOwedMatrix[m1.user_id][m2.user_id] = { totalUSD: 0, currencies: {} };
            });
        });

        if (splitData) {
            splitData.forEach((split: any) => {
                const parentExpense = expenseData.find((e: any) => e.id === split.expenses_id);
                if (!parentExpense) return;

                const debtor = split.user_id;
                const creditor = parentExpense.paid_by;
                const origCurrency = parentExpense.currency || 'USD';
                const rate = getExpenseRate(parentExpense);
                
                const splitAmountOrig = Number(split.amount_owed);
                const amountUSD = splitAmountOrig * rate;

                if (debtor !== creditor && netOwedMatrix[debtor]?.[creditor]) {
                    netOwedMatrix[debtor][creditor].totalUSD += amountUSD;
                    if (!netOwedMatrix[debtor][creditor].currencies[origCurrency]) {
                      netOwedMatrix[debtor][creditor].currencies[origCurrency] = 0;
                    }
                    netOwedMatrix[debtor][creditor].currencies[origCurrency] += splitAmountOrig;
                }
            });
        }

        const relationships: DebtRelation[] = [];
        const memberIds = formattedMembers.map(m => m.user_id);

        for (let i = 0; i < memberIds.length; i++) {
          for (let j = i + 1; j < memberIds.length; j++) {
            const p1 = memberIds[i];
            const p2 = memberIds[j];

            const p1OwesP2USD = netOwedMatrix[p1]?.[p2]?.totalUSD || 0;
            const p2OwesP1USD = netOwedMatrix[p2]?.[p1]?.totalUSD || 0;

            const p1Name = formattedMembers.find(m => m.user_id === p1)?.full_name || 'Someone';
            const p2Name = formattedMembers.find(m => m.user_id === p2)?.full_name || 'Someone';

            if (p1OwesP2USD > p2OwesP1USD) {
              const finalDiffUSD = p1OwesP2USD - p2OwesP1USD;
              if (finalDiffUSD > 0.01) {
                // Compile combined multi-currency net ledger breakdown values
                const combinedBreakdown: CurrencyBreakdown = {};
                Object.entries(netOwedMatrix[p1][p2].currencies).forEach(([c, val]) => {
                  combinedBreakdown[c] = (combinedBreakdown[c] || 0) + val;
                });
                Object.entries(netOwedMatrix[p2][p1].currencies).forEach(([c, val]) => {
                  combinedBreakdown[c] = (combinedBreakdown[c] || 0) - val;
                });

                relationships.push({
                  id: `${p1}-${p2}`,
                  debtorId: p1,
                  debtorName: p1Name,
                  creditorId: p2,
                  creditorName: p2Name,
                  amountUSD: Number(finalDiffUSD.toFixed(2)),
                  breakdown: combinedBreakdown
                });
              }
            } else if (p2OwesP1USD > p1OwesP2USD) {
              const finalDiffUSD = p2OwesP1USD - p1OwesP2USD;
              if (finalDiffUSD > 0.01) {
                const combinedBreakdown: CurrencyBreakdown = {};
                Object.entries(netOwedMatrix[p2][p1].currencies).forEach(([c, val]) => {
                  combinedBreakdown[c] = (combinedBreakdown[c] || 0) + val;
                });
                Object.entries(netOwedMatrix[p1][p2].currencies).forEach(([c, val]) => {
                  combinedBreakdown[c] = (combinedBreakdown[c] || 0) - val;
                });

                relationships.push({
                  id: `${p2}-${p1}`,
                  debtorId: p2,
                  debtorName: p2Name,
                  creditorId: p1,
                  creditorName: p1Name,
                  amountUSD: Number(finalDiffUSD.toFixed(2)),
                  breakdown: combinedBreakdown
                });
              }
            }
          }
        }
        setSimplifiedDebts(relationships);
    } else {
        setExpenses([]);
        setAllSplits([]);
        setSimplifiedDebts([]);
    }
    setIsLoading(false);
  };

  useFocusEffect(useCallback(() => { fetchGroupDetails(); }, [groupId]));

  // --- LIVE UPDATES: refresh quietly when anyone changes this group's expenses or members ---
  const fetchRef = useRef(fetchGroupDetails);
  fetchRef.current = fetchGroupDetails;
  const expenseIdsRef = useRef<number[]>([]);
  expenseIdsRef.current = expenses.map((e: any) => e.id);

  useEffect(() => {
    if (!groupId) return;
    let timer: ReturnType<typeof setTimeout> | null = null;
    // Several rows change at once (expense + splits), so batch them into one refresh
    const refreshSoon = () => {
      if (timer) clearTimeout(timer);
      timer = setTimeout(() => fetchRef.current(true), 400);
    };

    const channel = supabase
      .channel(`group-${groupId}`)
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'expenses', filter: `group_id=eq.${groupId}` }, refreshSoon)
      .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'expenses', filter: `group_id=eq.${groupId}` }, refreshSoon)
      // Deletes can't be filtered by group, so check whether the row was one of ours
      .on('postgres_changes', { event: 'DELETE', schema: 'public', table: 'expenses' }, (payload: any) => {
        if (expenseIdsRef.current.includes(payload.old?.id)) refreshSoon();
      })
      .on('postgres_changes', { event: '*', schema: 'public', table: 'group_members', filter: `group_id=eq.${groupId}` }, refreshSoon)
      .subscribe();

    return () => {
      if (timer) clearTimeout(timer);
      supabase.removeChannel(channel);
    };
  }, [groupId]);

  const handleUpdateGroup = async () => {
    if (!editName.trim()) return Alert.alert("Error", "Group name cannot be empty.");
    setIsUpdating(true);

    const { error } = await supabase
        .from('groups')
        .update({ name: editName.trim(), description: editDescription.trim() })
        .eq('id', groupId);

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
                    setIsUpdating(true);
                    try {
                        // Deletes the group and everything in it in one transaction (all or nothing)
                        const { data: receiptPaths, error } = await supabase.rpc('delete_group', { p_group_id: groupId });
                        if (error) {
                            Alert.alert("Error", error.message || "Could not delete the group.");
                            setIsUpdating(false);
                            return;
                        }
                        removeReceiptPhotos((receiptPaths as string[]) || []);

                        // Clean up local draft and pinned group entry
                        await AsyncStorage.removeItem(`@expense_draft_${groupId}`);
                        if (session?.user?.id) {
                            const pinKey = `@pinned_groups_${session.user.id}`;
                            const storedPins = await AsyncStorage.getItem(pinKey);
                            if (storedPins) {
                                const parsedPins: string[] = JSON.parse(storedPins);
                                const filteredPins = parsedPins.filter(id => id !== String(groupId));
                                await AsyncStorage.setItem(pinKey, JSON.stringify(filteredPins));
                            }
                        }

                        setIsEditModalVisible(false);
                        router.replace('/(app)/(tabs)/groups');
                    } catch (err) {
                        Alert.alert("Error", "An unexpected error occurred while deleting the group.");
                    } finally {
                        setIsUpdating(false);
                    }
                }
            }
        ]
    );
  };

  const handleDeleteExpense = (expense: any) => {
    Alert.alert(
      "Delete Expense",
      `Are you sure you want to delete "${expense.description}"? The group balances will be recalculated.`,
      [
        { text: "Cancel", style: "cancel" },
        {
          text: "Delete",
          style: "destructive",
          onPress: async () => {
            setIsDeletingExpense(true);
            try {
              // Deletes the expense and its splits in one transaction (all or nothing)
              const { data: receiptPath, error } = await supabase.rpc('delete_expense', { p_expense_id: expense.id });
              if (error) {
                Alert.alert("Error", error.message || "Could not delete expense.");
              } else {
                removeReceiptPhotos([receiptPath as string | null]);
                closeExpenseDetails();
                fetchGroupDetails();
              }
            } catch (e) {
              Alert.alert("Error", "Could not delete expense.");
            } finally {
              setIsDeletingExpense(false);
            }
          }
        }
      ]
    );
  };

  const closeExpenseDetails = () => {
    setSelectedExpense(null);
    setReceiptPhotoUrl(null);
  };

  const handleEditExpense = (expense: any) => {
    closeExpenseDetails();
    router.push({ pathname: '/group/add-expense', params: { groupId, expenseId: String(expense.id) } });
  };

  const handleViewReceipt = async (path: string) => {
    setIsLoadingReceipt(true);
    try {
      setReceiptPhotoUrl(await getReceiptPhotoUrl(path));
    } catch {
      Alert.alert("Error", "Could not load the receipt photo.");
    } finally {
      setIsLoadingReceipt(false);
    }
  };

  const handleStopRecurring = (item: RecurringExpense) => {
    Alert.alert("Stop Repeating", `Stop adding "${item.description}" every ${item.frequency === 'weekly' ? 'week' : 'month'}? Past expenses stay.`, [
      { text: "Cancel", style: "cancel" },
      { text: "Stop", style: "destructive", onPress: async () => {
          const { error } = await supabase.from('recurring_expenses').delete().eq('id', item.id);
          if (error) Alert.alert("Error", "Could not stop this recurring expense.");
          fetchGroupDetails(true);
      }}
    ]);
  };

  // --- INVITE LINK ---
  const inviteUrl = inviteCode ? buildInviteUrl(inviteCode) : null;

  const handleShareInvite = async () => {
    if (!inviteUrl) return;
    await Share.share({ message: `Join "${currentGroupName}" on Xpenzes: ${inviteUrl}` });
  };

  const handleCopyInvite = async () => {
    if (!inviteUrl) return;
    await Clipboard.setStringAsync(inviteUrl);
    Alert.alert("Copied", "Invite link copied to clipboard.");
  };

  const handleResetInvite = () => {
    Alert.alert("Reset Invite Link", "The current link and QR code will stop working.", [
      { text: "Cancel", style: "cancel" },
      { text: "Reset", style: "destructive", onPress: async () => {
          const { data, error } = await supabase.rpc('reset_group_invite', { p_group_id: groupId });
          if (error) Alert.alert("Error", error.message || "Could not reset the link.");
          else setInviteCode(data as string);
      }}
    ]);
  };

  // --- CSV EXPORT ---
  const handleExportCsv = async () => {
    if (expenses.length === 0) {
      Alert.alert("Nothing to Export", "This group has no expenses yet.");
      return;
    }
    setIsExporting(true);
    try {
      const nameOf = (userId: string) => members.find(m => m.user_id === userId)?.full_name || 'Former member';
      const header = ['Date', 'Description', 'Category', 'Paid by', 'Amount', 'Currency', 'Rate to USD', 'Amount (USD)', ...members.map(m => `${m.full_name} owes`)];
      const rows = expenses.map((e: any) => {
        const rate = getExpenseRate(e);
        const shares = members.map(m => {
          const split = allSplits.find(s => s.expenses_id === e.id && s.user_id === m.user_id);
          return split ? Number(split.amount_owed).toFixed(currencyDecimals(e.currency)) : '';
        });
        return [
          e.created_at ? new Date(e.created_at).toISOString().slice(0, 10) : '',
          e.description,
          getCategory(e.category).label,
          nameOf(e.paid_by),
          Number(e.amount).toFixed(currencyDecimals(e.currency)),
          e.currency || 'USD',
          rate,
          (Number(e.amount) * rate).toFixed(2),
          ...shares,
        ];
      });

      const safeName = (displayGroupName || 'group').replace(/[^a-z0-9]+/gi, '-').toLowerCase();
      const file = new File(Paths.cache, `xpenzes-${safeName}-${new Date().toISOString().slice(0, 10)}.csv`);
      if (file.exists) file.delete();
      file.create();
      file.write(toCsv([header, ...rows]));

      if (await Sharing.isAvailableAsync()) {
        await Sharing.shareAsync(file.uri, { mimeType: 'text/csv', UTI: 'public.comma-separated-values-text', dialogTitle: 'Export expenses' });
      } else {
        Alert.alert("Sharing Unavailable", "This device can't share files.");
      }
    } catch (err) {
      console.error("CSV export failed:", err);
      Alert.alert("Export Failed", "Could not create the CSV file.");
    } finally {
      setIsExporting(false);
    }
  };

  // --- SEARCH & FILTER ---
  const filteredExpenses = useMemo(() => {
    const q = searchQuery.trim().toLowerCase();
    return expenses.filter((e: any) => {
      if (categoryFilter && (e.category || 'general') !== categoryFilter) return false;
      if (!q) return true;
      const payer = members.find(m => m.user_id === e.paid_by)?.full_name || '';
      return `${e.description} ${payer} ${getCategory(e.category).label}`.toLowerCase().includes(q);
    });
  }, [expenses, members, searchQuery, categoryFilter]);

  // Only show filter chips for categories this group actually uses
  const usedCategories = useMemo(() => {
    const used = new Set(expenses.map((e: any) => e.category || 'general'));
    return [...CATEGORIES, getCategory('settlement')].filter(c => used.has(c.id));
  }, [expenses]);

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
    
    const { data: allExisting } = await supabase.from('group_members').select('user_id').eq('group_id', groupId);
    const existingMemberIds = allExisting?.map(m => m.user_id) || [];
    
    const friendsToInvite = profiles?.filter(p => !existingMemberIds.includes(p.id)) || [];
    setAvailableFriends(friendsToInvite);
    setIsFetchingFriends(false);
  };

  const handleInviteFriend = async (friendId: string, friendName: string) => {
    const { error } = await supabase.from('group_members').insert([{ group_id: groupId, user_id: friendId, status: 'pending' }]);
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
      {groupDescription && !isDirect ? (
        <View style={styles.descriptionContainer}>
            <Text style={styles.descriptionText}>{groupDescription}</Text>
        </View>
      ) : null}

      <View style={styles.sectionHeader}>
        <Text style={styles.sectionTitle}>Members</Text>
        {!isDirect && (
          <TouchableOpacity style={styles.inviteButton} onPress={handleOpenInviteModal}>
            <Ionicons name="person-add" size={18} color="#7c9ef8" />
            <Text style={styles.inviteText}>Invite</Text>
          </TouchableOpacity>
        )}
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

      {/* --- REFACTORED PEER TO PEER DATA BREAKDOWN MATRIX CARDS --- */}
      <View style={styles.balancesContainer}>
        <Text style={styles.sectionTitle}>Active Group Matrix</Text>
        
        {simplifiedDebts.length === 0 ? (
            <Text style={styles.emptyBalanceText}>Everyone is square! No active peer debts. ✓</Text>
        ) : (
            simplifiedDebts.map((item) => {
                const currentUserId = session?.user?.id;
                const isUserInvolved = currentUserId === item.debtorId || currentUserId === item.creditorId;
                const formulaStr = compileFormulaString(item.breakdown);

                return (
                    <TouchableOpacity 
                        key={`debt-relation-${item.id}`} 
                        style={[styles.balanceRow, isUserInvolved && styles.balanceRowInvolved]}
                        onPress={() => handleOpenSettle(item)}
                        activeOpacity={isUserInvolved ? 0.7 : 1}
                    >
                        <View style={styles.balanceUserInfo}>
                            <View style={[styles.tinyAvatar, { backgroundColor: currentUserId === item.creditorId ? 'rgba(52,199,89,0.15)' : 'rgba(255,59,48,0.15)', borderWidth: 1, borderColor: currentUserId === item.creditorId ? '#34C759' : '#FF3B30' }]}>
                                <Text style={[styles.tinyAvatarText, { color: currentUserId === item.creditorId ? '#34C759' : '#FF3B30' }]}>
                                    {item.debtorName.charAt(0).toUpperCase()}
                                </Text>
                            </View>
                            <View style={{ flex: 1, paddingRight: 4 }}>
                              <Text style={styles.balanceName} numberOfLines={2}>
                                <Text style={styles.boldLabelText}>{item.debtorName}</Text> owes <Text style={styles.boldLabelText}>{item.creditorName}</Text>
                              </Text>
                              {formulaStr ? (
                                <Text style={styles.currencyFormulaSubtext} numberOfLines={1} ellipsizeMode="tail">
                                  {formulaStr}
                                </Text>
                              ) : null}
                            </View>
                        </View>
                        
                        <View style={styles.balanceAmountContainer}>
                            <Text style={[styles.balanceAmount, { color: currentUserId === item.creditorId ? '#34C759' : '#FF3B30' }]}>
                                {formatMoney(toHome(item.amountUSD), homeCurrency)}
                            </Text>
                            {!isUserInvolved && <Text style={styles.readOnlySubBadge}>Locked</Text>}
                            {currentUserId === item.creditorId && (
                              remindedDebtIds.includes(item.id) ? (
                                <Text style={styles.remindedText}>Reminded ✓</Text>
                              ) : (
                                <TouchableOpacity style={styles.remindButton} onPress={() => handleRemind(item)}>
                                  <Ionicons name="notifications-outline" size={12} color="#7c9ef8" />
                                  <Text style={styles.remindButtonText}>Remind</Text>
                                </TouchableOpacity>
                              )
                            )}
                        </View>
                    </TouchableOpacity>
                );
            })
        )}
      </View>

      {/* --- RECURRING EXPENSES --- */}
      {recurring.length > 0 && (
        <View style={styles.balancesContainer}>
          <Text style={styles.sectionTitle}>Repeating</Text>
          {recurring.map((item) => (
            <View key={`recurring-${item.id}`} style={styles.recurringRow}>
              <Ionicons name="repeat" size={18} color="#7c9ef8" style={{ marginRight: 10 }} />
              <View style={{ flex: 1 }}>
                <Text style={styles.recurringTitle} numberOfLines={1}>{item.description}</Text>
                <Text style={styles.recurringSub}>
                  {formatMoney(Number(item.amount), item.currency)} {item.frequency === 'weekly' ? 'weekly' : 'monthly'} • next {new Date(`${item.next_run}T00:00:00`).toLocaleDateString()}
                </Text>
              </View>
              <TouchableOpacity onPress={() => handleStopRecurring(item)} hitSlop={10}>
                <Ionicons name="stop-circle-outline" size={22} color="rgba(255,59,48,0.8)" />
              </TouchableOpacity>
            </View>
          ))}
        </View>
      )}

      <Text style={[styles.sectionTitle, {marginLeft: 20, marginTop: 25, marginBottom: 10}]}>Recent Expenses</Text>

      {/* --- SEARCH & CATEGORY FILTERS --- */}
      {expenses.length > 0 && (
        <View style={{ paddingHorizontal: 0, marginBottom: 12 }}>
          <View style={styles.searchBar}>
            <Ionicons name="search" size={16} color="rgba(255,255,255,0.4)" />
            <TextInput
              style={styles.searchInput}
              placeholder="Search expenses or people"
              placeholderTextColor="rgba(255,255,255,0.35)"
              value={searchQuery}
              onChangeText={setSearchQuery}
              returnKeyType="search"
              clearButtonMode="while-editing"
            />
          </View>
          {usedCategories.length > 1 && (
            <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={{ gap: 8, paddingTop: 10 }} keyboardShouldPersistTaps="handled">
              <TouchableOpacity style={[styles.filterChip, !categoryFilter && styles.filterChipActive]} onPress={() => setCategoryFilter(null)}>
                <Text style={[styles.filterChipText, !categoryFilter && styles.filterChipTextActive]}>All</Text>
              </TouchableOpacity>
              {usedCategories.map((c) => (
                <TouchableOpacity
                  key={`filter-${c.id}`}
                  style={[styles.filterChip, categoryFilter === c.id && styles.filterChipActive]}
                  onPress={() => setCategoryFilter(categoryFilter === c.id ? null : c.id)}
                >
                  <Ionicons name={c.icon} size={12} color={categoryFilter === c.id ? '#7c9ef8' : 'rgba(255,255,255,0.45)'} />
                  <Text style={[styles.filterChipText, categoryFilter === c.id && styles.filterChipTextActive]}>{c.label}</Text>
                </TouchableOpacity>
              ))}
            </ScrollView>
          )}
        </View>
      )}
    </>
  );

  return (
    <SafeAreaView style={styles.container}>
      <Starfield />
      <Stack.Screen 
        options={{ 
            title: displayGroupName,
            headerStyle: { backgroundColor: '#0b0c1a' },
            headerTintColor: '#ffffff',
            headerTitleStyle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 24 },
            headerRight: () => (
                <View style={{ flexDirection: 'row', alignItems: 'center', gap: 16 }}>
                    <TouchableOpacity onPress={handleExportCsv} disabled={isExporting} hitSlop={8}>
                        {isExporting ? <ActivityIndicator size="small" color="#7c9ef8" /> : <Ionicons name="share-outline" size={22} color="#7c9ef8" />}
                    </TouchableOpacity>
                    {session?.user?.id === groupOwner && !isDirect && (
                        <TouchableOpacity onPress={() => setIsEditModalVisible(true)}>
                            <Text style={styles.headerEditText}>Edit</Text>
                        </TouchableOpacity>
                    )}
                </View>
            )
        }}
      />

      <View style={[styles.ledgerSection, { marginTop: 0, borderTopLeftRadius: 0, borderTopRightRadius: 0, borderWidth: 0 }]}>
        <FlatList
          data={filteredExpenses}
          keyExtractor={(item) => item.id.toString()}
          showsVerticalScrollIndicator={false}
          keyboardShouldPersistTaps="handled"
          contentContainerStyle={{ paddingBottom: 110 }}
          // An element (not a component function) so the search box keeps focus while typing
          ListHeaderComponent={renderHeader()}
          ListEmptyComponent={
            expenses.length > 0 ? (
              <View style={styles.emptyLedger}>
                <Ionicons name="search-outline" size={40} color="rgba(255,255,255,0.2)" />
                <Text style={styles.emptyLedgerSubtext}>No expenses match your search.</Text>
              </View>
            ) : (
              <View style={styles.emptyLedger}>
                <Ionicons name="receipt-outline" size={48} color="rgba(255,255,255,0.2)" />
                <Text style={styles.emptyLedgerText}>No expenses yet.</Text>
                <Text style={styles.emptyLedgerSubtext}>Add an expense to get started!</Text>
              </View>
            )
          }
          refreshControl={
              <RefreshControl refreshing={isRefreshing} onRefresh={onRefresh} tintColor="#7c9ef8" colors={['#7c9ef8']} progressBackgroundColor="#12132a" />
          }
          renderItem={({ item }) => {
            const payer = members.find(m => m.user_id === item.paid_by);
            const payerName = payer ? payer.full_name.split(' ')[0] : 'Someone';
            
            const cat = getCategory(item.category);
            const dateLabel = item.created_at ? new Date(item.created_at).toLocaleDateString(undefined, { month: 'short', day: 'numeric' }) : '';

            return (
              <TouchableOpacity
                style={styles.expenseCard}
                onPress={() => setSelectedExpense(item)}
                activeOpacity={0.75}
              >
                <View style={[styles.expenseIcon, { backgroundColor: `${cat.color}1A` }]}>
                  <Ionicons name={cat.icon} size={20} color={cat.color} />
                </View>
                <View style={styles.expenseDetails}>
                  <Text style={styles.expenseTitle} numberOfLines={1}>{item.description}</Text>
                  <Text style={styles.expenseSubtext}>
                    {payerName} paid{dateLabel ? ` • ${dateLabel}` : ''}{item.receipt_path ? ' • 🧾' : ''}
                  </Text>
                </View>
                <Text style={styles.expenseAmount}>
                    {formatMoney(Number(item.amount), item.currency || 'USD')}
                </Text>
              </TouchableOpacity>
            );
          }}
        />
      </View>

      <TouchableOpacity 
        style={styles.addExpenseButton}
        onPress={() => router.push({ pathname: '/group/add-expense', params: { groupId } })}
      >
        <Ionicons name="add" size={24} color="#0b0c1a" />
        <Text style={styles.addExpenseButtonText}>Add Expense</Text>
      </TouchableOpacity>

      {/* --- EXPENSE DETAIL & DELETION MODAL --- */}
      <Modal visible={!!selectedExpense} animationType="fade" transparent={true} onRequestClose={closeExpenseDetails}>
        <TouchableOpacity style={styles.modalOverlay} activeOpacity={1} onPress={closeExpenseDetails}>
          <TouchableWithoutFeedback>
            <View style={styles.settleCard}>
              {selectedExpense && (() => {
                const expCurrency = selectedExpense.currency || 'USD';
                const expSymbol = currencySymbol(expCurrency);
                const expDecimals = currencyDecimals(expCurrency);
                const payer = members.find(m => m.user_id === selectedExpense.paid_by);
                const payerFullName = payer ? payer.full_name : 'Unknown Member';
                const expenseSplits = allSplits.filter(s => s.expenses_id === selectedExpense.id && Number(s.amount_owed) > 0);
                const canDelete = session?.user?.id === selectedExpense.paid_by || session?.user?.id === groupOwner;
                const isSettlement = selectedExpense.category === 'settlement' || String(selectedExpense.description || '').startsWith('💸');
                const cat = getCategory(selectedExpense.category);

                return (
                  <>
                    <View style={{ flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginBottom: 12 }}>
                      <View style={{ flexDirection: 'row', alignItems: 'center' }}>
                        <View style={[styles.expenseIcon, { backgroundColor: `${cat.color}1A`, marginRight: 10 }]}>
                          <Ionicons name={cat.icon} size={20} color={cat.color} />
                        </View>
                        <Text style={{ fontFamily: 'Outfit_500Medium', fontSize: 13, color: cat.color }}>{cat.label}</Text>
                      </View>
                      <TouchableOpacity onPress={closeExpenseDetails}>
                        <Ionicons name="close-circle" size={26} color="rgba(255,255,255,0.4)" />
                      </TouchableOpacity>
                    </View>

                    <Text style={[styles.settleTitle, { textAlign: 'left', fontSize: 24, marginBottom: 4 }]}>
                      {selectedExpense.description}
                    </Text>
                    <Text style={{ fontFamily: 'Outfit_400Regular', fontSize: 13, color: 'rgba(255,255,255,0.5)', marginBottom: 16 }}>
                      Paid by <Text style={{ color: '#fff', fontFamily: 'Outfit_600SemiBold' }}>{payerFullName}</Text>
                      {selectedExpense.created_at ? ` • ${new Date(selectedExpense.created_at).toLocaleDateString()}` : ''}
                    </Text>

                    {/* --- RECEIPT PHOTO --- */}
                    {selectedExpense.receipt_path && (
                      receiptPhotoUrl ? (
                        <Image source={{ uri: receiptPhotoUrl }} style={styles.receiptPhoto} resizeMode="contain" />
                      ) : (
                        <TouchableOpacity style={styles.viewReceiptButton} onPress={() => handleViewReceipt(selectedExpense.receipt_path)} disabled={isLoadingReceipt}>
                          {isLoadingReceipt ? <ActivityIndicator size="small" color="#7c9ef8" /> : (
                            <>
                              <Ionicons name="image-outline" size={18} color="#7c9ef8" />
                              <Text style={styles.viewReceiptText}>View Receipt Photo</Text>
                            </>
                          )}
                        </TouchableOpacity>
                      )
                    )}

                    <View style={styles.settleFormulaWrapper}>
                      <Text style={{ fontFamily: 'Outfit_400Regular', fontSize: 12, color: 'rgba(255,255,255,0.45)', textTransform: 'uppercase', letterSpacing: 1 }}>
                        Total Amount
                      </Text>
                      <Text style={{ fontFamily: 'Outfit_600SemiBold', fontSize: 28, color: '#7c9ef8', marginTop: 4 }}>
                        {expSymbol}{Number(selectedExpense.amount).toFixed(expDecimals)} {expCurrency}
                      </Text>
                    </View>

                    <Text style={{ fontFamily: 'Outfit_500Medium', fontSize: 12, color: 'rgba(255,255,255,0.4)', textTransform: 'uppercase', letterSpacing: 1.2, marginBottom: 8 }}>
                      Split Breakdown
                    </Text>

                    <ScrollView style={{ maxHeight: 180, marginBottom: 18 }} showsVerticalScrollIndicator={false}>
                      {expenseSplits.length === 0 ? (
                        <Text style={{ fontFamily: 'Outfit_300Light', color: 'rgba(255,255,255,0.45)', fontSize: 14 }}>
                          No split records found.
                        </Text>
                      ) : (
                        expenseSplits.map((split: any) => {
                          const splitMember = members.find(m => m.user_id === split.user_id);
                          const memberName = splitMember ? splitMember.full_name : 'Member';
                          return (
                            <View key={`exp-split-${split.id || split.user_id}`} style={{ flexDirection: 'row', justifyContent: 'space-between', paddingVertical: 8, borderBottomWidth: 1, borderBottomColor: 'rgba(255,255,255,0.05)' }}>
                              <Text style={{ fontFamily: 'Outfit_400Regular', fontSize: 15, color: 'rgba(255,255,255,0.85)' }}>
                                {memberName}
                              </Text>
                              <Text style={{ fontFamily: 'Outfit_600SemiBold', fontSize: 15, color: '#ffffff' }}>
                                {expSymbol}{Number(split.amount_owed).toFixed(expDecimals)}
                              </Text>
                            </View>
                          );
                        })
                      )}
                    </ScrollView>

                    {canDelete && !isSettlement && (
                      <TouchableOpacity
                        style={styles.editExpenseButton}
                        onPress={() => handleEditExpense(selectedExpense)}
                      >
                        <Ionicons name="create-outline" size={18} color="#7c9ef8" />
                        <Text style={styles.editExpenseButtonText}>Edit Expense</Text>
                      </TouchableOpacity>
                    )}

                    {canDelete && (
                      <TouchableOpacity
                        style={[styles.deleteButton, { marginTop: 0, paddingVertical: 12 }]}
                        onPress={() => handleDeleteExpense(selectedExpense)}
                        disabled={isDeletingExpense}
                      >
                        {isDeletingExpense ? (
                          <ActivityIndicator size="small" color="#FF3B30" />
                        ) : (
                          <>
                            <Ionicons name="trash-outline" size={18} color="#FF3B30" />
                            <Text style={styles.deleteButtonText}>Delete Expense</Text>
                          </>
                        )}
                      </TouchableOpacity>
                    )}
                  </>
                );
              })()}
            </View>
          </TouchableWithoutFeedback>
        </TouchableOpacity>
      </Modal>

      {/* --- INVITE MODAL SHEET --- */}
      <Modal visible={isInviteModalVisible} animationType="slide" presentationStyle="pageSheet" onRequestClose={() => setInviteModalVisible(false)}>
        <View style={styles.modalContainer}>
          <View style={styles.modalHeader}>
            <Text style={styles.modalTitle}>Invite Friends</Text>
            <TouchableOpacity onPress={() => setInviteModalVisible(false)}><Ionicons name="close-circle" size={28} color="#888" /></TouchableOpacity>
          </View>
          {isFetchingFriends ? ( <ActivityIndicator size="large" color="#7c9ef8" style={{ marginTop: 40 }} /> ) : (
            <FlatList
              data={availableFriends}
              renderItem={renderFriend}
              keyExtractor={(item) => item.id}
              contentContainerStyle={{ padding: 20 }}
              ListHeaderComponent={inviteUrl ? (
                <View style={styles.inviteLinkCard}>
                  <Text style={styles.inviteLinkTitle}>Invite with a link</Text>
                  <Text style={styles.inviteLinkSub}>Anyone with the Xpenzes app can scan this or open the link to join.</Text>
                  <View style={styles.qrWrapper}>
                    <QRCode value={inviteUrl} size={170} backgroundColor="#ffffff" color="#0b0c1a" />
                  </View>
                  <View style={styles.inviteLinkButtons}>
                    <TouchableOpacity style={styles.inviteLinkButton} onPress={handleShareInvite}>
                      <Ionicons name="share-social-outline" size={18} color="#0b0c1a" />
                      <Text style={styles.inviteLinkButtonText}>Share Link</Text>
                    </TouchableOpacity>
                    <TouchableOpacity style={[styles.inviteLinkButton, styles.inviteLinkButtonSecondary]} onPress={handleCopyInvite}>
                      <Ionicons name="copy-outline" size={18} color="#7c9ef8" />
                      <Text style={[styles.inviteLinkButtonText, { color: '#7c9ef8' }]}>Copy</Text>
                    </TouchableOpacity>
                  </View>
                  {session?.user?.id === groupOwner && (
                    <TouchableOpacity onPress={handleResetInvite} style={{ marginTop: 12 }}>
                      <Text style={styles.resetLinkText}>Reset link</Text>
                    </TouchableOpacity>
                  )}
                  <Text style={[styles.sectionTitle, { marginTop: 24, alignSelf: 'flex-start' }]}>Or invite a friend</Text>
                </View>
              ) : null}
              ListEmptyComponent={<Text style={styles.emptyFriendsText}>No friends available to invite.</Text>}
            />
          )}
        </View>
      </Modal>

      {/* --- EDIT SHEET MODAL --- */}
      <Modal visible={isEditModalVisible} animationType="slide" presentationStyle="pageSheet" onRequestClose={() => setIsEditModalVisible(false)}>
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

      {/* --- DYNAMIC SETTLE DIALOG SHEET WITH BREAKDOWN TEXT LINES --- */}
      <Modal visible={isSettleModalVisible} animationType="fade" transparent={true} onRequestClose={() => setIsSettleModalVisible(false)}>
          <TouchableOpacity style={styles.modalOverlay} activeOpacity={1} onPress={Keyboard.dismiss}>
              <TouchableWithoutFeedback>
                  <View style={styles.settleCard}>
                      <Ionicons name="cash-outline" size={54} color="#34C759" style={{ alignSelf: 'center', marginBottom: 10 }}/>
                      <Text style={styles.settleTitle}>Settle Up</Text>
                      
                      <Text style={styles.settleMessage}>
                        Confirm payment between you and <Text style={styles.boldText}>{settleData?.debtorId === session?.user?.id ? settleData?.creditorName : settleData?.debtorName}</Text>
                      </Text>

                      {/* NEW: Explicit dynamic translation math formula text blocks */}
                      {settleData?.breakdown ? (
                        <View style={styles.settleFormulaWrapper}>
                          <Text style={styles.settleFormulaText}>
                            {compileFormulaString(settleData.breakdown)}
                          </Text>
                          <Text style={styles.settleFormulaEquals}>
                            = {formatMoney(toHome(settleData.amountUSD), homeCurrency)} {homeCurrency} Total
                          </Text>
                        </View>
                      ) : null}

                      <View style={styles.settleInputContainer}>
                          <Text style={styles.settleCurrency}>{currencySymbol(homeCurrency)}</Text>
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
  
  balancesContainer: { backgroundColor: '#12132a', padding: 15, borderRadius: 16, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)', marginHorizontal: 20, marginTop: 10 },
  emptyBalanceText: { fontFamily: 'Outfit_300Light', color: 'rgba(255,255,255,0.38)', fontStyle: 'italic', marginTop: 10, paddingVertical: 5 },
  
  // FIXED: Expanded explicit layout structures preventing text clipping bugs
  balanceRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', paddingVertical: 14, borderBottomWidth: 1, borderBottomColor: 'rgba(255,255,255,0.05)' },
  balanceRowInvolved: { backgroundColor: 'rgba(124,158,248,0.02)', paddingHorizontal: 8, borderRadius: 10 },
  balanceUserInfo: { flexDirection: 'row', alignItems: 'center', flex: 1, marginRight: 15 },
  tinyAvatar: { width: 32, height: 32, borderRadius: 16, justifyContent: 'center', alignItems: 'center', marginRight: 12 },
  tinyAvatarText: { fontFamily: 'Outfit_600SemiBold', fontSize: 13 },
  balanceName: { fontFamily: 'Outfit_400Regular', fontSize: 15, color: 'rgba(255,255,255,0.85)', flexShrink: 1, lineHeight: 22 },
  boldLabelText: { fontFamily: 'Outfit_600SemiBold', color: '#ffffff' },
  currencyFormulaSubtext: { fontFamily: 'Outfit_400Regular', fontSize: 12, color: '#7c9ef8', marginTop: 3 },
  balanceAmountContainer: { alignItems: 'flex-end', justifyContent: 'center', minWidth: 90 },
  balanceAmount: { fontFamily: 'Outfit_600SemiBold', fontSize: 17, textAlign: 'right' },
  readOnlySubBadge: { fontFamily: 'Outfit_500Medium', fontSize: 10, color: 'rgba(255,255,255,0.2)', textTransform: 'uppercase', letterSpacing: 0.5, marginTop: 2 },
  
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
  emptyFriendsText: { fontFamily: 'Outfit_300Light', textAlign: 'center', color: 'rgba(255,255,255,0.38)', marginTop: 40, fontSize: 16 },
  label: { fontFamily: 'Outfit_600SemiBold', fontSize: 16, color: 'rgba(255,255,255,0.65)', marginBottom: 8, marginTop: 15 },
  input: { fontFamily: 'Outfit_400Regular', backgroundColor: 'rgba(255,255,255,0.05)', color: '#ffffff', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)', borderRadius: 12, padding: 12, fontSize: 16 },
  deleteButton: { backgroundColor: 'rgba(255,59,48,0.15)', borderWidth: 1, borderColor: 'rgba(255,59,48,0.3)', flexDirection: 'row', alignItems: 'center', justifyContent: 'center', padding: 15, borderRadius: 12, marginTop: 40 },
  deleteButtonText: { fontFamily: 'Outfit_600SemiBold', color: '#FF3B30', fontSize: 16, marginLeft: 8 },
  modalOverlay: { flex: 1, backgroundColor: 'rgba(11,12,26,0.8)', justifyContent: 'center', alignItems: 'center' },
  settleCard: { width: '85%', backgroundColor: '#12132a', borderRadius: 24, padding: 25, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)', shadowColor: '#000', shadowOffset: { width: 0, height: 8 }, shadowOpacity: 0.5, shadowRadius: 20, elevation: 10 },
  settleTitle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 28, textAlign: 'center', color: '#ffffff', marginBottom: 10 },
  settleMessage: { fontFamily: 'Outfit_300Light', fontSize: 15, textAlign: 'center', color: 'rgba(255,255,255,0.65)', marginBottom: 15, lineHeight: 22 },
  boldText: { fontFamily: 'Outfit_600SemiBold', color: '#ffffff' },
  
  // Settle Math Breakdown Layout Card
  settleFormulaWrapper: { backgroundColor: 'rgba(124,158,248,0.05)', borderRadius: 12, padding: 12, borderWidth: 1, borderColor: 'rgba(124,158,248,0.12)', marginBottom: 20, alignItems: 'center' },
  settleFormulaText: { fontFamily: 'Outfit_500Medium', fontSize: 14, color: '#7c9ef8', textAlign: 'center', lineHeight: 20 },
  settleFormulaEquals: { fontFamily: 'Outfit_400Regular', fontSize: 12, color: 'rgba(255,255,255,0.4)', marginTop: 4, textTransform: 'uppercase' },

  remindButton: { flexDirection: 'row', alignItems: 'center', gap: 4, marginTop: 6, paddingVertical: 4, paddingHorizontal: 8, borderRadius: 10, backgroundColor: 'rgba(124,158,248,0.12)', borderWidth: 1, borderColor: 'rgba(124,158,248,0.25)' },
  remindButtonText: { fontFamily: 'Outfit_600SemiBold', fontSize: 11, color: '#7c9ef8' },
  remindedText: { fontFamily: 'Outfit_500Medium', fontSize: 11, color: 'rgba(52,199,89,0.8)', marginTop: 6 },
  recurringRow: { flexDirection: 'row', alignItems: 'center', paddingVertical: 10, borderTopWidth: 1, borderTopColor: 'rgba(255,255,255,0.05)' },
  recurringTitle: { fontFamily: 'Outfit_500Medium', fontSize: 15, color: '#ffffff' },
  recurringSub: { fontFamily: 'Outfit_300Light', fontSize: 12, color: 'rgba(255,255,255,0.55)', marginTop: 2 },
  searchBar: { flexDirection: 'row', alignItems: 'center', gap: 8, backgroundColor: 'rgba(255,255,255,0.04)', borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)', borderRadius: 12, paddingHorizontal: 12 },
  searchInput: { flex: 1, fontFamily: 'Outfit_400Regular', fontSize: 15, color: '#ffffff', paddingVertical: 10 },
  filterChip: { flexDirection: 'row', alignItems: 'center', gap: 5, paddingVertical: 6, paddingHorizontal: 12, borderRadius: 16, backgroundColor: 'rgba(255,255,255,0.04)', borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)' },
  filterChipActive: { backgroundColor: 'rgba(124,158,248,0.15)', borderColor: '#7c9ef8' },
  filterChipText: { fontFamily: 'Outfit_500Medium', fontSize: 12, color: 'rgba(255,255,255,0.55)' },
  filterChipTextActive: { color: '#7c9ef8' },
  receiptPhoto: { width: '100%', height: 260, borderRadius: 12, marginBottom: 16, backgroundColor: 'rgba(255,255,255,0.03)' },
  viewReceiptButton: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8, paddingVertical: 10, borderRadius: 12, marginBottom: 16, backgroundColor: 'rgba(124,158,248,0.08)', borderWidth: 1, borderColor: 'rgba(124,158,248,0.2)' },
  viewReceiptText: { fontFamily: 'Outfit_600SemiBold', fontSize: 14, color: '#7c9ef8' },
  editExpenseButton: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 8, paddingVertical: 12, borderRadius: 12, marginBottom: 10, backgroundColor: 'rgba(124,158,248,0.12)', borderWidth: 1, borderColor: 'rgba(124,158,248,0.3)' },
  editExpenseButtonText: { fontFamily: 'Outfit_600SemiBold', fontSize: 16, color: '#7c9ef8' },
  inviteLinkCard: { alignItems: 'center', backgroundColor: '#12132a', borderRadius: 20, padding: 20, marginBottom: 10, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' },
  inviteLinkTitle: { fontFamily: 'Outfit_600SemiBold', fontSize: 18, color: '#ffffff' },
  inviteLinkSub: { fontFamily: 'Outfit_300Light', fontSize: 14, color: 'rgba(255,255,255,0.6)', textAlign: 'center', marginTop: 6, marginBottom: 16 },
  qrWrapper: { padding: 12, backgroundColor: '#ffffff', borderRadius: 16 },
  inviteLinkButtons: { flexDirection: 'row', gap: 10, marginTop: 16, alignSelf: 'stretch' },
  inviteLinkButton: { flex: 1, flexDirection: 'row', alignItems: 'center', justifyContent: 'center', gap: 6, paddingVertical: 12, borderRadius: 12, backgroundColor: '#7c9ef8' },
  inviteLinkButtonSecondary: { backgroundColor: 'rgba(124,158,248,0.12)', borderWidth: 1, borderColor: 'rgba(124,158,248,0.3)' },
  inviteLinkButtonText: { fontFamily: 'Outfit_600SemiBold', fontSize: 15, color: '#0b0c1a' },
  resetLinkText: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,59,48,0.8)' },
  settleButtons: { flexDirection: 'row', justifyContent: 'space-between', gap: 10 },
  settleCancelBtn: { flex: 1, paddingVertical: 14, backgroundColor: 'rgba(255,255,255,0.05)', borderRadius: 12, alignItems: 'center', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)' },
  settleCancelText: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
  settleConfirmBtn: { flex: 1, paddingVertical: 14, backgroundColor: '#34C759', borderRadius: 12, alignItems: 'center' },
  settleConfirmText: { fontFamily: 'Outfit_600SemiBold', fontSize: 16, color: '#0b0c1a' },
  settleInputContainer: { flexDirection: 'row', alignItems: 'center', justifyContent: 'center', backgroundColor: 'rgba(255,255,255,0.03)', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)', borderRadius: 16, paddingHorizontal: 15, paddingVertical: 12, marginBottom: 25 },
  settleCurrency: { fontFamily: 'Outfit_600SemiBold', fontSize: 26, color: 'rgba(255,255,255,0.38)', marginRight: 5 },
  settleAmountInput: { fontFamily: 'Outfit_600SemiBold', fontSize: 30, color: '#ffffff', minWidth: 100, textAlign: 'center' },
});