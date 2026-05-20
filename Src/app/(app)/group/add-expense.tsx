import { useState, useEffect } from 'react';
import { View, Text, StyleSheet, TextInput, TouchableOpacity, Alert, ScrollView, ActivityIndicator } from 'react-native';
import { useLocalSearchParams, useRouter, Stack } from 'expo-router';
import { supabase } from '../../../utils/supabase';
import { useAuthStore } from '../../../utils/authStore';
import { SafeAreaView } from 'react-native-safe-area-context';
import Starfield from '../../../components/Starfield';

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

    // --- SPLIT LOGIC STATE ---
    const [splitMode, setSplitMode] = useState<'equal' | 'custom'>('equal');
    // This object will hold { "user_id": "15.50", "another_user_id": "5.00" }
    const [customSplits, setCustomSplits] = useState<Record<string, string>>({});

    // This magically calculates the remaining balance anytime they type a custom number!
    const totalAmount = parseFloat(amount) || 0;
    const allocatedAmount = Object.values(customSplits).reduce((sum, val) => sum + (parseFloat(val) || 0), 0);
    const remainingBalance = totalAmount - allocatedAmount;
    const [groupMembers, setGroupMembers] = useState<{user_id: string, full_name: string}[]>([]);
    const [isLoading, setIsLoading] = useState(true);

    const CURRENCIES = [
        { code: 'USD', symbol: '$' },
        { code: 'JPY', symbol: '¥' },
        { code: 'EUR', symbol: '€' },
        { code: 'GBP', symbol: '£' },
        ];

    // Inside your AddExpenseScreen component:
    const [currency, setCurrency] = useState('USD');

    useEffect(() => {
        const fetchMembers = async () => {
            const { data } = await supabase
                .from('group_members')
                .select(`user_id, profiles (full_name)`)
                .eq('group_id', groupId)
                .eq('status', 'accepted');

            if (data) {
                const formatted = data.map((m: any) => ({
                    user_id: m.user_id,
                    full_name: m.profiles.full_name
                }));
                setGroupMembers(formatted);
            }
            setIsLoading(false);
        };

        fetchMembers();
    }, [groupId]);

    const [isSubmitting, setIsSubmitting] = useState(false);

    const handleSubmitExpense = async () => {
        // 1. Validation: Stop them if they left fields blank or typed gibberish
        if (!description.trim() || !amount.trim()) {
            Alert.alert("Missing Info", "Please enter a description and an amount.");
            return;
        }

        const totalAmount = parseFloat(amount);
        if (isNaN(totalAmount) || totalAmount <= 0) {
            Alert.alert("Invalid Amount", "Please enter a valid number greater than zero.");
            return;
        }

        if (groupMembers.length === 0) {
            Alert.alert("Error", "There is no one in this group to split the bill with!");
            return;
        }

        setIsSubmitting(true);

        // 2. Save the main receipt to the 'expenses' table
        const { data: newExpense, error: expenseError } = await supabase
            .from('expenses')
            .insert([{
                group_id: groupId,
                paid_by: paidBy,
                description: description.trim(),
                amount: totalAmount
            }])
            .select()
            .single(); // We need .select().single() to grab the ID of the new row!

        if (expenseError || !newExpense) {
            console.error("Expense Error:", expenseError);
            Alert.alert("Error", "Could not save the receipt. Check console.");
            setIsSubmitting(false);
            return;
        }

        // 3. Prevent submission if custom math doesn't equal the receipt total
        if (splitMode === 'custom' && Math.abs(remainingBalance) > 0.01) {
            Alert.alert("Math Error", "Your custom splits must add up exactly to the total amount.");
            setIsSubmitting(false);
            return;
        }

        // 4. Build the array of split records dynamically based on the mode!
        const equalShare = Number((totalAmount / groupMembers.length).toFixed(2));
        
        const splitsToInsert = groupMembers.map(member => ({
            expenses_id: newExpense.id, 
            user_id: member.user_id,
            amount_owed: splitMode === 'equal' ? equalShare : Number(parseFloat(customSplits[member.user_id] || "0").toFixed(2))
        }));

        // 5. Batch insert the splits!
        const { error: splitsError } = await supabase
            .from('expense_splits')
            .insert(splitsToInsert);

        if (splitsError) {
            console.error("Splits Error:", splitsError);
            Alert.alert("Warning", "Receipt saved, but there was an error splitting it.");
        }

        setIsSubmitting(false);
        router.back(); // Success! Slide the modal back down automatically.
    };

