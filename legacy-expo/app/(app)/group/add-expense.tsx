import { useState, useEffect } from 'react';
import { View, Text, StyleSheet, TextInput, TouchableOpacity, Alert, ScrollView, ActivityIndicator, Keyboard, TouchableWithoutFeedback } from 'react-native';
import { useLocalSearchParams, useRouter, Stack } from 'expo-router';
import AsyncStorage from '@react-native-async-storage/async-storage'; 
import { supabase } from '../../../utils/supabase';
import { useAuthStore } from '../../../utils/authStore';
import { SafeAreaView } from 'react-native-safe-area-context';
import Starfield from '../../../components/Starfield';
import { Ionicons } from '@expo/vector-icons';
import ReceiptScannerModal from '../../../components/ReceiptScannerModal';
import { splitUnitsByWeight } from '../../../utils/splitMath';
import { CURRENCIES, FALLBACK_RATES, currencyDecimals } from '../../../utils/currency';
import { getRateToUSD } from '../../../utils/fx';
import { CATEGORIES, guessCategory } from '../../../utils/categories';
import { uploadReceiptPhoto, removeReceiptPhotos } from '../../../utils/receiptStorage';

type Frequency = 'none' | 'weekly' | 'monthly';
const FREQUENCIES: { id: Frequency; label: string }[] = [
    { id: 'none', label: 'Once' },
    { id: 'weekly', label: 'Weekly' },
    { id: 'monthly', label: 'Monthly' },
];

