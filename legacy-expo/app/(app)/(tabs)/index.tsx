import { useState, useCallback } from "react";
import { View, Text, StyleSheet, TouchableOpacity, ScrollView, RefreshControl, ActivityIndicator, Keyboard, TouchableWithoutFeedback } from "react-native";
import { SafeAreaView } from "react-native-safe-area-context";
import { useFocusEffect, useRouter } from "expo-router";
import { supabase } from "../../../utils/supabase";
import { useAuthStore } from "../../../utils/authStore";
import Starfield from "../../../components/Starfield";
import { Ionicons } from '@expo/vector-icons';
import { CURRENCIES, formatMoney } from "../../../utils/currency";
import { getCategory } from "../../../utils/categories";
import { usePrefsStore } from "../../../utils/prefsStore";
import { computePairDebts, summarizeForUser, PairDebt } from "../../../utils/balances";

// Amounts are kept per original currency and only converted to the home currency when shown
type ByCurrency = Record<string, number>;
type CategorySpend = { id: string; amounts: ByCurrency };

export default function HomeScreen() {
  const { session } = useAuthStore();
  const router = useRouter();
  const [firstName, setFirstName] = useState("");
  // Open debts between people; totals are converted to the home currency when shown
  const [debts, setDebts] = useState<PairDebt[]>([]);
  const [totalLifetimePaid, setTotalLifetimePaid] = useState<ByCurrency>({});
  const [currencyBreakdown, setCurrencyBreakdown] = useState<{code: string, symbol: string, net: number}[]>([]);
  const [isLoading, setIsLoading] = useState(true);
  const [refreshing, setRefreshing] = useState(false);
  const [monthSpending, setMonthSpending] = useState<CategorySpend[]>([]);
  const { homeCurrency, toHome } = usePrefsStore();
  const sumInHome = (amounts: ByCurrency) =>
    Object.entries(amounts).reduce((sum, [code, value]) => sum + toHome(value, code), 0);

  const fetchGlobalFinancials = async () => {
    if (!session?.user) return;
    
    let userDisplayName = session.user.user_metadata?.full_name;
    if (!userDisplayName) {
      const { data: prof } = await supabase
        .from('profiles')
        .select('full_name, username')
        .eq('id', session.user.id)
        .single();
      userDisplayName = prof?.full_name || prof?.username || "there";
    }
    setFirstName(userDisplayName.split(" ")[0].toLowerCase());

    // 1. Fetch group mappings
    const { data: memberData } = await supabase
      .from('group_members')
      .select('group_id')
      .eq('user_id', session.user.id)
      .eq('status', 'accepted');

    if (!memberData || memberData.length === 0) {
      setDebts([]);
      setTotalLifetimePaid({});
      setCurrencyBreakdown([]);
      setMonthSpending([]);
      setIsLoading(false);
      return;
    }

    const groupIds = memberData.map(m => m.group_id);

    // 2. Fetch expenses including historical exchange rate captured at time of expense addition
    const { data: expensesData } = await supabase
      .from('expenses')
      .select('id, group_id, paid_by, amount, currency, exchange_rate_to_usd, category, description, created_at')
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

    // 3. Who owes whom (single-currency debts stay in their own currency)
    setDebts(computePairDebts(expensesData || [], splitsData));

    const lifetimePaid: ByCurrency = {};
    
    // Track detailed non-converted currency matrices for accurate itemization tabs
    const nativeNetMap: Record<string, number> = { USD: 0, JPY: 0, EUR: 0, GBP: 0 };

    groupIds.forEach(groupId => {
      const targetExpenses = expensesData?.filter(e => e.group_id === groupId) || [];
      const targetExpenseIds = targetExpenses.map(e => e.id);
      const targetSplits = splitsData.filter(s => targetExpenseIds.includes(s.expenses_id));

      targetExpenses.forEach(exp => {
        const curr = exp.currency || 'USD';
        const val = Number(exp.amount) || 0;
        if (exp.paid_by === session.user.id) {
          lifetimePaid[curr] = (lifetimePaid[curr] || 0) + val;
          if (nativeNetMap[curr] !== undefined) nativeNetMap[curr] += val;
        }
      });

      targetSplits.forEach(split => {
        if (split.user_id === session.user.id) {
          const parentExpense = expensesData?.find((e: any) => e.id === split.expenses_id);
          const curr = parentExpense?.currency || 'USD';
          const oweVal = Number(split.amount_owed) || 0;
          if (nativeNetMap[curr] !== undefined) nativeNetMap[curr] -= oweVal;
        }
      });
    });

    // Format active breakdowns for rendering UI sub-rows
    const breakdownList = CURRENCIES.map(curr => ({
      code: curr.code,
      symbol: curr.symbol,
      net: nativeNetMap[curr.code]
    })).filter(item => Math.abs(item.net) >= 0.01);

    // This month's spending = your share of expenses created this month, by category (settlements excluded)
    const monthStart = new Date();
    monthStart.setDate(1);
    monthStart.setHours(0, 0, 0, 0);
    const spendByCategory: Record<string, ByCurrency> = {};
    splitsData.forEach(split => {
      if (split.user_id !== session.user.id) return;
      const parent: any = expensesData?.find((e: any) => e.id === split.expenses_id);
      if (!parent || !parent.created_at || new Date(parent.created_at) < monthStart) return;
      const isSettlement = parent.category === 'settlement' || String(parent.description || '').startsWith('💸');
      if (isSettlement) return;
      const cat = parent.category || 'general';
      const code = parent.currency || 'USD';
      spendByCategory[cat] = spendByCategory[cat] || {};
      spendByCategory[cat][code] = (spendByCategory[cat][code] || 0) + (Number(split.amount_owed) || 0);
    });
    setMonthSpending(
      Object.entries(spendByCategory).map(([id, amounts]) => ({ id, amounts }))
    );

    setTotalLifetimePaid(lifetimePaid);
    setCurrencyBreakdown(breakdownList);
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

  const { owed: totalOwedToYou, owe: totalYouOwe } = session?.user
    ? summarizeForUser(debts, session.user.id, toHome)
    : { owed: 0, owe: 0 };

  // This month's spending per category, converted to the home currency, biggest first
  const spendingRows = monthSpending
    .map(item => ({ id: item.id, value: sumInHome(item.amounts) }))
    .filter(item => item.value > 0.005)
    .sort((a, b) => b.value - a.value);

  // Math helper for structural percentage visuals
  const totalBalancePool = totalOwedToYou + totalYouOwe;
  const owedPercentage = totalBalancePool > 0 ? (totalOwedToYou / totalBalancePool) * 100 : 50;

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
        keyboardShouldPersistTaps="handled"
        showsVerticalScrollIndicator={false}
        refreshControl={
          <RefreshControl refreshing={refreshing} onRefresh={onRefresh} tintColor="#7c9ef8" colors={["#7c9ef8"]} progressBackgroundColor="#12132a" />
        }
      >
        {isLoading ? (
          <ActivityIndicator size="large" color="#7c9ef8" style={{ marginTop: 40 }} />
        ) : (
          <View style={{ gap: 20 }}>
            {/* MAIN BALANCE SUMMARY CARD */}
            <View style={styles.summaryCard}>
              <Text style={styles.welcomeText}>Welcome back, {firstName}.</Text>
              
              {totalOwedToYou < 0.005 && totalYouOwe < 0.005 ? (
                <Text style={styles.secondaryCardText}>
                  Your financial summary will appear here once you have active expenses.
                </Text>
              ) : (
                <View>
                  <View style={styles.financialMetricsContainer}>
                    <View style={styles.metricColumn}>
                      <Text style={styles.metricLabel}>Total Owed To You</Text>
                      <Text style={[styles.metricValue, styles.positiveGreen]}>
                        {formatMoney(totalOwedToYou, homeCurrency)}
                      </Text>
                      <Text style={styles.conversionLabel}>Shown in {homeCurrency}</Text>
                    </View>
                    
                    <View style={styles.dividerVertical} />

                    <View style={styles.metricColumn}>
                      <Text style={styles.metricLabel}>Total You Owe</Text>
                      <Text style={[styles.metricValue, styles.negativeRed]}>
                        {formatMoney(totalYouOwe, homeCurrency)}
                      </Text>
                      <Text style={styles.conversionLabel}>Shown in {homeCurrency}</Text>
                    </View>
                  </View>

                  {/* CUSTOM GLASSMORPHIC RATIO VISUAL GRAPH */}
                  <View style={styles.graphTrack}>
                    <View style={[styles.graphFillOwed, { width: `${owedPercentage}%` }]} />
                  </View>
                </View>
              )}
            </View>

            {/* LIFETIME METRICS AND INSIGHTS CARD */}
            <View style={styles.statsCard}>
               <Text style={styles.cardHeaderTitle}>Network Insights</Text>
               <View style={styles.statMetricRow}>
                  <View style={styles.iconContainer}>
                     <Ionicons name="wallet-outline" size={20} color="#7c9ef8" />
                  </View>
                  <View style={{flex: 1}}>
                     <Text style={styles.statSubLabel}>Total Fronted Capital</Text>
                     <Text style={styles.statMainValue}>{formatMoney(sumInHome(totalLifetimePaid), homeCurrency)}</Text>
                  </View>
               </View>
            </View>

            {/* THIS MONTH'S SPENDING BY CATEGORY */}
            <View style={styles.statsCard}>
              <View style={styles.spendHeaderRow}>
                <Text style={[styles.cardHeaderTitle, { marginBottom: 0 }]}>This Month's Spending</Text>
                <Text style={styles.spendTotal}>
                  {formatMoney(spendingRows.reduce((sum, item) => sum + item.value, 0), homeCurrency)}
                </Text>
              </View>
              {spendingRows.length === 0 ? (
                <Text style={styles.secondaryCardText}>Your share of this month's expenses will show up here.</Text>
              ) : (
                spendingRows.map((item) => {
                  const cat = getCategory(item.id);
                  const maxValue = spendingRows[0].value || 1;
                  return (
                    <View key={`spend-${item.id}`} style={styles.spendRow}>
                      <View style={styles.spendLabelRow}>
                        <Ionicons name={cat.icon} size={14} color={cat.color} />
                        <Text style={styles.spendLabel}>{cat.label}</Text>
                        <Text style={styles.spendAmount}>{formatMoney(item.value, homeCurrency)}</Text>
                      </View>
                      <View style={styles.spendTrack}>
                        <View style={[styles.spendFill, { width: `${Math.max(4, (item.value / maxValue) * 100)}%`, backgroundColor: cat.color }]} />
                      </View>
                    </View>
                  );
                })
              )}
            </View>

            {/* DETAILED NATIVE CURRENCY ITEMIZATION TRACKER */}
            {currencyBreakdown.length > 0 && (
              <View style={styles.statsCard}>
                <Text style={styles.cardHeaderTitle}>Balance by Currency</Text>
                {currencyBreakdown.map((item) => {
                  const isPositive = item.net > 0;
                  const fractionDigits = item.code === 'JPY' ? 0 : 2;
                  return (
                    <View key={item.code} style={styles.currencyBreakdownRow}>
                      <Text style={styles.currencyCodeText}>{item.code}</Text>
                      <Text style={[styles.currencyAmtText, isPositive ? styles.positiveGreen : styles.negativeRed]}>
                        {isPositive ? '+' : ''}{item.symbol}{item.net.toFixed(fractionDigits)}
                      </Text>
                    </View>
                  );
                })}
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
  headerRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', paddingHorizontal: 25, paddingTop: 20, paddingBottom: 10 },
  brandHeader: { fontFamily: "CormorantGaramond_600SemiBold", fontSize: 36, color: "#ffffff" },
  friendsHeaderBtn: { width: 44, height: 44, borderRadius: 22, backgroundColor: 'rgba(255,255,255,0.05)', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)', justifyContent: 'center', alignItems: 'center' },
  scrollContainer: { paddingHorizontal: 20, paddingTop: 10, paddingBottom: 40 },
  summaryCard: { backgroundColor: "#12132a", borderRadius: 24, padding: 24, borderWidth: 1, borderColor: "rgba(255,255,255,0.07)" },
  welcomeText: { fontFamily: "Outfit_600SemiBold", fontSize: 22, color: "#ffffff", marginBottom: 12 },
  secondaryCardText: { fontFamily: "Outfit_300Light", fontSize: 15, color: "rgba(255,255,255,0.65)", lineHeight: 22 },
  financialMetricsContainer: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", marginTop: 5, marginBottom: 20 },
  metricColumn: { flex: 1, alignItems: "center" },
  metricLabel: { fontFamily: "Outfit_500Medium", fontSize: 11, color: "rgba(255,255,255,0.38)", textTransform: "uppercase", letterSpacing: 1, marginBottom: 4 },
  metricValue: { fontFamily: "Outfit_600SemiBold", fontSize: 24 },
  conversionLabel: { fontFamily: "Outfit_300Light", fontSize: 10, color: "rgba(255,255,255,0.25)", marginTop: 2 },
  positiveGreen: { color: "#34C759" },
  negativeRed: { color: "#FF3B30" },
  dividerVertical: { width: 1, height: 45, backgroundColor: "rgba(255,255,255,0.1)" },
  
  // Custom Visual Graph Line Components
  graphTrack: { height: 6, width: '100%', backgroundColor: '#FF3B30', borderRadius: 3, overflow: 'hidden', marginTop: 5 },
  graphFillOwed: { height: '100%', backgroundColor: '#34C759' },

  // Stats Card System
  statsCard: { backgroundColor: '#12132a', borderRadius: 20, padding: 20, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)' },
  cardHeaderTitle: { fontFamily: 'Outfit_500Medium', fontSize: 12, color: 'rgba(255,255,255,0.38)', textTransform: 'uppercase', letterSpacing: 1.5, marginBottom: 16 },
  statMetricRow: { flexDirection: 'row', alignItems: 'center', gap: 14 },
  iconContainer: { width: 40, height: 40, borderRadius: 12, backgroundColor: 'rgba(124,158,248,0.1)', justifyContent: 'center', alignItems: 'center', borderWidth: 1, borderColor: 'rgba(124,158,248,0.15)' },
  statSubLabel: { fontFamily: 'Outfit_400Regular', fontSize: 14, color: 'rgba(255,255,255,0.45)' },
  statMainValue: { fontFamily: 'Outfit_600SemiBold', fontSize: 20, color: '#ffffff', marginTop: 2 },
  
  currencyBreakdownRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', paddingVertical: 10, borderBottomWidth: 1, borderBottomColor: 'rgba(255,255,255,0.04)' },
  currencyCodeText: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
  currencyAmtText: { fontFamily: 'Outfit_600SemiBold', fontSize: 16 },

  // Monthly spending chart
  spendHeaderRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginBottom: 16 },
  spendTotal: { fontFamily: 'Outfit_600SemiBold', fontSize: 16, color: '#ffffff' },
  spendRow: { marginBottom: 12 },
  spendLabelRow: { flexDirection: 'row', alignItems: 'center', gap: 6, marginBottom: 6 },
  spendLabel: { fontFamily: 'Outfit_400Regular', fontSize: 14, color: 'rgba(255,255,255,0.8)', flex: 1 },
  spendAmount: { fontFamily: 'Outfit_600SemiBold', fontSize: 14, color: '#ffffff' },
  spendTrack: { height: 6, borderRadius: 3, backgroundColor: 'rgba(255,255,255,0.06)', overflow: 'hidden' },
  spendFill: { height: '100%', borderRadius: 3 }
});