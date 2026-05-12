import { View, Text, StyleSheet, TouchableOpacity } from "react-native";
import { useAuthStore } from "../../../utils/authStore";
import { SafeAreaView } from "react-native-safe-area-context";
import Ionicons from '@expo/vector-icons/Ionicons';

export default function SettingsScreen() {
    const { signOut, session } = useAuthStore();

    return (
        <SafeAreaView style={styles.container}>
            {/* HEADER */}
            <View style={styles.header}>
                <Text style={styles.headerTitle}>Settings</Text>
            </View>

            <View style={styles.content}>
                {/* PROFILE SECTION */}
                <View style={styles.sectionCard}>
                    <Text style={styles.sectionTitle}>Account</Text>
                    <View style={styles.profileRow}>
                        <View style={styles.avatar}>
                            <Ionicons name="person" size={24} color="#fff" />
                        </View>
                        <View>
                            <Text style={styles.userName}>
                                {session?.user?.email?.split('@')[0] || 'User'}
                            </Text>
                            <Text style={styles.userEmail}>{session?.user?.email}</Text>
                        </View>
                    </View>
                </View>

                {/* ACTIONS SECTION */}
                <View style={styles.sectionCard}>
                    <Text style={styles.sectionTitle}>Actions</Text>
                    <TouchableOpacity style={styles.signOutBtn} onPress={signOut}>
                        <Ionicons name="log-out-outline" size={20} color="#FF3B30" />
                        <Text style={styles.signOutText}>Sign Out</Text>
                    </TouchableOpacity>
                </View>
            </View>
        </SafeAreaView>
    );
}

const styles = StyleSheet.create({
    container: { flex: 1, backgroundColor: '#87ceeb' },
    header: { 
        paddingHorizontal: 25, 
        paddingTop: 10, 
        paddingBottom: 20 
    },
    headerTitle: { fontSize: 32, fontWeight: 'bold', color: '#333' },
    content: { flex: 1, paddingHorizontal: 20 },
    
    sectionCard: {
        backgroundColor: '#fff',
        borderRadius: 20,
        padding: 20,
        marginBottom: 20,
        shadowColor: '#000',
        shadowOffset: { width: 0, height: 4 },
        shadowOpacity: 0.1,
        shadowRadius: 8,
        elevation: 5
    },
    sectionTitle: { 
        fontSize: 14, 
        fontWeight: '800', 
        color: '#666', 
        marginBottom: 15, 
        textTransform: 'uppercase', 
        letterSpacing: 1.5 
    },
    profileRow: { flexDirection: 'row', alignItems: 'center', gap: 15 },
    avatar: { 
        width: 50, 
        height: 50, 
        borderRadius: 25, 
        backgroundColor: '#007AFF', 
        justifyContent: 'center', 
        alignItems: 'center' 
    },
    userName: { fontSize: 18, fontWeight: 'bold', color: '#333' },
    userEmail: { fontSize: 14, color: '#888' },

    signOutBtn: { 
        flexDirection: 'row', 
        alignItems: 'center', 
        gap: 10,
        paddingVertical: 10
    },
    signOutText: { fontSize: 16, fontWeight: '600', color: '#FF3B30' }
});