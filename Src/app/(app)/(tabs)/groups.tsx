import { useCallback, useState } from "react";
import { useRouter, useFocusEffect } from "expo-router";
import { View, Text, StyleSheet, FlatList, TouchableOpacity, Alert, RefreshControl} from "react-native"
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

export default function Groups() {
  const router = useRouter();
  const { session } = useAuthStore();
  
  const [groups, setGroups] = useState<Group[]>([]);
  const [isRefreshing, setIsRefreshing] = useState(false);

  const goToCreateGroup = () => { router.push('/create-group') };

  const onRefresh = useCallback(async () => {
        setIsRefreshing(true);
        await fetchGroups();
        setIsRefreshing(false);
    }, []);

  const fetchGroups = async () => {
    if (!session?.user) return;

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
        {/* ADDED STYLES HERE */}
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
    fontFamily: 'CormorantGaramond_600SemiBold', // <-- NEW
    fontSize: 36, 
    color: '#ffffff',
  },
  addFriendText: {
    fontFamily: 'Outfit_500Medium', // <-- NEW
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
    padding: 20,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.07)',
    borderRadius: 18,
    backgroundColor: '#12132a',
    aspectRatio: 1,
    justifyContent: 'center'
  },
  groupName: {
    fontFamily: 'Outfit_500Medium', // <-- NEW
    marginBottom: 8,
    fontSize: 18,
    color: '#ffffff',
  },
  cardSubText: {
    fontFamily: 'Outfit_300Light',
    fontSize: 14,
    color: 'rgba(255,255,255,0.65)', // This is the 'var(--soft)' from your CSS
    lineHeight: 22,
  },
  emptyText: {
    fontFamily: 'Outfit_300Light', // <-- NEW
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
    fontFamily: 'Outfit_600SemiBold', // <-- NEW
    color: '#0b0c1a', 
    fontSize: 15,
  }
});