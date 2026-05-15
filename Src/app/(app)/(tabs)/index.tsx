import { useRouter } from 'expo-router';
import { Text, View, StyleSheet, TouchableOpacity } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { Ionicons } from '@expo/vector-icons';
import { useAuthStore } from "../../../utils/authStore";
import Starfield from '../../../components/Starfield';

export default function Home() {
  const router = useRouter();
  const { session } = useAuthStore();

  const displayName = 
    session?.user?.user_metadata?.full_name?.split(' ')[0] || 
    session?.user?.email?.split('@')[0] || 
    "User";

  return (
    <SafeAreaView style={styles.container}>
      <Starfield />
      <View style={styles.header}>
        <Text style={styles.headerTitle}>Xpenzes</Text>
        
        <TouchableOpacity 
          style={styles.iconButton} 
          onPress={() => router.push('/add-friend')} 
        >
          <Ionicons name="person-add-outline" size={22} color="#ffffff" />
        </TouchableOpacity>
      </View>

      <View style={styles.content}>
        <View style={styles.welcomeCard}>
          <Text style={styles.welcomeText}>Welcome back, {displayName}.</Text>
          <Text style={styles.subText}>Your financial summary will appear here once you have active expenses.</Text>
        </View>
      </View>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  header: { 
    flexDirection: 'row', 
    justifyContent: 'space-between', 
    alignItems: 'center', 
    paddingHorizontal: 25, 
    paddingTop: 10, 
    paddingBottom: 20 
  },
  headerTitle: { 
    fontFamily: 'CormorantGaramond_600SemiBold', // <-- NEW
    fontSize: 36, // Increased slightly for the serif font
    color: '#ffffff',
    letterSpacing: 0.5 
  },
  iconButton: { 
    backgroundColor: 'rgba(255,255,255,0.05)', 
    padding: 10, 
    borderRadius: 50,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.1)',
  },
  content: { flex: 1, paddingHorizontal: 20 },
  welcomeCard: {
    backgroundColor: '#12132a', 
    padding: 25,
    borderRadius: 20,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.07)', 
  },
  welcomeText: { 
    fontFamily: 'Outfit_500Medium', // <-- NEW
    fontSize: 22, 
    color: '#ffffff', 
    marginBottom: 10 
  },
  subText: { 
    fontFamily: 'Outfit_300Light', // <-- NEW
    fontSize: 16, 
    color: 'rgba(255,255,255,0.65)', 
    lineHeight: 24 
  }
});