return (
        <SafeAreaView style={styles.container}>
            <Starfield />
            <Stack.Screen options={{ title: 'Add Expense' }} />
            
            <View style={styles.formCard}>
                <Text style={styles.label}>What was this for?</Text>
                <TextInput 
                    style={styles.input}
                    placeholder="e.g., Sushi dinner, Uber..."
                    placeholderTextColor="rgba(255,255,255,0.38)"
                    value={description}
                    onChangeText={setDescription}
                />

                <Text style={styles.label}>How much?</Text>
                <View style={styles.amountContainer}>
                    <Text style={styles.currencySymbol}>$</Text>
                    <TextInput 
                        style={styles.amountInput}
                        placeholder="0.00"
                        placeholderTextColor="rgba(255,255,255,0.38)"
                        value={amount}
                        onChangeText={setAmount}
                        keyboardType="decimal-pad" // Forces the number keyboard!
                    />
                </View>

                <Text style={styles.label}>Who paid?</Text>
                <ScrollView 
                    horizontal 
                    showsHorizontalScrollIndicator={false} 
                    style={styles.memberScroll}
                >
                    {groupMembers.map((member) => {
                        const isSelected = paidBy === member.user_id;
                        return (
                            <TouchableOpacity 
                                key={member.user_id}
                                style={[styles.memberTab, isSelected && styles.memberTabSelected]}
                                onPress={() => setPaidBy(member.user_id)}
                            >
                                <Text style={[styles.memberTabText, isSelected && styles.memberTabTextSelected]}>
                                    {isSelected ? '✓ ' : ''}{member.full_name.split(' ')[0]}
                                </Text>
                            </TouchableOpacity>
                        );
                    })}
                </ScrollView>
                {/* --- THE SPLIT ENGINE UI --- */}
                <View style={styles.divider} />
                
                <View style={styles.splitHeader}>
                    <Text style={styles.label}>How to split it?</Text>
                    <View style={styles.toggleContainer}>
                        <TouchableOpacity 
                            style={[styles.toggleBtn, splitMode === 'equal' && styles.toggleBtnActive]}
                            onPress={() => setSplitMode('equal')}
                        >
                            <Text style={[styles.toggleText, splitMode === 'equal' && styles.toggleTextActive]}>Equally</Text>
                        </TouchableOpacity>
                        <TouchableOpacity 
                            style={[styles.toggleBtn, splitMode === 'custom' && styles.toggleBtnActive]}
                            onPress={() => setSplitMode('custom')}
                        >
                            <Text style={[styles.toggleText, splitMode === 'custom' && styles.toggleTextActive]}>Custom</Text>
                        </TouchableOpacity>
                    </View>
                </View>

                {/* The List of People */}
                {groupMembers.map((member) => {
                    // Calculate the equal share on the fly if in equal mode
                    const equalShare = totalAmount > 0 ? (totalAmount / groupMembers.length).toFixed(2) : "0.00";

                    return (
                        <View key={member.user_id} style={styles.splitRow}>
                            <Text style={styles.splitName}>{member.full_name}</Text>
                            
                            {splitMode === 'equal' ? (
                                <Text style={styles.equalAmountText}>${equalShare}</Text>
                            ) : (
                                <View style={styles.customInputContainer}>
                                    <Text style={styles.currencySymbolSmall}>$</Text>
                                    <TextInput
                                        style={styles.customInput}
                                        placeholder="0.00"
                                        placeholderTextColor="rgba(255,255,255,0.38)"
                                        keyboardType="decimal-pad"
                                        value={customSplits[member.user_id] || ''}
                                        onChangeText={(text) => setCustomSplits(prev => ({ ...prev, [member.user_id]: text }))}
                                    />
                                </View>
                            )}
                        </View>
                    );
                })}

                {/* Warning tracker if custom math doesn't add up! */}
                {splitMode === 'custom' && (
                    <View style={[styles.balanceTracker, remainingBalance === 0 ? styles.balancePerfect : styles.balanceWarning]}>
                        <Text style={styles.balanceText}>
                            {remainingBalance === 0 
                                ? "Perfectly balanced! ✓" 
                                : `Remaining to allocate: $${remainingBalance.toFixed(2)}`}
                        </Text>
                    </View>
                )}
            </View>

            <TouchableOpacity 
                style={[styles.submitButton, isSubmitting && { backgroundColor: '#a0c8ff' }]} 
                onPress={handleSubmitExpense}
                disabled={isSubmitting}
            >
                {isSubmitting ? (
                    <ActivityIndicator color="#fff" />
                ) : (
                    <Text style={styles.submitButtonText}>Split Bill</Text>
                )}
            </TouchableOpacity>
        </SafeAreaView>
    );
}

