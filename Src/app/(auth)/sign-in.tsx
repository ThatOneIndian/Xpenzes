import { View, Text, StyleSheet } from "react-native";
import GoogleSignIn from "../../components/GoogleSignIn";
import Starfield from "../../components/Starfield";

export default function SignInScreen() {
  return (
    <View style={styles.container}>
      <Starfield />
      <View style={styles.content}>
        <View style={styles.logoMark}><Text style={styles.logoMarkText}>💸</Text></View>
        <Text style={styles.title}>Xpenzes</Text>
        <Text style={styles.subtitle}>split expenses, not friendships</Text>
        
        <View style={styles.buttonContainer}>
          <GoogleSignIn />
        </View>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  content: { flex: 1, justifyContent: "center", alignItems: "center", padding: 30, zIndex: 1 },
  logoMark: { width: 64, height: 64, borderRadius: 16, backgroundColor: 'rgba(124,158,248,0.1)', borderWidth: 1, borderColor: 'rgba(124,158,248,0.2)', justifyContent: 'center', alignItems: 'center', marginBottom: 20 },
  logoMarkText: { fontSize: 32 },
  title: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 48, color: '#ffffff', marginBottom: 10, letterSpacing: 0.5 },
  subtitle: { fontFamily: 'Outfit_300Light', fontSize: 16, color: 'rgba(255,255,255,0.65)', fontStyle: 'italic', marginBottom: 60 },
  buttonContainer: { width: '100%', paddingHorizontal: 20 }
});