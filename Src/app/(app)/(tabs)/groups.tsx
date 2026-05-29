import { useCallback, useState } from "react";
import { useRouter, useFocusEffect } from "expo-router";
import { View, Text, StyleSheet, FlatList, TouchableOpacity, Alert, RefreshControl } from "react-native"
import { SafeAreaView } from "react-native-safe-area-context";
import AsyncStorage from "@react-native-async-storage/async-storage"; // <-- NEW IMPORT
import { supabase } from "../../../utils/supabase";
import { useAuthStore } from "../../../utils/authStore";
import Starfield from '../../../components/Starfield';
import { Ionicons } from "@expo/vector-icons"; // <-- NEW IMPORT

type Group = {
  id: string;
  name: string;
  amountOwed: number;
  amountToPay: number;
};

const convertToUSD = (amount: number, currencyCode: string) => {
  const code = currencyCode?.toUpperCase() || 'USD';
  if (code === 'JPY') return amount / 155.0; 
  if (code === 'EUR') return amount * 1.08;
  if (code === 'GBP') return amount * 1.25;
  return amount;
};

export default function Groups() {
  const router = useRouter();
  const { session } = useAuthStore();
  
  const [groups, setGroups] = useState<Group[]>([]);
  const [pinnedGroupIds, setPinnedGroupIds] = useState<string[]>([]); // <-- NEW STATE TRACKER
  const [isRefreshing, setIsRefreshing] = useState(false);

  const goToCreateGroup = () => { router.push('/create-group') };

  const fetchGroups = async () => {
    if (!session?.user) return;
    setIsRefreshing(true);

    try {
      // 1. Fetch locally pinned group ID references first
      const storedPins = await AsyncStorage.getItem(`@pinned_groups_${session.user.id}`);
      const pins = storedPins ? JSON.parse(storedPins) : [];
      setPinnedGroupIds(pins);

      // 2. Fetch user group membership records
      const { data: memberData, error: memberError } = await supabase
        .from('group_members')
        .select(`
          group_id,
          groups (
            id,
            name
          )
        `)
        .eq('user_id', session.user.id)
        .eq('status', 'accepted');

      if (memberError) throw memberError;

      if (!memberData || memberData.length === 0) {
        setGroups([]);
        return;
      }

      const groupIds = memberData.map((item: any) => item.group_id);

      // 1. Fetch your ledger data lines, including the new exchange_rate_to_usd column
      const { data: expensesData } = await supabase
        .from('expenses')
        .select('id, group_id, paid_by, amount, currency, exchange_rate_to_usd') // <-- FETCH RATE
        .in('group_id', groupIds);

      let splitsData: any[] = [];
      if (expensesData && expensesData.length > 0) {
        const expenseIds = expensesData.map(e => e.id);
        const { data: fetchedSplits } = await supabase
          .from('expense_splits')
          .select('expenses_id, user_id, amount_owed')
          .in('expenses_id', expenseIds);
        if (fetchedSplits) splitsData = fetchedSplits;
      }

      // 2. Map totals using saved rates instead of real-time assumptions
      const formattedGroups: Group[] = memberData.map((item: any) => {
        const targetGroupId = item.groups.id;
        let netBalanceUSD = 0;

        const groupExpenses = expensesData?.filter(e => e.group_id === targetGroupId) || [];
        
        groupExpenses.forEach(expense => {
          // Read individual rates saved on the expense row (fallback to 1 if null)
          const rate = expense.exchange_rate_to_usd ? Number(expense.exchange_rate_to_usd) : 1.0;
          
          if (expense.paid_by === session.user.id) {
            netBalanceUSD += Number(expense.amount) * rate; // <-- PROPORTIONAL HISTORICAL USD VAL
          }
        });

        const groupExpenseIds = groupExpenses.map(e => e.id);
        const groupSplits = splitsData.filter(s => groupExpenseIds.includes(s.expenses_id));
        
        groupSplits.forEach(split => {
          if (split.user_id === session.user.id) {
            const parentExpense = groupExpenses.find(e => e.id === split.expenses_id);
            const rate = parentExpense?.exchange_rate_to_usd ? Number(parentExpense.exchange_rate_to_usd) : 1.0;
            
            netBalanceUSD -= Number(split.amount_owed) * rate; // <-- PROPORTIONAL HISTORICAL USD DEBT
          }
        });

        return {
          id: targetGroupId,
          name: item.groups.name,
          amountOwed: netBalanceUSD > 0 ? Number(netBalanceUSD.toFixed(2)) : 0,
          amountToPay: netBalanceUSD < 0 ? Number(Math.abs(netBalanceUSD).toFixed(2)) : 0
        };
      });

      // 4. SORT ENGINE: Pin favorite groups to the top of the grid
      const sortedGroups = formattedGroups.sort((a, b) => {
        const aPinned = pins.includes(a.id);
        const bPinned = pins.includes(b.id);
        if (aPinned && !bPinned) return -1; 
        if (!aPinned && bPinned) return 1;  
        return 0; 
      });

      setGroups(sortedGroups);
    } catch (error) {
      console.error("Error running group compilation:", error);
      Alert.alert("Error", "Could not synchronize groups.");
    } finally {
      setIsRefreshing(false);
    }
  };

  // NEW: Pin/Unpin handler configured with contextual user scoping
  const togglePinGroup = async (groupId: string) => {
    if (!session?.user) return;
    
    try {
      const updatedPins = pinnedGroupIds.includes(groupId)
        ? pinnedGroupIds.filter(id => id !== groupId)
        : [groupId, ...pinnedGroupIds];

      setPinnedGroupIds(updatedPins);
      await AsyncStorage.setItem(`@pinned_groups_${session.user.id}`, JSON.stringify(updatedPins));

      // Re-sort the current render array locally for instant UI update response
      setGroups(prev => {
        return [...prev].sort((a, b) => {
          const aPinned = updatedPins.includes(a.id);
          const bPinned = updatedPins.includes(b.id);
          if (aPinned && !bPinned) return -1;
          if (!aPinned && bPinned) return 1;
          return 0;
        });
      });
    } catch (err) {
      console.error("Could not write pin alterations:", err);
    }
  };

  const onRefresh = useCallback(async () => {
    await fetchGroups();
  }, [session]);

  useFocusEffect(
    useCallback(() => {
      fetchGroups();
    }, [session])
  );

  const renderGroupCard = ({ item }: { item: Group }) => {
    const isPinned = pinnedGroupIds.includes(item.id);
    return(
      <View style={[styles.cardContainer, isPinned && styles.cardContainerPinned]}>
        <TouchableOpacity 
          style={styles.cardMainArea}
          onPress={() => router.push({
            pathname: `/group/${item.id}`,
            params: { name: item.name }
          })}
        >
          <Text style={styles.groupName} numberOfLines={1} ellipsizeMode="tail">{item.name}</Text>
          <Text style={styles.cardSubText}>Owed: ${item.amountOwed}</Text>
          <Text style={styles.cardSubText}>To Pay: ${item.amountToPay}</Text>
        </TouchableOpacity>

        {/* PIN ACTION LINK BUTTON */}
        <TouchableOpacity style={styles.pinIconWrapper} onPress={() => togglePinGroup(item.id)}>
          <Ionicons 
            name={isPinned ? "pin" : "pin-outline"} 
            size={16} 
            color={isPinned ? "#7c9ef8" : "rgba(255,255,255,0.15)"} 
          />
        </TouchableOpacity>
      </View>
    );
  };

  return (
    <SafeAreaView style={styles.SafeAreaView}>
      <Starfield />
      <View style={styles.container}>

        <View style={styles.headerContainer}>
          <Text style={styles.headerTitle}>Groups</Text>
          <TouchableOpacity onPress={() => router.push('/add-friend')}>
            <Text style={styles.addFriendText}>+ Add Friend</Text>
          </TouchableOpacity>
        </View>

        <View style={styles.FlatList}>
          {groups.length === 0 && !isRefreshing ? (
             <Text style={styles.emptyText}>You aren't in any groups yet. Create one!</Text>
          ) : (
            <FlatList
              data={groups}
              renderItem={renderGroupCard}
              keyExtractor={(item) => item.id}
              numColumns={2}
              columnWrapperStyle={{ justifyContent: 'space-between' }}
              refreshControl={
                <RefreshControl
                  refreshing={isRefreshing}
                  onRefresh={onRefresh}
                  tintColor="#7c9ef8" 
                  colors={['#7c9ef8']} 
                  progressBackgroundColor="#12132a" 
                />
              }
            />
          )}
        </View>

        <TouchableOpacity style={styles.fab} onPress={goToCreateGroup}>
          <Text style={styles.fabText}>+ New Group</Text>
        </TouchableOpacity>

      </View>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  SafeAreaView:{
    backgroundColor: '#0b0c1a',
    flex: 1
  },
  container: {
    flex: 1,
    paddingHorizontal: 16,
  },
  headerContainer: {
    alignItems: 'center', 
    flexDirection: 'row',
    justifyContent: 'space-between',
    paddingVertical: 10,
    marginBottom: 10,
  },
  headerTitle: {
    fontFamily: 'CormorantGaramond_600SemiBold',
    fontSize: 36, 
    color: '#ffffff',
  },
  addFriendText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 14,
    color: '#7c9ef8', 
    textTransform: 'uppercase',
    letterSpacing: 1.2,
  },
  FlatList: {
    flex: 1,
  },
  // Modified layout architectures to handle side-by-side pin placement buttons smoothly
  cardContainer: {
    marginVertical: 8,
    flex: 1, 
    marginHorizontal: 4,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.07)',
    borderRadius: 18,
    backgroundColor: '#12132a',
    aspectRatio: 1,
    position: 'relative',
    overflow: 'hidden'
  },
  cardContainerPinned: {
    borderColor: 'rgba(124,158,248,0.35)',
    backgroundColor: '#161836'
  },
  cardMainArea: {
    flex: 1,
    padding: 16,
    justifyContent: 'center',
  },
  groupName: {
    fontFamily: 'Outfit_500Medium',
    marginBottom: 6,
    fontSize: 18,
    color: '#ffffff',
    paddingRight: 14 // Keeps text strings clean of floating pin icon headers
  },
  cardSubText: {
    fontFamily: 'Outfit_300Light',
    fontSize: 14,
    color: 'rgba(255,255,255,0.65)',
    lineHeight: 20,
  },
  pinIconWrapper: {
    position: 'absolute',
    top: 12,
    right: 12,
    width: 26,
    height: 26,
    justifyContent: 'center',
    alignItems: 'center',
  },
  emptyText: {
    fontFamily: 'Outfit_300Light',
    textAlign: 'center',
    marginTop: 50,
    fontSize: 16,
    color: 'rgba(255,255,255,0.38)',
  },
  fab: {
    position: 'absolute',
    bottom: 20,
    right: 20,
    backgroundColor: '#7c9ef8', 
    paddingVertical: 16,
    paddingHorizontal: 24,
    borderRadius: 30,
    elevation: 5, 
    shadowColor: '#000', 
    shadowOffset: { width: 0, height: 4 },
    shadowOpacity: 0.3,
    shadowRadius: 5,
  },
  fabText: {
    fontFamily: 'Outfit_600SemiBold',
    color: '#0b0c1a', 
    fontSize: 15,
  }
});