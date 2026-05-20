import { useCallback, useState } from "react";
import { useRouter, useFocusEffect } from "expo-router";
import { View, Text, StyleSheet, FlatList, TouchableOpacity, Alert, RefreshControl } from "react-native"
import { SafeAreaView } from "react-native-safe-area-context";
import { supabase } from "../../../utils/supabase";
import { useAuthStore } from "../../../utils/authStore";
import Starfield from '../../../components/Starfield';

type Group = {
  id: string;
  name: string;
  amountOwed: number;
  amountToPay: number;
};

// Currency baseline translation mapping layer (Declared outside to optimize re-renders)
const convertToUSD = (amount: number, currencyCode: string) => {
  const code = currencyCode?.toUpperCase() || 'USD';
  if (code === 'JPY') return amount / 155.0; // Steady base conversion mapping
  if (code === 'EUR') return amount * 1.08;
  if (code === 'GBP') return amount * 1.25;
  return amount;
};

export default function Groups() {
  const router = useRouter();
  const { session } = useAuthStore();
  
  const [groups, setGroups] = useState<Group[]>([]);
  const [isRefreshing, setIsRefreshing] = useState(false);

  const goToCreateGroup = () => { router.push('/create-group') };

  // Fetch all accepted group balances across multiple localized currencies
  const fetchGroups = async () => {
    if (!session?.user) return;
    setIsRefreshing(true);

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

    if (memberError) {
      console.error("Error fetching groups:", memberError);
      Alert.alert("Error", "Could not load your groups.");
      setIsRefreshing(false);
      return;
    }

    if (!memberData || memberData.length === 0) {
      setGroups([]);
      setIsRefreshing(false);
      return;
    }

    const groupIds = memberData.map((item: any) => item.group_id);

    // Fetch all related line-item ledger rows
    const { data: expensesData } = await supabase
      .from('expenses')
      .select('id, group_id, paid_by, amount, currency')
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

    // Map and normalize multi-currency totals into a single reference tracking layer
    const formattedGroups: Group[] = memberData.map((item: any) => {
      const targetGroupId = item.groups.id;
      let netBalanceUSD = 0;

      const groupExpenses = expensesData?.filter(e => e.group_id === targetGroupId) || [];
      groupExpenses.forEach(expense => {
        if (expense.paid_by === session.user.id) {
          netBalanceUSD += convertToUSD(Number(expense.amount), expense.currency);
        }
      });

      const groupExpenseIds = groupExpenses.map(e => e.id);
      const groupSplits = splitsData.filter(s => groupExpenseIds.includes(s.expenses_id));
      groupSplits.forEach(split => {
        if (split.user_id === session.user.id) {
          const parentExpense = groupExpenses.find(e => e.id === split.expenses_id);
          netBalanceUSD -= convertToUSD(Number(split.amount_owed), parentExpense?.currency || 'USD');
        }
      });

      return {
        id: targetGroupId,
        name: item.groups.name,
        amountOwed: netBalanceUSD > 0 ? Number(netBalanceUSD.toFixed(2)) : 0,
        amountToPay: netBalanceUSD < 0 ? Number(Math.abs(netBalanceUSD).toFixed(2)) : 0
      };
    });

    setGroups(formattedGroups);
    setIsRefreshing(false);
  };

  const onRefresh = useCallback(async () => {
    setIsRefreshing(true);
    await fetchGroups();
    setIsRefreshing(false);
  }, [session]);

  useFocusEffect(
    useCallback(() => {
      fetchGroups();
    }, [session])
  );

  const renderGroupCard = ({ item }: { item: Group }) => {
    return(
      <TouchableOpacity 
        style={styles.card}
        onPress={() => router.push({
          pathname: '/group/[id]',
          params: { id: item.id, name: item.name }
        })}
      >
        <Text style={styles.groupName} numberOfLines={1} ellipsizeMode="tail">{item.name}</Text>
        <Text style={styles.cardSubText}>Amount Owed: ${item.amountOwed}</Text>
        <Text style={styles.cardSubText}>Amount To Pay: ${item.amountToPay}</Text>
      </TouchableOpacity>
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
  card: {
    marginVertical: 8,
    flex: 1, 
    marginHorizontal: 4,
    padding: 16,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.07)',
    borderRadius: 18,
    backgroundColor: '#12132a',
    aspectRatio: 1,
    justifyContent: 'center'
  },
  groupName: {
    fontFamily: 'Outfit_500Medium',
    marginBottom: 8,
    fontSize: 18,
    color: '#ffffff',
  },
  cardSubText: {
    fontFamily: 'Outfit_300Light',
    fontSize: 14,
    color: 'rgba(255,255,255,0.65)',
    lineHeight: 22,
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