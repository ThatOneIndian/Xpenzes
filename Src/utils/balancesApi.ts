import { supabase } from './supabase';
import { computePairDebts, BalanceExpense, BalanceSplit, PairDebt } from './balances';

/** Loads expenses + splits for the given groups. */
export const fetchGroupLedger = async (
  groupIds: string[]
): Promise<{ expenses: (BalanceExpense & Record<string, any>)[]; splits: BalanceSplit[] }> => {
  if (groupIds.length === 0) return { expenses: [], splits: [] };

  const { data: expenses } = await supabase
    .from('expenses')
    .select('id, group_id, paid_by, amount, currency, exchange_rate_to_usd, category, description, created_at')
    .in('group_id', groupIds);
  if (!expenses || expenses.length === 0) return { expenses: [], splits: [] };

  const { data: splits } = await supabase
    .from('expense_splits')
    .select('expenses_id, user_id, amount_owed')
    .in('expenses_id', expenses.map((e) => e.id));

  return { expenses, splits: splits || [] };
};

/** Every open debt in the groups this user belongs to. */
export const fetchMyDebts = async (userId: string): Promise<PairDebt[]> => {
  const { data: memberships } = await supabase
    .from('group_members')
    .select('group_id')
    .eq('user_id', userId)
    .eq('status', 'accepted');
  const { expenses, splits } = await fetchGroupLedger((memberships || []).map((m) => m.group_id));
  return computePairDebts(expenses, splits);
};