export default function AddExpenseScreen() {
    const router = useRouter();
    const { session } = useAuthStore();
    const { groupId: rawGroupId, expenseId: rawExpenseId } = useLocalSearchParams();
    const groupId = Array.isArray(rawGroupId) ? rawGroupId[0] : (rawGroupId as string);
    // When set, this screen edits an existing expense instead of adding a new one
    const expenseId = Array.isArray(rawExpenseId) ? rawExpenseId[0] : (rawExpenseId as string | undefined);
    const isEditing = !!expenseId;

    // --- CATEGORY / REPEAT / RECEIPT PHOTO STATE ---
    const [category, setCategory] = useState<string>('general');
    const [isCategoryPicked, setIsCategoryPicked] = useState(false); // stop auto-guessing once the user picks
    const [frequency, setFrequency] = useState<Frequency>('none');
    const [receiptImageUri, setReceiptImageUri] = useState<string | null>(null);
    const [existingReceiptPath, setExistingReceiptPath] = useState<string | null>(null);
    // Keeps an edited expense's original exchange rate instead of refetching today's
    const [rateLockedFor, setRateLockedFor] = useState<string | null>(null);

    // --- FORM STATE ---
    const [description, setDescription] = useState('');
    const [amount, setAmount] = useState('');
    const [currency, setCurrency] = useState('USD');
    const [exchangeRate, setExchangeRate] = useState<number>(1.0);
    const [isFetchingRate, setIsFetchingRate] = useState<boolean>(false);
    const [paidBy, setPaidBy] = useState<string>(session?.user?.id || '');

    // --- SPLIT LOGIC STATE ---
    const [splitMode, setSplitMode] = useState<'equal' | 'custom'>('equal');
    const [customSplits, setCustomSplits] = useState<Record<string, string>>({});
    const [involvedMembers, setInvolvedMembers] = useState<string[]>([]);
    const [groupMembers, setGroupMembers] = useState<{user_id: string, full_name: string}[]>([]);
    
    const [isLoading, setIsLoading] = useState(true);
    const [isSubmitting, setIsSubmitting] = useState(false);
    const [isDraftLoaded, setIsDraftLoaded] = useState(false);

    const activeCurrency = CURRENCIES.find(c => c.code === currency) || CURRENCIES[0];

    // --- TAX SYSTEM STATE ---
    const [isTaxEnabled, setIsTaxEnabled] = useState<boolean>(false);
    const [taxRateInput, setTaxRateInput] = useState<string>(''); // Stores the raw string text percentage (e.g. "8.25")

    // --- RECEIPT SCANNER STATE ---
    const [isReceiptModalVisible, setIsReceiptModalVisible] = useState(false);
    const [scannedReceiptNotice, setScannedReceiptNotice] = useState<string | null>(null);

    const handleApplyReceipt = (data: {
        total: number;
        description: string;
        splits: Record<string, string>;
        involvedMemberIds: string[];
        receiptImageUri?: string;
        currency?: string;
    }) => {
        const targetCurrency = data.currency || currency;
        const targetDecimals = targetCurrency === 'JPY' ? 0 : 2;
        if (data.currency) {
            setCurrency(data.currency);
        }
        setAmount(data.total.toFixed(targetDecimals));
        if (data.description) {
            setDescription(data.description);
            const guessed = guessCategory(data.description);
            if (guessed && !isCategoryPicked) setCategory(guessed);
        }
        if (data.receiptImageUri) {
            setReceiptImageUri(data.receiptImageUri);
        }
        setSplitMode('custom');
        setCustomSplits(data.splits);
        setInvolvedMembers(data.involvedMemberIds);
        setIsTaxEnabled(false);
        setTaxRateInput('');
        setScannedReceiptNotice(`Itemized from receipt (${data.involvedMemberIds.length} members assigned)`);
    };

    // --- DYNAMIC MATH ENGINE ---
    // Calculate custom splits accurately, accounting for blank inputs and explicit 0 allocations
    const totalAmount = parseFloat(amount) || 0;
    const allocatedAmount = Object.values(customSplits).reduce((sum, val) => sum + (parseFloat(val) || 0), 0);
    const remainingBalance = totalAmount - allocatedAmount;

    const activeSharersCount = involvedMembers.length;
    const decimalPlaces = currencyDecimals(currency);
    const factor = Math.pow(10, decimalPlaces);

    // --- GLOBAL TAX CALCULATION ENGINE ---
    const parsedTaxRate = parseFloat(taxRateInput) || 0;
    // If tax is enabled, the input amount represents the "Subtotal before tax"
    const taxMultiplier = isTaxEnabled ? (1 + parsedTaxRate / 100) : 1;

    // Scale up the base amount with tax inclusion factored into the system integers
    const totalCents = Math.round((totalAmount * taxMultiplier) * factor);
    const baseShareCents = activeSharersCount > 0 ? Math.floor(totalCents / activeSharersCount) : 0;
    const remainderCents = activeSharersCount > 0 ? totalCents % activeSharersCount : 0;

    // --- REAL-TIME EXCHANGE RATE CONVERSION ---
    useEffect(() => {
        // Editing: keep the rate saved with the expense unless the currency is changed
        if (rateLockedFor === currency) return;

        if (currency === 'USD') {
            setExchangeRate(1.0);
            setIsFetchingRate(false);
            return;
        }

        let isMounted = true;
        setIsFetchingRate(true);
        getRateToUSD(currency).then((rate) => {
            if (!isMounted) return;
            setExchangeRate(rate);
            setIsFetchingRate(false);
        });
        return () => { isMounted = false; };
    }, [currency, rateLockedFor]);

    // Auto-pick a category from the description until the user picks one themselves
    useEffect(() => {
        if (isCategoryPicked || isEditing) return;
        const guessed = guessCategory(description);
        if (guessed) setCategory(guessed);
    }, [description, isCategoryPicked, isEditing]);

    // 1. Fetch Group Members (and, when editing, the expense being edited)
    useEffect(() => {
        const fetchMembers = async () => {
            const { data } = await supabase
                .from('group_members')
                .select(`user_id, profiles (full_name)`)
                .eq('group_id', groupId)
                .eq('status', 'accepted');

            const formatted = (data || []).map((m: any) => {
                const profObj = Array.isArray(m.profiles) ? m.profiles[0] : m.profiles;
                return {
                    user_id: m.user_id as string,
                    full_name: (profObj?.full_name as string) || 'Unknown User'
                };
            });
            setGroupMembers(formatted);

            if (isEditing) {
                await loadExpenseForEditing(formatted.map(m => m.user_id));
            } else {
                setInvolvedMembers(formatted.map(m => m.user_id));
            }
            setIsLoading(false);
        };
        fetchMembers();
    }, [groupId, expenseId]);

    const loadExpenseForEditing = async (memberIds: string[]) => {
        const [{ data: expense, error }, { data: splits }] = await Promise.all([
            supabase.from('expenses').select('*').eq('id', expenseId).single(),
            supabase.from('expense_splits').select('user_id, amount_owed').eq('expenses_id', expenseId),
        ]);

        if (error || !expense) {
            Alert.alert("Not Found", "This expense could not be loaded.", [{ text: "OK", onPress: () => router.back() }]);
            return;
        }

        const code = expense.currency || 'USD';
        const units = Math.pow(10, currencyDecimals(code));
        const shares = (splits || [])
            .filter((s: any) => Number(s.amount_owed) > 0 && memberIds.includes(s.user_id))
            .map((s: any) => ({ id: s.user_id as string, units: Math.round(Number(s.amount_owed) * units) }));

        setDescription(expense.description || '');
        setAmount((Number(expense.amount) || 0).toFixed(currencyDecimals(code)));
        setRateLockedFor(code);
        setCurrency(code);
        setExchangeRate(Number(expense.exchange_rate_to_usd) || FALLBACK_RATES[code] || 1.0);
        setPaidBy(expense.paid_by);
        setCategory(expense.category || 'general');
        setIsCategoryPicked(true);
        setExistingReceiptPath(expense.receipt_path || null);
        setIsTaxEnabled(false);
        setTaxRateInput('');
        setInvolvedMembers(shares.length > 0 ? shares.map(s => s.id) : memberIds);

        // Shares within one cent of each other were an equal split
        const unitValues = shares.map(s => s.units);
        const isEqual = unitValues.length > 0 && Math.max(...unitValues) - Math.min(...unitValues) <= 1;
        if (isEqual) {
            setSplitMode('equal');
            setCustomSplits({});
        } else {
            setSplitMode('custom');
            setCustomSplits(Object.fromEntries(shares.map(s => [s.id, (s.units / units).toFixed(currencyDecimals(code))])));
        }
    };

    // 2. Load Draft on Mount (new expenses only)
    useEffect(() => {
        if (isEditing) {
            setIsDraftLoaded(true);
            return;
        }
        const loadDraft = async () => {
            try {
                const draftStr = await AsyncStorage.getItem(`@expense_draft_${groupId}`);
                if (draftStr) {
                    const draft = JSON.parse(draftStr);
                    if (draft.description) setDescription(draft.description);
                    if (draft.amount) setAmount(draft.amount);
                    if (draft.currency) setCurrency(draft.currency);
                    if (draft.exchangeRate) setExchangeRate(draft.exchangeRate);
                    if (draft.paidBy) setPaidBy(draft.paidBy);
                    if (draft.splitMode) setSplitMode(draft.splitMode);
                    if (draft.customSplits) setCustomSplits(draft.customSplits);
                    if (draft.involvedMembers) setInvolvedMembers(draft.involvedMembers);
                    if (draft.category) setCategory(draft.category);
                    if (draft.isCategoryPicked) setIsCategoryPicked(true);
                    if (draft.frequency) setFrequency(draft.frequency);
                }
            } catch (e) {
                console.error("Could not load expense draft", e);
            } finally {
                setIsDraftLoaded(true);
            }
        };
        loadDraft();
    }, [groupId]);

    // 3. Auto-Save Draft
    useEffect(() => {
        if (!isDraftLoaded || isEditing) return;

        const saveDraft = async () => {
            try {
                const draft = { description, amount, currency, exchangeRate, paidBy, splitMode, customSplits, involvedMembers, category, isCategoryPicked, frequency };
                await AsyncStorage.setItem(`@expense_draft_${groupId}`, JSON.stringify(draft));
            } catch (e) {
                // Ignore silent save errors
            }
        };
        saveDraft();
    }, [description, amount, currency, exchangeRate, paidBy, splitMode, customSplits, involvedMembers, category, isCategoryPicked, frequency, isDraftLoaded, isEditing, groupId]);

    const toggleMemberInvolvement = (userId: string) => {
        setInvolvedMembers(prev => {
            const isAlreadyInvolved = prev.includes(userId);
            if (isAlreadyInvolved) {
                if (prev.length === 1) return prev; 
                setCustomSplits(prevCustom => {
                    const updated = { ...prevCustom };
                    delete updated[userId];
                    return updated;
                });
                return prev.filter(id => id !== userId);
            } else {
                return [...prev, userId];
            }
        });
    };

    const handleSubmitExpense = async () => {
        if (!description.trim() || !amount.trim()) {
            Alert.alert("Missing Info", "Please enter a description and an amount.");
            return;
        }

        const parsedAmount = parseFloat(amount);
        if (isNaN(parsedAmount) || parsedAmount <= 0) {
            Alert.alert("Invalid Amount", "Please enter a valid positive number for the expense amount.");
            return;
        }

        if (involvedMembers.length === 0) {
            Alert.alert("No Members Selected", "At least one group member must be included to split the bill.");
            return;
        }

        if (splitMode === 'custom' && Math.abs(remainingBalance) > 0.01) {
            Alert.alert(
                "Unbalanced Split", 
                `The custom allocations do not match the total expense. Remaining: ${activeCurrency.symbol}${remainingBalance.toFixed(decimalPlaces)}`
            );
            return;
        }

        setIsSubmitting(true);

        // Capture verified historical rate established at time of expense addition
        let currentRateToUSD = exchangeRate;
        if (!currentRateToUSD || currentRateToUSD <= 0) {
            currentRateToUSD = FALLBACK_RATES[currency] || 1.0;
        }

        // Use the same rounded total as the split math so shares always add up exactly
        const finalGroupTotal = totalCents / factor;

        // Custom mode: split the exact (taxed) total in proportion to each person's entered amount
        const customShareUnits = splitMode === 'custom'
            ? splitUnitsByWeight(
                totalCents,
                involvedMembers.map((id) => ({ id, weight: parseFloat(customSplits[id] || "0") || 0 }))
              )
            : {};

        try {
            // Map individual splits
            const splitsToInsert = groupMembers.map((member) => {
                let finalAmountOwed = 0;
                const isInvolved = involvedMembers.includes(member.user_id);

                if (isInvolved) {
                    if (splitMode === 'equal') {
                        const involvedIndex = involvedMembers.indexOf(member.user_id);
                        let cents = baseShareCents;
                        if (involvedIndex < remainderCents) cents += 1;
                        finalAmountOwed = cents / factor;
                    } else {
                        finalAmountOwed = (customShareUnits[member.user_id] || 0) / factor;
                    }
                }

                return {
                    user_id: member.user_id,
                    amount_owed: finalAmountOwed
                };
            });

            // Upload a newly scanned receipt photo first. If that fails, still save the expense.
            let newReceiptPath: string | null = null;
            let receiptUploadFailed = false;
            if (receiptImageUri) {
                try {
                    newReceiptPath = await uploadReceiptPhoto(groupId, receiptImageUri);
                } catch (uploadErr) {
                    console.warn("Receipt photo upload failed:", uploadErr);
                    receiptUploadFailed = true;
                }
            }

            const expensePayload = {
                group_id: groupId,
                paid_by: paidBy,
                description: description.trim(),
                amount: finalGroupTotal,
                currency: currency,
                exchange_rate_to_usd: currentRateToUSD,
                category,
                receipt_path: newReceiptPath ?? existingReceiptPath,
            };

            // Save the expense and its splits in one transaction (all or nothing)
            const { error: saveError } = isEditing
                ? await supabase.rpc('update_expense_with_splits', {
                    p_expense_id: Number(expenseId),
                    p_expense: expensePayload,
                    p_splits: splitsToInsert
                })
                : await supabase.rpc('create_expense_with_splits', {
                    p_expense: expensePayload,
                    p_splits: splitsToInsert,
                    p_frequency: frequency === 'none' ? null : frequency
                });
            if (saveError) {
                // Don't leave an orphaned photo behind
                if (newReceiptPath) removeReceiptPhotos([newReceiptPath]);
                throw new Error(saveError.message || "Failed to save expense.");
            }

            // A replaced receipt photo is no longer needed
            if (isEditing && newReceiptPath && existingReceiptPath) {
                removeReceiptPhotos([existingReceiptPath]);
            }

            if (!isEditing) await AsyncStorage.removeItem(`@expense_draft_${groupId}`);
            if (receiptUploadFailed) {
                Alert.alert("Saved", "The expense was saved, but the receipt photo couldn't be uploaded.");
            }
            router.back();
        } catch (err: any) {
            console.error("Expense creation failure:", err);
            Alert.alert("Submission Error", err?.message || "Could not record expense.");
        } finally {
            setIsSubmitting(false);
        }
    };
    

    return (
        <TouchableWithoutFeedback onPress={Keyboard.dismiss} accessible={false}>
            <SafeAreaView style={styles.container}>
                <Starfield />
                <Stack.Screen options={{ title: isEditing ? 'Edit Expense' : 'Add Expense', headerStyle: { backgroundColor: '#0b0c1a' }, headerTintColor: '#fff', headerTitleStyle: { fontFamily: 'CormorantGaramond_600SemiBold', fontSize: 24 } }} />
                
                {isLoading || !isDraftLoaded ? (
                    <ActivityIndicator size="large" color="#7c9ef8" style={{ marginTop: 40 }} />
                ) : (
                    <ScrollView contentContainerStyle={{ paddingBottom: 40 }} keyboardShouldPersistTaps="handled" showsVerticalScrollIndicator={false}>
                        <View style={styles.formCard}>
                            {/* --- RECEIPT SCANNER ACTION BANNER --- */}
                            <TouchableOpacity
                                style={[styles.scanReceiptBanner, scannedReceiptNotice && styles.scanReceiptBannerActive]}
                                onPress={() => setIsReceiptModalVisible(true)}
                                activeOpacity={0.8}
                            >
                                <View style={[styles.scanReceiptIconCircle, scannedReceiptNotice && styles.scanReceiptIconCircleActive]}>
                                    <Ionicons name={scannedReceiptNotice ? "receipt" : "camera"} size={20} color="#0b0c1a" />
                                </View>
                                <View style={{ flex: 1, marginLeft: 12 }}>
                                    <Text style={styles.scanReceiptTitle}>
                                        {scannedReceiptNotice ? 'Receipt Scanned & Itemized' : 'Scan Receipt'}
                                    </Text>
                                    <Text style={styles.scanReceiptSub} numberOfLines={1}>
                                        {scannedReceiptNotice || 'Take a photo to auto-detect items and assign people'}
                                    </Text>
                                </View>
                                <View style={styles.scanReceiptAction}>
                                    <Text style={styles.scanReceiptActionText}>
                                        {scannedReceiptNotice ? 'Review' : 'Scan'}
                                    </Text>
                                    <Ionicons name="chevron-forward" size={16} color="#7c9ef8" />
                                </View>
                            </TouchableOpacity>

                            <Text style={styles.label}>What was this for?</Text>
                            <TextInput 
                                style={styles.input}
                                placeholder="e.g., Sushi dinner, Uber..."
                                placeholderTextColor="rgba(255,255,255,0.38)"
                                value={description}
                                onChangeText={setDescription}
                            />

                            <Text style={styles.label}>Category</Text>
                            <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={{ gap: 8, paddingRight: 10 }}>
                                {CATEGORIES.map((item) => {
                                    const isActive = category === item.id;
                                    return (
                                        <TouchableOpacity
                                            key={`cat-${item.id}`}
                                            style={[styles.categoryChip, isActive && { borderColor: item.color, backgroundColor: `${item.color}22` }]}
                                            onPress={() => { setCategory(item.id); setIsCategoryPicked(true); }}
                                        >
                                            <Ionicons name={item.icon} size={14} color={isActive ? item.color : 'rgba(255,255,255,0.45)'} />
                                            <Text style={[styles.categoryChipText, isActive && { color: item.color }]}>{item.label}</Text>
                                        </TouchableOpacity>
                                    );
                                })}
                            </ScrollView>

                            <Text style={styles.label}>Select Currency</Text>
                            <View style={styles.currencyRow}>
                                {CURRENCIES.map((item) => {
                                    const isActive = currency === item.code;
                                    return (
                                        <TouchableOpacity
                                            key={item.code}
                                            style={[styles.currencyChip, isActive && styles.currencyChipActive]}
                                            onPress={() => {
                                                if (item.code === currency) return;
                                                setRateLockedFor(null); // a new currency needs today's rate
                                                setCurrency(item.code);
                                                setCustomSplits({});
                                            }}
                                        >
                                            <Text style={[styles.currencyText, isActive && styles.currencyTextActive]}>
                                                {item.symbol} {item.code}
                                            </Text>
                                        </TouchableOpacity>
                                    );
                                })}
                            </View>

                            <Text style={styles.label}>How much?</Text>
                            <View style={styles.amountContainer}>
                                <Text style={styles.currencySymbol}>{activeCurrency.symbol}</Text>
                                <TextInput 
                                    style={styles.amountInput}
                                    placeholder={currency === 'JPY' ? "0" : "0.00"}
                                    placeholderTextColor="rgba(255,255,255,0.38)"
                                    value={amount}
                                    onChangeText={setAmount}
                                    keyboardType="decimal-pad"
                                />
                            </View>

                            {/* --- REAL-TIME CURRENCY CONVERSION PREVIEW --- */}
                            {currency !== 'USD' && (
                                <View style={styles.conversionBadge}>
                                    <View style={styles.conversionRateRow}>
                                        <Ionicons name="swap-horizontal" size={14} color="#7c9ef8" style={{ marginRight: 6 }} />
                                        <Text style={styles.conversionRateLabel}>
                                            {isFetchingRate 
                                                ? `Fetching live ${currency}/USD exchange rate...` 
                                                : `Rate: 1 ${currency} ≈ $${exchangeRate >= 1 ? exchangeRate.toFixed(4) : exchangeRate.toFixed(6)} USD`}
                                        </Text>
                                        {isFetchingRate && <ActivityIndicator size="small" color="#7c9ef8" style={{ marginLeft: 6 }} />}
                                    </View>
                                    {totalAmount > 0 && (
                                        <View style={styles.convertedTotalRow}>
                                            <Text style={styles.convertedTotalLabel}>USD Equivalent:</Text>
                                            <Text style={styles.convertedTotalValue}>
                                                ${((totalAmount * taxMultiplier) * exchangeRate).toFixed(2)} USD
                                            </Text>
                                        </View>
                                    )}
                                </View>
                            )}

                            {/* --- TAX EXTRA COMPONENT LAYER --- */}
                            <View style={styles.taxToggleContainer}>
                                <TouchableOpacity
                                    style={styles.taxCheckboxRow}
                                    onPress={() => {
                                        setIsTaxEnabled(!isTaxEnabled);
                                        setTaxRateInput(""); // Wipe inputs if turned off
                                    }}
                                    >

                                    <View style={[styles.taxCheckbox, isTaxEnabled && styles.taxCheckboxChecked]}>
                                        {isTaxEnabled && <Ionicons name="checkmark" size={12} color="#0b0c1a" />}
                                    </View>
                                    <Text style={styles.taxLabelText}>Add Global Tax Rate</Text>
                                </TouchableOpacity>

                                {isTaxEnabled && (
                                    <View style={styles.taxInputWrapper}>
                                        <TextInput
                                            style={styles.taxTextInput}
                                            placeholder="8.25"
                                            placeholderTextColor="rgba(255,255,255,0.3)"
                                            keyboardType="numeric"
                                            value={taxRateInput}
                                            onChangeText={setTaxRateInput}
                                            maxLength={6}
                                        />
                                        <Text style={styles.taxPercentSymbol}>%</Text>
                                    </View>
                                )}
                            </View>

                            {/* Dynamic subtotal notice if tax mode runs active */}
                            {isTaxEnabled && totalAmount > 0 && (
                                <Text style={styles.taxCalculationSubtext}>
                                    Subtotal: {activeCurrency.symbol}{totalAmount.toFixed(decimalPlaces)} + Tax ({parsedTaxRate}%) = Total: {activeCurrency.symbol}{(totalAmount * taxMultiplier).toFixed(decimalPlaces)}
                                    {currency !== 'USD' && ` (≈ $${((totalAmount * taxMultiplier) * exchangeRate).toFixed(2)} USD)`}
                                </Text>
                            )}

                            <Text style={styles.label}>Who paid?</Text>
                            <ScrollView horizontal showsHorizontalScrollIndicator={false} style={styles.memberScroll} contentContainerStyle={{ paddingRight: 10 }}>
                                {groupMembers.map((member) => {
                                    const isSelectedPayer = paidBy === member.user_id;
                                    return (
                                        <TouchableOpacity 
                                            key={`payer-${member.user_id}`}
                                            style={[styles.memberTab, isSelectedPayer && styles.memberTabSelected]}
                                            onPress={() => setPaidBy(member.user_id)}
                                        >
                                            <Text style={[styles.memberTabText, isSelectedPayer && styles.memberTabTextSelected]}>
                                                {isSelectedPayer ? '✓ ' : ''}{member.full_name.split(' ')[0]}
                                            </Text>
                                        </TouchableOpacity>
                                    );
                                })}
                            </ScrollView>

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

                            {/* --- MEMBER MATRIX CHECKLIST LIST --- */}
                            <View style={{ minHeight: 60 }}>
                                {groupMembers.map((member) => {
                                    const isInvolved = involvedMembers.includes(member.user_id);
                                    
                                    let rowDisplayAmount = (currency === 'JPY' ? "0" : "0.00");
                                    if (isInvolved) {
                                        if (splitMode === 'equal') {
                                            const involvedIndex = involvedMembers.indexOf(member.user_id);
                                            let cents = baseShareCents;
                                            if (involvedIndex < remainderCents) cents += 1;
                                            rowDisplayAmount = (cents / factor).toFixed(decimalPlaces);
                                        } else {
                                            rowDisplayAmount = parseFloat(customSplits[member.user_id] || "0").toFixed(decimalPlaces);
                                        }
                                    }

                                    return (
                                        <View key={`split-${member.user_id}`} style={[styles.splitRow, !isInvolved && { opacity: 0.4 }]}>
                                            <TouchableOpacity 
                                                style={styles.checkboxTouch} 
                                                onPress={() => toggleMemberInvolvement(member.user_id)}
                                            >
                                                <View style={[styles.uiCheckbox, isInvolved && styles.uiCheckboxChecked]}>
                                                    {isInvolved && <Ionicons name="checkmark" size={12} color="#0b0c1a" />}
                                                </View>
                                                <Text style={styles.splitName} numberOfLines={1} ellipsizeMode="tail">{member.full_name}</Text>
                                            </TouchableOpacity>
                                            
                                            {splitMode === 'equal' ? (
                                                <View style={{ alignItems: 'flex-end' }}>
                                                    <Text style={styles.equalAmountText}>{activeCurrency.symbol}{rowDisplayAmount}</Text>
                                                    {currency !== 'USD' && isInvolved && (
                                                        <Text style={styles.equalAmountConvertedText}>
                                                            ≈ ${(parseFloat(rowDisplayAmount) * exchangeRate).toFixed(2)} USD
                                                        </Text>
                                                    )}
                                                </View>
                                            ) : (
                                                <View style={[styles.customInputContainer, !isInvolved && { backgroundColor: 'rgba(0,0,0,0.1)' }]}>
                                                    <Text style={styles.currencySymbolSmall}>{activeCurrency.symbol}</Text>
                                                    <TextInput
                                                        style={styles.customInput}
                                                        placeholder={currency === 'JPY' ? "0" : "0.00"}
                                                        placeholderTextColor="rgba(255,255,255,0.38)"
                                                        keyboardType="decimal-pad"
                                                        value={customSplits[member.user_id] || ''}
                                                        onChangeText={(text) => setCustomSplits(prev => ({ ...prev, [member.user_id]: text }))}
                                                        editable={isInvolved}
                                                    />
                                                </View>
                                            )}
                                        </View>
                                    );
                                })}
                            </View>

                            {splitMode === 'custom' && (
                                <View style={[styles.balanceTracker, remainingBalance === 0 ? styles.balancePerfect : styles.balanceWarning]}>
                                    <Text style={styles.balanceText}>
                                        {remainingBalance === 0 
                                            ? "Perfectly balanced! ✓" 
                                            : `Remaining to allocate: ${activeCurrency.symbol}${remainingBalance.toFixed(currency === 'JPY' ? 0 : 2)}${currency !== 'USD' ? ` (≈ $${(remainingBalance * exchangeRate).toFixed(2)} USD)` : ''}`}
                                    </Text>
                                </View>
                            )}

                            {/* --- REPEAT (new expenses only) --- */}
                            {!isEditing && (
                                <>
                                    <View style={styles.divider} />
                                    <View style={styles.splitHeader}>
                                        <Text style={[styles.label, { marginTop: 0, marginBottom: 0 }]}>Repeat</Text>
                                        <View style={styles.toggleContainer}>
                                            {FREQUENCIES.map((f) => (
                                                <TouchableOpacity
                                                    key={`freq-${f.id}`}
                                                    style={[styles.toggleBtn, frequency === f.id && styles.toggleBtnActive]}
                                                    onPress={() => setFrequency(f.id)}
                                                >
                                                    <Text style={[styles.toggleText, frequency === f.id && styles.toggleTextActive]}>{f.label}</Text>
                                                </TouchableOpacity>
                                            ))}
                                        </View>
                                    </View>
                                    {frequency !== 'none' && (
                                        <Text style={styles.repeatHint}>
                                            Added now, then automatically every {frequency === 'weekly' ? 'week' : 'month'} with the same split. Stop it anytime from the group page.
                                        </Text>
                                    )}
                                </>
                            )}

                            {(receiptImageUri || existingReceiptPath) && (
                                <View style={styles.receiptAttachedRow}>
                                    <Ionicons name="image-outline" size={16} color="#34C759" />
                                    <Text style={styles.receiptAttachedText}>
                                        {receiptImageUri ? 'Receipt photo will be saved with this expense' : 'Receipt photo attached'}
                                    </Text>
                                </View>
                            )}
                        </View>

                        <TouchableOpacity
                            style={[styles.submitButton, isSubmitting && { backgroundColor: 'rgba(124,158,248,0.5)' }]}
                            onPress={handleSubmitExpense}
                            disabled={isSubmitting}
                        >
                            {isSubmitting ? <ActivityIndicator color="#0b0c1a" /> : <Text style={styles.submitButtonText}>{isEditing ? 'Save Changes' : 'Split Bill'}</Text>}
                        </TouchableOpacity>
                    </ScrollView>
                )}

                {/* --- RECEIPT SCANNER & ITEM ASSIGNMENT MODAL --- */}
                <ReceiptScannerModal
                    visible={isReceiptModalVisible}
                    onClose={() => setIsReceiptModalVisible(false)}
                    groupMembers={groupMembers}
                    currencySymbol={activeCurrency.symbol}
                    currencyCode={currency}
                    onApplyReceipt={handleApplyReceipt}
                />
            </SafeAreaView>
        </TouchableWithoutFeedback>
    );
}

