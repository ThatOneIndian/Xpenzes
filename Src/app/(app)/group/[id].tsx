import { useState, useCallback } from 'react';
import { View, Text, StyleSheet, FlatList, TouchableOpacity, ActivityIndicator, Alert } from 'react-native';
import { useLocalSearchParams, Stack, useRouter, useFocusEffect } from 'expo-router';
import { supabase } from '../../../utils/supabase';
import { Ionicons } from '@expo/vector-icons';

// Defining what our member data looks like
type Member = {
  user_id: string;
  full_name: string;
};

export default function GroupDetailsScreen() {
  const router = useRouter();
  const { id, name } = useLocalSearchParams(); 
  
  const [members, setMembers] = useState<Member[]>([]);
  const [isLoading, setIsLoading] = useState(true);

  // 1. Fetch the members from Supabase
  const fetchGroupDetails = async () => {
    setIsLoading(true);

    // We query group_members, but ask Supabase to grab the joined profile data!
    const { data, error } = await supabase
      .from('group_members')
      .select(`
        user_id,
        profiles (
          full_name
        )
      `)
      .eq('group_id', id);

    if (error) {
      console.error("Error fetching members:", error);
      Alert.alert("Error", "Could not load group members.");
    } else if (data) {
      // Map the nested database response into a clean array
      const formattedMembers = data.map((item: any) => ({
        user_id: item.user_id,
        full_name: item.profiles?.full_name || 'Unknown User',
      }));
      setMembers(formattedMembers);
    }
    
    setIsLoading(false);
  };

  // Run the fetch every time this screen opens
  useFocusEffect(
    useCallback(() => {
      fetchGroupDetails();
    }, [id])
  );

  // 2. Render each member as a simple row
  const renderMember = ({ item }: { item: Member }) => (
    <View style={styles.memberRow}>
      <View style={styles.avatarPlaceholder}>
        <Text style={styles.avatarText}>{item.full_name.charAt(0).toUpperCase()}</Text>
      </View>
      <Text style={styles.memberName}>{item.full_name}</Text>
    </View>
  );

  return (
    <View style={styles.container}>
      {/* Dynamic Header: This automatically changes the top bar title! */}
      <Stack.Screen options={{ title: (name as string) || 'Group Details' }} />

      {/* --- MEMBERS SECTION --- */}
      <View style={styles.sectionHeader}>
        <Text style={styles.sectionTitle}>Members</Text>
        <TouchableOpacity style={styles.inviteButton}>
          <Ionicons name="person-add" size={18} color="#007AFF" />
          <Text style={styles.inviteText}>Invite</Text>
        </TouchableOpacity>
      </View>

      {isLoading ? (
        <ActivityIndicator size="large" color="#007AFF" style={{ marginTop: 20 }} />
      ) : (
        <View style={styles.membersListContainer}>
          <FlatList
            data={members}
            renderItem={renderMember}
            keyExtractor={(item) => item.user_id}
            horizontal={true} // Displays members in a side-scrolling row!
            showsHorizontalScrollIndicator={false}
            contentContainerStyle={{ paddingHorizontal: 20 }}
          />
        </View>
      )}

      {/* --- LEDGER / EXPENSES SECTION (Placeholder for now) --- */}
      <View style={styles.ledgerSection}>
        <Text style={styles.sectionTitle}>Recent Expenses</Text>
        <View style={styles.emptyLedger}>
          <Ionicons name="receipt-outline" size={48} color="#ccc" />
          <Text style={styles.emptyLedgerText}>No expenses yet.</Text>
          <Text style={styles.emptyLedgerSubtext}>Add an expense to get started!</Text>
        </View>
      </View>

      {/* --- ADD EXPENSE FLOATING BUTTON --- */}
      <TouchableOpacity 
        style={styles.addExpenseButton}
        onPress={() => console.log("Navigate to Add Expense Form")}
      >
        <Ionicons name="add" size={24} color="#fff" />
        <Text style={styles.addExpenseButtonText}>Add Expense</Text>
      </TouchableOpacity>

    </View>
  );
}

const styles = StyleSheet.create({
  container: {
    flex: 1,
    backgroundColor: '#f4f4f4',
  },
  sectionHeader: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    paddingHorizontal: 20,
    paddingTop: 20,
    paddingBottom: 10,
  },
  sectionTitle: {
    fontSize: 18,
    fontWeight: 'bold',
    color: '#333',
  },
  inviteButton: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: '#e6f0ff',
    paddingHorizontal: 12,
    paddingVertical: 6,
    borderRadius: 20,
  },
  inviteText: {
    color: '#007AFF',
    fontWeight: '600',
    marginLeft: 4,
  },
  membersListContainer: {
    height: 80, // Keeps the horizontal list contained
  },
  memberRow: {
    alignItems: 'center',
    marginRight: 15,
    width: 70, // Forces long names to wrap neatly
  },
  avatarPlaceholder: {
    width: 50,
    height: 50,
    borderRadius: 25,
    backgroundColor: '#007AFF',
    justifyContent: 'center',
    alignItems: 'center',
    marginBottom: 5,
  },
  avatarText: {
    color: '#fff',
    fontSize: 20,
    fontWeight: 'bold',
  },
  memberName: {
    fontSize: 12,
    color: '#333',
    textAlign: 'center',
  },
  ledgerSection: {
    flex: 1,
    backgroundColor: '#fff',
    marginTop: 10,
    borderTopLeftRadius: 20,
    borderTopRightRadius: 20,
    padding: 20,
  },
  emptyLedger: {
    flex: 1,
    justifyContent: 'center',
    alignItems: 'center',
  },
  emptyLedgerText: {
    fontSize: 18,
    fontWeight: '600',
    color: '#555',
    marginTop: 10,
  },
  emptyLedgerSubtext: {
    fontSize: 14,
    color: '#888',
    marginTop: 5,
  },
  addExpenseButton: {
    position: 'absolute',
    bottom: 30,
    alignSelf: 'center',
    backgroundColor: '#007AFF',
    flexDirection: 'row',
    alignItems: 'center',
    paddingVertical: 15,
    paddingHorizontal: 30,
    borderRadius: 30,
    shadowColor: '#000',
    shadowOffset: { width: 0, height: 4 },
    shadowOpacity: 0.3,
    shadowRadius: 5,
    elevation: 8,
  },
  addExpenseButtonText: {
    color: '#fff',
    fontSize: 18,
    fontWeight: 'bold',
    marginLeft: 8,
  }
});