const styles = StyleSheet.create({
    container: { flex: 1, padding: 20, backgroundColor: '#0b0c1a' }, 
    
    formCard: { 
        backgroundColor: '#12132a', 
        padding: 20, 
        borderRadius: 20, 
        borderWidth: 1,
        borderColor: 'rgba(255,255,255,0.07)',
        marginTop: 10 
    },
    label: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: 'rgba(255,255,255,0.65)', marginBottom: 8, marginTop: 15 },
    input: { fontFamily: 'Outfit_400Regular', backgroundColor: 'rgba(255,255,255,0.05)', color: '#ffffff', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)', borderRadius: 12, padding: 12, fontSize: 16 },
    
    amountContainer: { flexDirection: 'row', alignItems: 'center', backgroundColor: 'rgba(255,255,255,0.05)', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)', borderRadius: 12, paddingHorizontal: 15 },
    currencySymbol: { fontFamily: 'Outfit_600SemiBold', fontSize: 24, color: 'rgba(255,255,255,0.38)', marginRight: 5 },
    amountInput: { flex: 1, fontFamily: 'Outfit_600SemiBold', paddingVertical: 12, fontSize: 24, color: '#ffffff' },
    
    submitButton: { backgroundColor: '#7c9ef8', paddingVertical: 16, borderRadius: 12, alignItems: 'center', marginTop: 'auto', marginBottom: 20 },
    submitButtonText: { fontFamily: 'Outfit_600SemiBold', color: '#0b0c1a', fontSize: 16 },
    
    memberScroll: { flexDirection: 'row', marginTop: 5 },
    memberTab: { 
        backgroundColor: 'rgba(255,255,255,0.05)', 
        paddingHorizontal: 16, 
        paddingVertical: 10, 
        borderRadius: 20, 
        marginRight: 10,
        borderWidth: 1,
        borderColor: 'rgba(255,255,255,0.1)'
    },
    memberTabSelected: { backgroundColor: '#7c9ef8', borderColor: '#7c9ef8' },
    memberTabText: { fontFamily: 'Outfit_500Medium', color: 'rgba(255,255,255,0.65)' },
    memberTabTextSelected: { color: '#0b0c1a', fontFamily: 'Outfit_600SemiBold' },
    
    divider: { height: 1, backgroundColor: 'rgba(255,255,255,0.07)', marginVertical: 24 },
    splitHeader: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginBottom: 15 },
    toggleContainer: { flexDirection: 'row', backgroundColor: 'rgba(255,255,255,0.05)', borderRadius: 8, padding: 4, borderWidth: 1, borderColor: 'rgba(255,255,255,0.05)' },
    toggleBtn: { paddingVertical: 6, paddingHorizontal: 12, borderRadius: 6 },
    toggleBtnActive: { backgroundColor: '#12132a', borderWidth: 1, borderColor: 'rgba(255,255,255,0.05)' },
    toggleText: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,255,255,0.38)' },
    toggleTextActive: { color: '#7c9ef8', fontFamily: 'Outfit_600SemiBold' },
    
    splitRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginBottom: 15 },
    splitName: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff' },
    equalAmountText: { fontFamily: 'Outfit_600SemiBold', fontSize: 16, color: 'rgba(255,255,255,0.38)' },
    
    customInputContainer: { flexDirection: 'row', alignItems: 'center', backgroundColor: 'rgba(255,255,255,0.05)', borderWidth: 1, borderColor: 'rgba(255,255,255,0.1)', borderRadius: 8, paddingHorizontal: 10, width: 100 },
    currencySymbolSmall: { fontFamily: 'Outfit_500Medium', fontSize: 14, color: 'rgba(255,255,255,0.38)', marginRight: 2 },
    customInput: { flex: 1, fontFamily: 'Outfit_600SemiBold', paddingVertical: 10, fontSize: 16, color: '#ffffff', textAlign: 'right' },
    
    balanceTracker: { marginTop: 15, padding: 12, borderRadius: 10, alignItems: 'center', borderWidth: 1 },
    balancePerfect: { backgroundColor: 'rgba(94,207,177,0.1)', borderColor: 'rgba(94,207,177,0.2)' },
    balanceWarning: { backgroundColor: 'rgba(255,59,48,0.1)', borderColor: 'rgba(255,59,48,0.2)' },
    balanceText: { fontFamily: 'Outfit_500Medium', fontSize: 14, color: '#ffffff' },
});