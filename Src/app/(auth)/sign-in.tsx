import { useState } from "react";
import { View, Text, StyleSheet, TextInput, TouchableOpacity, ActivityIndicator, KeyboardAvoidingView, Platform } from "react-native";
import GoogleSignIn from "../../components/GoogleSignIn";
import Starfield from "../../components/Starfield";
import { supabase } from "../../utils/supabase";

export default function SignInScreen() {
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [isSignUp, setIsSignUp] = useState(false);
  const [loading, setLoading] = useState(false);
  const [errorMsg, setErrorMsg] = useState("");

  const handleEmailAuth = async () => {
    if (!email || !password) {
      setErrorMsg("Please enter both email and password.");
      return;
    }
    
    setLoading(true);
    setErrorMsg("");

    if (isSignUp) {
      const { error } = await supabase.auth.signUp({ email, password });
      if (error) {
        setErrorMsg(error.message);
      } else {
        // If email confirmation is required in your Supabase settings, tell the user:
        setErrorMsg("Success! Please check your email to confirm your account.");
      }
    } else {
      const { error } = await supabase.auth.signInWithPassword({ email, password });
      if (error) setErrorMsg(error.message);
    }
    
    setLoading(false);
  };

  return (
    <KeyboardAvoidingView 
      style={styles.container} 
      behavior={Platform.OS === "ios" ? "padding" : "height"}
    >
      <Starfield />
      <View style={styles.content}>
        <View style={styles.logoMark}><Text style={styles.logoMarkText}>💸</Text></View>
        <Text style={styles.title}>Xpenzes</Text>
        <Text style={styles.subtitle}>split expenses, not friendships</Text>
        
        <View style={styles.formContainer}>
          <TextInput
            style={styles.input}
            placeholder="Email"
            placeholderTextColor="rgba(255,255,255,0.38)"
            value={email}
            onChangeText={setEmail}
            autoCapitalize="none"
            keyboardType="email-address"
          />
          <TextInput
            style={styles.input}
            placeholder="Password"
            placeholderTextColor="rgba(255,255,255,0.38)"
            value={password}
            onChangeText={setPassword}
            secureTextEntry
          />

          {errorMsg ? <Text style={styles.errorText}>{errorMsg}</Text> : null}

          <TouchableOpacity 
            style={styles.primaryButton} 
            onPress={handleEmailAuth}
            disabled={loading}
          >
            {loading ? (
              <ActivityIndicator color="#0b0c1a" />
            ) : (
              <Text style={styles.primaryButtonText}>
                {isSignUp ? "Create Account" : "Sign In"}
              </Text>
            )}
          </TouchableOpacity>

          <TouchableOpacity onPress={() => setIsSignUp(!isSignUp)} style={styles.toggleButton}>
            <Text style={styles.toggleText}>
              {isSignUp ? "Already have an account? Sign In" : "Don't have an account? Sign Up"}
            </Text>
          </TouchableOpacity>
        </View>

        <View style={styles.dividerContainer}>
          <View style={styles.dividerLine} />
          <Text style={styles.dividerText}>OR</Text>
          <View style={styles.dividerLine} />
        </View>
        
        <View style={styles.buttonContainer}>
          <GoogleSignIn />
        </View>
      </View>
    </KeyboardAvoidingView>
  );
}

const styles = StyleSheet.create({
  container: { flex: 1, backgroundColor: '#0b0c1a' },
  content: { flex: 1, justifyContent: "center", alignItems: "center", padding: 30, zIndex: 1 },
  logoMark: { width: 64, height: 64, borderRadius: 16, backgroundColor: 'rgba(124,158,248,0.1)', borderWidth: 1, borderColor: 'rgba(124,158,248,0.2)', justifyContent: 'center', alignItems: 'center', marginBottom: 20 },
  logoMarkText: { fontSize: 32 },
  title: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 48, color: '#ffffff', marginBottom: 10, letterSpacing: 0.5 },
  subtitle: { fontFamily: 'Outfit_300Light', fontSize: 16, color: 'rgba(255,255,255,0.65)', fontStyle: 'italic', marginBottom: 40 },
  
  formContainer: { width: '100%', marginBottom: 20 },
  input: { 
    fontFamily: 'Outfit_400Regular',
    backgroundColor: 'rgba(255,255,255,0.05)',
    borderWidth: 1, 
    borderColor: 'rgba(255,255,255,0.1)', 
    padding: 16, 
    marginBottom: 15, 
    borderRadius: 12,
    color: '#ffffff',
    fontSize: 16,
  },
  primaryButton: {
    backgroundColor: '#7c9ef8',
    paddingVertical: 16,
    borderRadius: 12,
    alignItems: 'center',
    marginBottom: 15,
  },
  primaryButtonText: {
    fontFamily: 'Outfit_600SemiBold',
    color: '#0b0c1a',
    fontSize: 16,
  },
  toggleButton: { alignItems: 'center', paddingVertical: 10 },
  toggleText: {
    fontFamily: 'Outfit_500Medium',
    color: '#7c9ef8',
    fontSize: 14,
  },
  errorText: {
    fontFamily: 'Outfit_500Medium',
    color: '#FF3B30',
    marginBottom: 15,
    textAlign: 'center',
  },

  dividerContainer: { flexDirection: 'row', alignItems: 'center', width: '100%', marginBottom: 20 },
  dividerLine: { flex: 1, height: 1, backgroundColor: 'rgba(255,255,255,0.1)' },
  dividerText: { fontFamily: 'Outfit_500Medium', color: 'rgba(255,255,255,0.38)', marginHorizontal: 15, fontSize: 12 },
  
  buttonContainer: { width: '100%' }
});