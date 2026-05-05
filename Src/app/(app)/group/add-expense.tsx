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
            
            <View style={styles.formCard}>
                <Text style={styles.label}>What was this for?</Text>
                <TextInput 
                    style={styles.input}
                    placeholder="e.g., Sushi dinner, Uber..."
                    value={description}
                    onChangeText={setDescription}
                />

                <Text style={styles.label}>How much?</Text>
                <View style={styles.amountContainer}>
                    <Text style={styles.currencySymbol}>$</Text>
                    <TextInput 
                        style={styles.amountInput}
                        placeholder="0.00"
                        value={amount}
                        onChangeText={setAmount}
                        keyboardType="decimal-pad" // Forces the number keyboard!
                    />
                </View>

                {/* We will insert the "Who Paid" picker here in the next step */}
            </View>

            <TouchableOpacity style={styles.submitButton}>
                <Text style={styles.submitButtonText}>Next Step: Split it</Text>
            </TouchableOpacity>
        </View>
    );
}

const styles = StyleSheet.create({
    // Swap '#87ceeb' with the exact hex code from your groups tab!
    container: { flex: 1, padding: 20, backgroundColor: '#87ceeb' }, 
    
    formCard: { 
        backgroundColor: '#fff', 
        padding: 20, 
        borderRadius: 15, 
        shadowColor: '#000', 
        shadowOffset: { width: 0, height: 2 }, 
        shadowOpacity: 0.1, 
        shadowRadius: 4, 
        elevation: 3, 
        marginTop: 10 
    },
    label: { fontSize: 16, fontWeight: '600', color: '#555', marginBottom: 8, marginTop: 15 },
    input: { backgroundColor: '#f9f9f9', borderWidth: 1, borderColor: '#ccc', borderRadius: 8, padding: 12, fontSize: 16 },
    
    amountContainer: { flexDirection: 'row', alignItems: 'center', backgroundColor: '#f9f9f9', borderWidth: 1, borderColor: '#ccc', borderRadius: 8, paddingHorizontal: 12 },
    currencySymbol: { fontSize: 24, fontWeight: 'bold', color: '#333', marginRight: 5 },
    amountInput: { flex: 1, paddingVertical: 12, fontSize: 24, fontWeight: 'bold', color: '#333' },
    
    submitButton: { backgroundColor: '#007AFF', paddingVertical: 15, borderRadius: 10, alignItems: 'center', marginTop: 'auto', marginBottom: 20 },
    submitButtonText: { color: '#fff', fontSize: 18, fontWeight: 'bold' }
});