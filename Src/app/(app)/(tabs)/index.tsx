import { useRouter } from 'expo-router';
import { Text, View, StyleSheet, TouchableOpacity } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { Ionicons } from '@expo/vector-icons';
import { useAuthStore } from "../../../utils/authStore";

export default function Home() {
  const router = useRouter();
  const { session } = useAuthStore();

  // Extract the name from Google metadata, or fallback to the email prefix
  const displayName = 
    session?.user?.user_metadata?.full_name?.split(' ')[0] || 
    session?.user?.email?.split('@')[0] || 
    "User";

  return (
    <SafeAreaView style={styles.container}>
      {/* HEADER ROW */}
      <View style={styles.header}>
        <Text style={styles.headerTitle}>Xpenzes</Text>
        
        {/* Your new Add Friend Icon! */}
        <TouchableOpacity 
          style={styles.iconButton} 
          onPress={() => router.push('/group/add-friend')} // Fixed path
        >
          <Ionicons name="person-add-outline" size={28} color="#333" />
        </TouchableOpacity>
      </View>

      <View style={styles.content}>
        <View style={styles.welcomeCard}>
          <Text style={styles.welcomeText}>Welcome back, {displayName}!</Text>
          <Text style={styles.subText}>Your financial summary will appear here once you have active expenses.</Text>
        </View>
      </View>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#87ceeb' },
  header: { 
    flexDirection: 'row', 
    justifyContent: 'space-between', 
    alignItems: 'center', 
    paddingHorizontal: 25, 
    paddingTop: 10, 
    paddingBottom: 20 
  },
  headerTitle: { fontSize: 32, fontWeight: 'bold', color: '#333' },
  iconButton: { 
    backgroundColor: 'rgba(255,255,255,0.3)', 
    padding: 8, 
    borderRadius: 12 
  },
  content: { flex: 1, paddingHorizontal: 20 },
  welcomeCard: {
    backgroundColor: '#fff',
    padding: 25,
    borderRadius: 20,
    shadowColor: '#000',
    shadowOffset: { width: 0, height: 4 },
    shadowOpacity: 0.1,
    shadowRadius: 8,
    elevation: 5
  },
  welcomeText: { fontSize: 20, fontWeight: 'bold', color: '#333', marginBottom: 10 },
  subText: { fontSize: 15, color: '#666', lineHeight: 22 }
});