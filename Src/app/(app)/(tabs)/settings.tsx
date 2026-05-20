import { View, Text, StyleSheet, TouchableOpacity } from "react-native";
import { useAuthStore } from "../../../utils/authStore";
import { SafeAreaView } from "react-native-safe-area-context";
import { Ionicons } from '@expo/vector-icons';
import Starfield from '../../../components/Starfield';
import { useRouter } from "expo-router";

export default function SettingsScreen() {
    const { signOut, session } = useAuthStore();
    const router = useRouter();

    return (
        <SafeAreaView style={styles.container}>
            <Starfield />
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
                    <TouchableOpacity style={styles.settingRow} onPress={() => router.push('/profile')}>
                        <Ionicons name="person-outline" size={22} color="#7c9ef8" />
                        <Text style={styles.settingText}>Account Profile</Text>
                    </TouchableOpacity>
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
    container: { flex: 1, backgroundColor: '#0b0c1a' },
    header: { 
        paddingHorizontal: 25, 
        paddingTop: 10, 
        paddingBottom: 20 
    },
    headerTitle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 36, color: '#ffffff' },
    content: { flex: 1, paddingHorizontal: 20 },
    
    sectionCard: {
        backgroundColor: '#12132a',
        borderRadius: 20,
        padding: 20,
        marginBottom: 20,
        borderWidth: 1,
        borderColor: 'rgba(255,255,255,0.07)'
    },
    sectionTitle: { 
        fontFamily: 'Outfit_500Medium',
        fontSize: 13, 
        color: 'rgba(255,255,255,0.38)', 
        marginBottom: 15, 
        textTransform: 'uppercase', 
        letterSpacing: 1.5 
    },
    profileRow: { flexDirection: 'row', alignItems: 'center', gap: 15 },
    avatar: { 
        width: 50, height: 50, borderRadius: 25, 
        backgroundColor: 'rgba(124,158,248,0.15)', 
        borderWidth: 1, borderColor: 'rgba(124,158,248,0.3)',
        justifyContent: 'center', alignItems: 'center' 
    },
    userName: { fontFamily: 'Outfit_500Medium', fontSize: 18, color: '#ffffff' },
    userEmail: { fontFamily: 'Outfit_300Light', fontSize: 14, color: 'rgba(255,255,255,0.65)' },

    signOutBtn: { 
        flexDirection: 'row', alignItems: 'center', gap: 10, paddingVertical: 10
    },
    signOutText: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#FF3B30' },
    settingRow: { },
    settingText: { },
});