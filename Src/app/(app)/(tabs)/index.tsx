import { useState, useCallback } from "react";
import { View, Text, StyleSheet, TouchableOpacity, ScrollView, RefreshControl, ActivityIndicator } from "react-native";
import { SafeAreaView } from "react-native-safe-area-context";
import { useFocusEffect } from "expo-router";
import { supabase } from "../../../utils/supabase";
import { useAuthStore } from "../../../utils/authStore";
import Starfield from "../../../components/Starfield";
import { useRouter } from "expo-router";
import { Ionicons } from '@expo/vector-icons';

export default function HomeScreen() {
  const { session } = useAuthStore();
  const [firstName, setFirstName] = useState("");
  const [totalOwedToYou, setTotalOwedToYou] = useState(0);
  const [totalYouOwe, setTotalYouOwe] = useState(0);
  const [isLoading, setIsLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const router = useRouter();

  const fetchGlobalFinancials = async () => {
    if (!session?.user) return;
    
    // Parse presentation handle details
    const fullName = session.user.user_metadata?.full_name || "there";
    setFirstName(fullName.split(" ")[0].toLowerCase());

    // 1. Collect targeted group structures
    const { data: memberData } = await supabase
      .from('group_members')
      .select('group_id')
      .eq('user_id', session.user.id)
      .eq('status', 'accepted');

    if (!memberData || memberData.length === 0) {
      setTotalOwedToYou(0);
      setTotalYouOwe(0);
      setIsLoading(false);
      return;
    }

    const groupIds = memberData.map(m => m.group_id);

    // 2. Fetch network line receipts
    const { data: expensesData } = await supabase
      .from('expenses')
      .select('id, group_id, paid_by, amount')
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

    // 3. Process balances partitioned safely across groups
    let aggregateOwed = 0;
    let aggregateOwe = 0;

    groupIds.forEach(groupId => {
      let groupNet = 0;
      const targetExpenses = expensesData?.filter(e => e.group_id === groupId) || [];
      
      targetExpenses.forEach(exp => {
        if (exp.paid_by === session.user.id) groupNet += Number(exp.amount);
      });

      const targetExpenseIds = targetExpenses.map(e => e.id);
      const targetSplits = splitsData.filter(s => targetExpenseIds.includes(s.expenses_id));
      
      targetSplits.forEach(split => {
        if (split.user_id === session.user.id) groupNet -= Number(split.amount_owed);
      });

      if (groupNet > 0) aggregateOwed += groupNet;
      if (groupNet < 0) aggregateOwe += Math.abs(groupNet);
    });

    setTotalOwedToYou(aggregateOwed);
    setTotalYouOwe(aggregateOwe);
    setIsLoading(false);
  };

  const onRefresh = useCallback(async () => {
    setRefreshing(true);
    await fetchGlobalFinancials();
    setRefreshing(false);
  }, [session]);

  useFocusEffect(
    useCallback(() => {
      fetchGlobalFinancials();
    }, [session])
  );

  return (
    <SafeAreaView style={styles.safeArea}>
      <Starfield />

      <View style={styles.headerRow}>
        <Text style={styles.brandHeader}>Xpenzes</Text>
        <TouchableOpacity 
          style={styles.friendsHeaderBtn} 
          onPress={() => router.push('/friends')}
        >
          <Ionicons name="people-outline" size={24} color="#ffffff" />
        </TouchableOpacity>
      </View>

      <ScrollView
        contentContainerStyle={styles.scrollContainer}
        refreshControl={
          <RefreshControl 
            refreshing={refreshing} 
            onRefresh={onRefresh} 
            tintColor="#7c9ef8"
            colors={["#7c9ef8"]}
            progressBackgroundColor="#12132a"
          />
        }
      >
        {isLoading ? (
          <ActivityIndicator size="large" color="#7c9ef8" style={{ marginTop: 40 }} />
        ) : (
          <View style={styles.summaryCard}>
            <Text style={styles.welcomeText}>Welcome back, {firstName}.</Text>
            
            {totalOwedToYou === 0 && totalYouOwe === 0 ? (
              <Text style={styles.secondaryCardText}>
                Your financial summary will appear here once you have active expenses.
              </Text>
            ) : (
              <View style={styles.financialMetricsContainer}>
                <View style={styles.metricColumn}>
                  <Text style={styles.metricLabel}>You are owed</Text>
                  <Text style={[styles.metricValue, styles.positiveGreen]}>
                    ${totalOwedToYou.toFixed(2)}
                  </Text>
                </View>
                
                <View style={styles.dividerVertical} />

                <View style={styles.metricColumn}>
                  <Text style={styles.metricLabel}>You owe</Text>
                  <Text style={[styles.metricValue, styles.negativeRed]}>
                    ${totalYouOwe.toFixed(2)}
                  </Text>
                </View>
              </View>
            )}
          </View>
        )}
      </ScrollView>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  safeArea: { flex: 1, backgroundColor: "#0b0c1a" },
  headerRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    paddingHorizontal: 25,
    paddingTop: 20,
    paddingBottom: 10,
  },
  brandHeader: {
    fontFamily: "CormorantGaramond_600SemiBold",
    fontSize: 36,
    color: "#ffffff",
  },
  friendsHeaderBtn: {
    width: 44,
    height: 44,
    borderRadius: 22,
    backgroundColor: 'rgba(255,255,255,0.05)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.1)',
    justifyContent: 'center',
    alignItems: 'center',
  },
  scrollContainer: { paddingHorizontal: 20, paddingTop: 10 },
  summaryCard: {
    backgroundColor: "#12132a",
    borderRadius: 24,
    padding: 24,
    borderWidth: 1,
    borderColor: "rgba(255,255,255,0.07)",
  },
  welcomeText: {
    fontFamily: "Outfit_600SemiBold",
    fontSize: 22,
    color: "#ffffff",
    marginBottom: 12,
  },
  secondaryCardText: {
    fontFamily: "Outfit_300Light",
    fontSize: 15,
    color: "rgba(255,255,255,0.65)",
    lineHeight: 22,
  },
  financialMetricsContainer: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    marginTop: 15,
  },
  metricColumn: { flex: 1, alignItems: "center" },
  metricLabel: {
    fontFamily: "Outfit_500Medium",
    fontSize: 13,
    color: "rgba(255,255,255,0.38)",
    textTransform: "uppercase",
    letterSpacing: 1,
    marginBottom: 6,
  },
  metricValue: { fontFamily: "Outfit_600SemiBold", fontSize: 24 },
  positiveGreen: { color: "#34C759" },
  negativeRed: { color: "#FF3B30" },
  dividerVertical: { width: 1, height: 40, backgroundColor: "rgba(255,255,255,0.1)" },
});