const styles = StyleSheet.create({
    container: { flex: 1, backgroundColor: '#0b0c1a', paddingHorizontal: 20 }, 
    formCard: { backgroundColor: '#12132a', padding: 20, borderRadius: 20, borderWidth: 1, borderColor: 'rgba(255,255,255,0.07)', marginTop: 10 },
    label: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,255,255,0.38)', textTransform: 'uppercase', letterSpacing: 1.2, marginBottom: 8, marginTop: 15 },
    input: { fontFamily: 'Outfit_400Regular', backgroundColor: 'rgba(255,255,255,0.04)', color: '#ffffff', borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)', borderRadius: 12, padding: 12, fontSize: 16 },
    amountContainer: { flexDirection: 'row', alignItems: 'center', backgroundColor: 'rgba(255,255,255,0.04)', borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)', borderRadius: 12, paddingHorizontal: 15 },
    currencySymbol: { fontFamily: 'Outfit_600SemiBold', fontSize: 24, color: 'rgba(255,255,255,0.38)', marginRight: 5 },
    amountInput: { flex: 1, fontFamily: 'Outfit_600SemiBold', paddingVertical: 12, fontSize: 24, color: '#ffffff' },
    submitButton: { backgroundColor: '#7c9ef8', paddingVertical: 16, borderRadius: 12, alignItems: 'center', marginTop: 25 },
    submitButtonText: { fontFamily: 'Outfit_600SemiBold', color: '#0b0c1a', fontSize: 16 },
    memberScroll: { flexDirection: 'row', marginTop: 5, maxHeight: 45 },
    memberTab: { backgroundColor: 'rgba(255,255,255,0.04)', paddingHorizontal: 16, paddingVertical: 10, borderRadius: 20, marginRight: 10, borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)', height: 40, justifyContent: 'center' },
    memberTabSelected: { backgroundColor: 'rgba(124,158,248,0.15)', borderColor: '#7c9ef8' },
    memberTabText: { fontFamily: 'Outfit_500Medium', color: 'rgba(255,255,255,0.65)' },
    memberTabTextSelected: { color: '#7c9ef8', fontFamily: 'Outfit_600SemiBold' },
    divider: { height: 1, backgroundColor: 'rgba(255,255,255,0.07)', marginVertical: 20 },
    categoryChip: { flexDirection: 'row', alignItems: 'center', gap: 6, paddingVertical: 8, paddingHorizontal: 12, borderRadius: 18, borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)', backgroundColor: 'rgba(255,255,255,0.04)' },
    categoryChipText: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,255,255,0.55)' },
    repeatHint: { fontFamily: 'Outfit_400Regular', fontSize: 13, color: '#7c9ef8', marginTop: -4, lineHeight: 19 },
    receiptAttachedRow: { flexDirection: 'row', alignItems: 'center', gap: 8, marginTop: 16, padding: 10, borderRadius: 10, backgroundColor: 'rgba(52,199,89,0.08)', borderWidth: 1, borderColor: 'rgba(52,199,89,0.2)' },
    receiptAttachedText: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: '#34C759', flex: 1 },
    splitHeader: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginBottom: 15 },
    toggleContainer: { flexDirection: 'row', backgroundColor: 'rgba(255,255,255,0.04)', borderRadius: 8, padding: 4, borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)' },
    toggleBtn: { paddingVertical: 6, paddingHorizontal: 12, borderRadius: 6 },
    toggleBtnActive: { backgroundColor: '#12132a', borderWidth: 1, borderColor: 'rgba(255,255,255,0.05)' },
    toggleText: { fontFamily: 'Outfit_500Medium', fontSize: 13, color: 'rgba(255,255,255,0.38)' },
    toggleTextActive: { color: '#7c9ef8', fontFamily: 'Outfit_600SemiBold' },
    splitRow: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', marginBottom: 12 },
    splitName: { fontFamily: 'Outfit_500Medium', fontSize: 16, color: '#ffffff', flex: 1, marginRight: 10 },
    equalAmountText: { fontFamily: 'Outfit_600SemiBold', fontSize: 16, color: 'rgba(255,255,255,0.5)' },
    customInputContainer: { flexDirection: 'row', alignItems: 'center', backgroundColor: 'rgba(255,255,255,0.04)', borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)', borderRadius: 8, paddingHorizontal: 10, width: 110 },
    currencySymbolSmall: { fontFamily: 'Outfit_500Medium', fontSize: 14, color: 'rgba(255,255,255,0.38)', marginRight: 2 },
    customInput: { flex: 1, fontFamily: 'Outfit_600SemiBold', paddingVertical: 8, fontSize: 16, color: '#ffffff', textAlign: 'right' },
    balanceTracker: { marginTop: 15, padding: 12, borderRadius: 10, alignItems: 'center', borderWidth: 1 },
    balancePerfect: { backgroundColor: 'rgba(94,207,177,0.1)', borderColor: 'rgba(94,207,177,0.2)' },
    balanceWarning: { backgroundColor: 'rgba(255,59,48,0.1)', borderColor: 'rgba(255,59,48,0.2)' },
    balanceText: { fontFamily: 'Outfit_500Medium', fontSize: 14, color: '#ffffff' },
    currencyRow: { flexDirection: 'row', justifyContent: 'space-between', gap: 8, marginTop: 4, marginBottom: 12 },
    currencyChip: { flex: 1, paddingVertical: 10, backgroundColor: 'rgba(255,255,255,0.04)', borderRadius: 12, borderWidth: 1, borderColor: 'rgba(255,255,255,0.08)', alignItems: 'center' },
    currencyChipActive: { backgroundColor: 'rgba(124,158,248,0.15)', borderColor: '#7c9ef8' },
    currencyText: { fontFamily: 'Outfit_500Medium', fontSize: 14, color: 'rgba(255,255,255,0.45)' },
    currencyTextActive: { color: '#7c9ef8', fontFamily: 'Outfit_600SemiBold' },
    checkboxTouch: { flexDirection: 'row', alignItems: 'center', flex: 1, marginRight: 10, paddingVertical: 4 },
    uiCheckbox: { width: 20, height: 20, borderRadius: 6, borderWidth: 2, borderColor: 'rgba(255,255,255,0.2)', justifyContent: 'center', alignItems: 'center', marginRight: 12 },
    uiCheckboxChecked: { backgroundColor: '#7c9ef8', borderColor: '#7c9ef8' },
    taxToggleContainer: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    backgroundColor: 'rgba(255,255,255,0.02)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.05)',
    borderRadius: 12,
    padding: 12,
    marginTop: 10,
    marginBottom: 10,
    height: 54,
},
taxCheckboxRow: {
    flexDirection: 'row',
    alignItems: 'center',
    flex: 1,
},
taxCheckbox: {
    width: 18,
    height: 18,
    borderRadius: 5,
    borderWidth: 2,
    borderColor: 'rgba(255,255,255,0.2)',
    justifyContent: 'center',
    alignItems: 'center',
    marginRight: 10,
},
taxCheckboxChecked: {
    backgroundColor: '#7c9ef8',
    borderColor: '#7c9ef8',
},
taxLabelText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 15,
    color: '#ffffff',
},
taxInputWrapper: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(255,255,255,0.04)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    borderRadius: 8,
    paddingHorizontal: 8,
    width: 85,
    height: 36,
},
taxTextInput: {
    flex: 1,
    fontFamily: 'Outfit_600SemiBold',
    color: '#ffffff',
    fontSize: 15,
    textAlign: 'right',
    paddingVertical: 0,
},
taxPercentSymbol: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 14,
    color: 'rgba(255,255,255,0.4)',
    marginLeft: 3,
},
taxCalculationSubtext: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 13,
    color: '#7c9ef8',
    marginTop: 4,
    marginBottom: 10,
    paddingHorizontal: 4,
},
conversionBadge: {
    backgroundColor: 'rgba(124,158,248,0.08)',
    borderRadius: 12,
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.2)',
    padding: 12,
    marginTop: 10,
},
conversionRateRow: {
    flexDirection: 'row',
    alignItems: 'center',
},
conversionRateLabel: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 13,
    color: '#7c9ef8',
},
convertedTotalRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    marginTop: 6,
    paddingTop: 6,
    borderTopWidth: 1,
    borderTopColor: 'rgba(124,158,248,0.15)',
},
convertedTotalLabel: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 13,
    color: 'rgba(255,255,255,0.6)',
},
convertedTotalValue: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#34C759',
},
equalAmountConvertedText: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: 'rgba(124,158,248,0.7)',
    marginTop: 2,
},
scanReceiptBanner: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(124,158,248,0.08)',
    borderRadius: 14,
    padding: 14,
    marginBottom: 16,
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.25)',
},
scanReceiptBannerActive: {
    backgroundColor: 'rgba(52,199,89,0.08)',
    borderColor: 'rgba(52,199,89,0.3)',
},
scanReceiptIconCircle: {
    width: 38,
    height: 38,
    borderRadius: 19,
    backgroundColor: '#7c9ef8',
    justifyContent: 'center',
    alignItems: 'center',
},
scanReceiptIconCircleActive: {
    backgroundColor: '#34C759',
},
scanReceiptTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#ffffff',
},
scanReceiptSub: {
    fontFamily: 'Outfit_300Light',
    fontSize: 12,
    color: 'rgba(255,255,255,0.6)',
    marginTop: 2,
},
scanReceiptAction: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(124,158,248,0.12)',
    paddingVertical: 6,
    paddingHorizontal: 10,
    borderRadius: 12,
    marginLeft: 8,
},
scanReceiptActionText: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 12,
    color: '#7c9ef8',
    marginRight: 2,
},
});