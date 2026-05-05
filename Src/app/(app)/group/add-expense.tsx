import { useState, useEffect } from 'react';
import { View, Text, StyleSheet, TextInput, TouchableOpacity, Alert } from 'react-native';
import { useLocalSearchParams, useRouter, Stack } from 'expo-router';
import { supabase } from '../../../utils/supabase';
import { useAuthStore } from '../../../utils/authStore';

export default function AddExpenseScreen() {
    const router = useRouter();
    const { session } = useAuthStore();
    
    // This catches the ID we passed from the button
    const { groupId } = useLocalSearchParams(); 

    // --- FORM STATE ---
    // These will hold what the user types into the inputs
    const [description, setDescription] = useState('');
    const [amount, setAmount] = useState('');
    
    // We default 'paidBy' to the person currently logged in!
    const [paidBy, setPaidBy] = useState<string>(session?.user?.id || '');

    return (
        <View style={styles.container}>
            <Stack.Screen options={{ title: 'Add Expense', presentation: 'modal' }} />
            
            <Text style={styles.placeholderText}>
                We successfully passed Group ID: {groupId}
            </Text>
            <Text style={styles.placeholderText}>
                Next step: Build the inputs!
            </Text>
        </View>
    );
}

const styles = StyleSheet.create({
    container: { flex: 1, padding: 20, backgroundColor: '#fff' },
    placeholderText: { fontSize: 16, color: '#333', marginBottom: 10, textAlign: 'center' }
});