import { useState } from 'react';
import { View, Text, TextInput, TouchableOpacity, StyleSheet, Image, ActivityIndicator } from 'react-native';
import { supabase } from '../../utils/supabase';
import { useAuthStore } from '../../utils/authStore';
import Starfield from '../../components/Starfield';

export default function CreateAccountScreen() {
  const { session, setHasProfile } = useAuthStore();

  const googleName = session?.user?.user_metadata?.full_name || '';
  const googleAvatar = session?.user?.user_metadata?.avatar_url || '';

  const [username, setUsername] = useState('');
  const [fullName, setFullName] = useState(googleName);
  const [loading, setLoading] = useState(false);
  const [errorMessage, setErrorMessage] = useState(''); 

  const handleCreateProfile = async () => {
    if (!session?.user) return;
    
    setErrorMessage('');
    const cleanUsername = username.trim().toLowerCase();

    // 1. Check if the username is empty
    if (!cleanUsername) {
      setErrorMessage("Please enter a username.");
      return;
    }

    setLoading(true);

    try {
      // 2. Query the database to see if the username already exists (using normalized lowercase)
      const { data: existingUser } = await supabase
        .from('profiles')
        .select('username')
        .eq('username', cleanUsername)
        .maybeSingle();

      if (existingUser) {
        setErrorMessage("This username has already been taken.");
        setLoading(false);
        return;
      }

      // 3. If the username is free, proceed with the insert
      const { error: insertError } = await supabase
        .from('profiles')
        .insert([
          {
            id: session.user.id, 
            username: cleanUsername,
            full_name: fullName.trim() || cleanUsername,
            profile_pic_url: googleAvatar, 
          }
        ]);

      if (insertError) {
        console.error("Error creating profile:", insertError);
        setErrorMessage(insertError.message || "Something went wrong saving your profile.");
      } else {
        setHasProfile(true); 
      }
    } catch (err: any) {
      console.error("Exception creating profile:", err);
      setErrorMessage("Network error saving profile.");
    } finally {
      setLoading(false);
    }
  };

  return (
    <View style={styles.container}>
      <Starfield />
      <Text style={styles.title}>Complete Your Profile</Text>

      {googleAvatar ? (
        <Image source={{ uri: googleAvatar }} style={styles.avatar} />
      ) : null}
      
      <TextInput
        style={styles.input}
        placeholder="Choose a Username"
        placeholderTextColor="rgba(255,255,255,0.38)"
        value={username}
        onChangeText={setUsername}
        autoCapitalize="none"
        autoCorrect={false}
      />
      
      <TextInput
        style={styles.input}
        placeholder="Full Name"
        placeholderTextColor="rgba(255,255,255,0.38)"
        value={fullName}
        onChangeText={setFullName}
      />

      {errorMessage ? (
        <Text style={styles.errorText}>{errorMessage}</Text>
      ) : null}
      
      <TouchableOpacity 
        style={[styles.primaryButton, loading && { opacity: 0.6 }]} 
        onPress={handleCreateProfile}
        disabled={loading}
      >
        {loading ? (
          <ActivityIndicator color="#0b0c1a" />
        ) : (
          <Text style={styles.primaryButtonText}>Save Profile</Text>
        )}
      </TouchableOpacity>
    </View>
  );
}

const styles = StyleSheet.create({
  container: { 
    flex: 1, 
    justifyContent: 'center', 
    alignItems: 'center', 
    padding: 30,
    backgroundColor: '#0b0c1a'
  },
  title: { 
    fontFamily: 'CormorantGaramond_600SemiBold',
    fontSize: 32, 
    marginBottom: 40, 
    textAlign: 'center',
    color: '#ffffff',
    zIndex: 1
  },
  avatar: { 
    width: 100, 
    height: 100, 
    borderRadius: 50, 
    marginBottom: 30,
    borderWidth: 2,
    borderColor: 'rgba(255,255,255,0.1)',
    zIndex: 1
  },
  input: { 
    fontFamily: 'Outfit_400Regular',
    backgroundColor: 'rgba(255,255,255,0.05)',
    borderWidth: 1, 
    borderColor: 'rgba(255,255,255,0.1)', 
    padding: 16, 
    marginBottom: 15, 
    borderRadius: 12,
    width: '100%',
    color: '#ffffff',
    fontSize: 16,
    zIndex: 1
  },
  errorText: {
    fontFamily: 'Outfit_500Medium',
    color: '#FF3B30',
    marginBottom: 20,
    textAlign: 'center',
    zIndex: 1
  },
  primaryButton: {
    backgroundColor: '#7c9ef8',
    paddingVertical: 16,
    borderRadius: 12,
    alignItems: 'center',
    width: '100%',
    zIndex: 1,
    marginTop: 10,
  },
  primaryButtonText: {
    fontFamily: 'Outfit_600SemiBold',
    color: '#0b0c1a',
    fontSize: 16,
  }
});