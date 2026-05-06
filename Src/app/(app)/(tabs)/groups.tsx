import { useCallback, useState } from "react";
import { useRouter, useFocusEffect } from "expo-router";
import { View, Text, StyleSheet, FlatList, TouchableOpacity, Alert } from "react-native"
import { SafeAreaView } from "react-native-safe-area-context";
import { supabase } from "../../../utils/supabase";
import { useAuthStore } from "../../../utils/authStore";

type Group = {
  id: string;
  name: string;
  amountOwed: number;
  amountToPay: number;
};

export default function Groups() {
  const router = useRouter();
  const { session } = useAuthStore();
  
  const [groups, setGroups] = useState<Group[]>([]);
  const [isRefreshing, setIsRefreshing] = useState(false);

  const goToCreateGroup = () => { router.push('/create-group') };

  const fetchGroups = async () => {
    if (!session?.user) return;
    setIsRefreshing(true);

    const { data, error } = await supabase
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

    if (error) {
      console.error("Error fetching groups:", error);
      Alert.alert("Error", "Could not load your groups.");
    } else if (data) {
      const formattedGroups: Group[] = data.map((item: any) => ({
        id: item.groups.id,
        name: item.groups.name,
        amountOwed: 0,  
        amountToPay: 0  
      }));
      
      setGroups(formattedGroups);
    }
    
    setIsRefreshing(false);
  };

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
        <Text style={styles.groupName}>{item.name}</Text>
        <Text>Amount Owed: ${item.amountOwed}</Text>
        <Text>Amount To Pay: ${item.amountToPay}</Text>
      </TouchableOpacity>
    );
  };

  return (
    <SafeAreaView style={styles.SafeAreaView}>
      <View style={styles.container}>

        <View style={styles.headerContainer}>
          <Text style={styles.headerTitle}>Groups</Text>

          {/* Corrected "Add Friend" Button */}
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
              onRefresh={fetchGroups} 
              refreshing={isRefreshing}
            />
          )}
        </View>

        {/* New Native Floating Action Button for Create Group */}
        <TouchableOpacity style={styles.fab} onPress={goToCreateGroup}>
          <Text style={styles.fabText}>+ New Group</Text>
        </TouchableOpacity>

      </View>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  SafeAreaView:{
    backgroundColor: '#87CEEB',
    flex: 1
  },
  container: {
    flex: 1,
    paddingHorizontal:16,
  },
  headerContainer: {
    alignItems: 'center', // Changed to center so the text aligns nicely
    flexDirection: 'row',
    justifyContent: 'space-between',
    paddingVertical: 10,
    marginBottom: 10,
  },
  headerTitle: {
    fontSize: 28, // Made slightly larger to match Android headers
    fontWeight: 'bold',
  },
  addFriendText: {
    fontSize: 16,
    fontWeight: 'bold',
    color: '#0056b3', // Darker blue to stand out against the sky blue background
  },
  FlatList: {
    flex: 1,
  },
  card: {
    marginVertical: 8,
    flex: 1, // Allows cards to space evenly in columns
    marginHorizontal: 4,
    padding: 18,
    borderWidth: 2,
    borderRadius: 12,
    backgroundColor: 'white',
    aspectRatio: 1,
  },
  groupName: {
    fontWeight: 'bold',
    marginBottom: 8,
    fontSize: 16,
  },
  emptyText: {
    textAlign: 'center',
    marginTop: 50,
    fontSize: 16,
    color: '#555',
  },
  // Styles for the new Floating Action Button
  fab: {
    position: 'absolute',
    bottom: 20,
    right: 20,
    backgroundColor: '#007AFF',
    paddingVertical: 15,
    paddingHorizontal: 20,
    borderRadius: 30,
    elevation: 5, // Adds native shadow on Android
    shadowColor: '#000', // Adds shadow on iOS
    shadowOffset: { width: 0, height: 2 },
    shadowOpacity: 0.3,
    shadowRadius: 3,
  },
  fabText: {
    color: 'white',
    fontWeight: 'bold',
    fontSize: 16,
  }
});