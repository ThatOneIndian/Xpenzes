import React, { useState, useEffect } from 'react';
import {
  View,
  Text,
  StyleSheet,
  Modal,
  TouchableOpacity,
  ScrollView,
  Image,
  ActivityIndicator,
  Alert,
  TextInput,
  Platform,
} from 'react-native';
import { Ionicons } from '@expo/vector-icons';
import * as ImagePicker from 'expo-image-picker';
import {
  ReceiptItem,
  ScannedReceipt,
  scanReceiptWithAI,
  calculateMemberSplits,
  getSampleReceipt,
  getSavedGeminiKey,
  saveGeminiKey,
} from '../utils/receiptScanner';

interface GroupMember {
  user_id: string;
  full_name: string;
}

interface ReceiptScannerModalProps {
  visible: boolean;
  onClose: () => void;
  groupMembers: GroupMember[];
  currencySymbol: string;
  onApplyReceipt: (result: {
    total: number;
    description: string;
    splits: Record<string, string>;
    involvedMemberIds: string[];
    receiptImageUri?: string;
  }) => void;
}

export default function ReceiptScannerModal({
  visible,
  onClose,
  groupMembers,
  currencySymbol,
  onApplyReceipt,
}: ReceiptScannerModalProps) {
  const [imageUri, setImageUri] = useState<string | null>(null);
  const [isScanning, setIsScanning] = useState(false);
  const [merchant, setMerchant] = useState('');
  const [items, setItems] = useState<ReceiptItem[]>([]);
  const [tax, setTax] = useState('0');
  const [tip, setTip] = useState('0');
  const [taxDistribution, setTaxDistribution] = useState<'proportional' | 'equal'>('proportional');

  // API Key State
  const [hasApiKey, setHasApiKey] = useState(false);
  const [apiKeyInput, setApiKeyInput] = useState('');
  const [showKeyModal, setShowKeyModal] = useState(false);

  // Check saved API key on mount/open
  useEffect(() => {
    if (visible) {
      getSavedGeminiKey().then((key) => {
        setHasApiKey(Boolean(key));
        if (key) setApiKeyInput(key);
      });
    }
  }, [visible]);

  // Reset state when modal is closed
  const handleReset = () => {
    setImageUri(null);
    setIsScanning(false);
    setMerchant('');
    setItems([]);
    setTax('0');
    setTip('0');
  };

  const handleClose = () => {
    handleReset();
    onClose();
  };

  // Launch Camera
  const handleTakePhoto = async () => {
    try {
      const permission = await ImagePicker.requestCameraPermissionsAsync();
      if (!permission.granted) {
        Alert.alert('Permission Denied', 'Camera access is required to take photos of receipts.');
        return;
      }

      const result = await ImagePicker.launchCameraAsync({
        mediaTypes: ['images'],
        allowsEditing: false,
        quality: 0.8,
        base64: true,
      });

      if (!result.canceled && result.assets && result.assets.length > 0) {
        const asset = result.assets[0];
        setImageUri(asset.uri);
        if (asset.base64) {
          processReceiptImage(asset.base64);
        } else {
          Alert.alert('Image Error', 'Could not read image data.');
        }
      }
    } catch (err: any) {
      console.error('Camera error:', err);
      Alert.alert('Camera Error', err.message || 'Could not launch camera.');
    }
  };

  // Launch Gallery
  const handlePickImage = async () => {
    try {
      const permission = await ImagePicker.requestMediaLibraryPermissionsAsync();
      if (!permission.granted) {
        Alert.alert('Permission Denied', 'Photo library access is required to choose receipt photos.');
        return;
      }

      const result = await ImagePicker.launchImageLibraryAsync({
        mediaTypes: ['images'],
        allowsEditing: false,
        quality: 0.8,
        base64: true,
      });

      if (!result.canceled && result.assets && result.assets.length > 0) {
        const asset = result.assets[0];
        setImageUri(asset.uri);
        if (asset.base64) {
          processReceiptImage(asset.base64);
        } else {
          Alert.alert('Image Error', 'Could not read image data.');
        }
      }
    } catch (err: any) {
      console.error('Gallery error:', err);
      Alert.alert('Gallery Error', err.message || 'Could not open photo library.');
    }
  };

  // Process image with Gemini Vision AI
  const processReceiptImage = async (base64: string) => {
    setIsScanning(true);
    try {
      const scanned = await scanReceiptWithAI(base64);
      applyScannedData(scanned);
    } catch (err: any) {
      console.error('AI Scan Error:', err);
      if (err.message === 'NO_API_KEY') {
        Alert.alert(
          'Gemini API Key Required',
          'To scan receipts automatically with AI, please enter a free Gemini API key, or test with a sample receipt.',
          [
            { text: 'Try Sample Receipt', onPress: () => applyScannedData(getSampleReceipt()) },
            { text: 'Enter API Key', onPress: () => setShowKeyModal(true) },
            { text: 'Cancel', style: 'cancel' },
          ]
        );
      } else if (err.message === 'INVALID_API_KEY') {
        Alert.alert('Invalid API Key', 'The provided Gemini API key was rejected. Please re-enter your key.', [
          { text: 'Update Key', onPress: () => setShowKeyModal(true) },
          { text: 'Cancel', style: 'cancel' },
        ]);
      } else {
        Alert.alert('Scan Failed', err.message || 'Could not read the receipt. You can manually enter items or try another photo.', [
          { text: 'Try Sample Receipt', onPress: () => applyScannedData(getSampleReceipt()) },
          { text: 'OK', style: 'cancel' },
        ]);
      }
    } finally {
      setIsScanning(false);
    }
  };

  const applyScannedData = (scanned: ScannedReceipt) => {
    setMerchant(scanned.merchant || '');
    setItems(scanned.items || []);
    setTax(scanned.tax > 0 ? scanned.tax.toFixed(2) : '0');
    setTip(scanned.tip > 0 ? scanned.tip.toFixed(2) : '0');
  };

  // Toggle member assignment for an individual item
  const toggleMemberForItem = (itemId: string, memberId: string) => {
    setItems((prev) =>
      prev.map((item) => {
        if (item.id !== itemId) return item;
        const isAssigned = item.assignedMemberIds.includes(memberId);
        const updated = isAssigned
          ? item.assignedMemberIds.filter((id) => id !== memberId)
          : [...item.assignedMemberIds, memberId];
        return { ...item, assignedMemberIds: updated };
      })
    );
  };

  // Assign item to everyone in the group
  const assignAllToItem = (itemId: string) => {
    const allIds = groupMembers.map((m) => m.user_id);
    setItems((prev) =>
      prev.map((item) => {
        if (item.id !== itemId) return item;
        const alreadyAll = item.assignedMemberIds.length === allIds.length;
        return {
          ...item,
          assignedMemberIds: alreadyAll ? [] : allIds,
        };
      })
    );
  };

  // Edit item name or price
  const updateItem = (itemId: string, field: 'name' | 'price', value: string) => {
    setItems((prev) =>
      prev.map((item) => {
        if (item.id !== itemId) return item;
        if (field === 'name') return { ...item, name: value };
        const parsed = parseFloat(value);
        return { ...item, price: isNaN(parsed) ? 0 : parsed };
      })
    );
  };

  // Delete an item
  const deleteItem = (itemId: string) => {
    setItems((prev) => prev.filter((item) => item.id !== itemId));
  };

  // Add a new blank item
  const addItem = () => {
    const newItem: ReceiptItem = {
      id: `manual-${Date.now()}-${Math.random().toString(36).substring(2, 6)}`,
      name: `Item ${items.length + 1}`,
      price: 0,
      assignedMemberIds: [],
    };
    setItems((prev) => [...prev, newItem]);
  };

  // Calculate live shares
  const numericTax = parseFloat(tax) || 0;
  const numericTip = parseFloat(tip) || 0;
  const { memberShares, subtotal, totalCalculated } = calculateMemberSplits(
    items,
    numericTax,
    numericTip,
    taxDistribution
  );

  const unassignedCount = items.filter((it) => it.assignedMemberIds.length === 0).length;

  // Apply to parent expense form
  const handleApply = () => {
    if (items.length === 0) {
      Alert.alert('No Items', 'Please add or scan at least one receipt item.');
      return;
    }

    if (unassignedCount > 0) {
      Alert.alert(
        'Unassigned Items',
        `There are ${unassignedCount} item(s) not assigned to anyone. Please assign them before applying, or delete them if not needed.`
      );
      return;
    }

    const assignedMemberIds = Object.keys(memberShares);
    if (assignedMemberIds.length === 0) {
      Alert.alert('No Assignees', 'Please assign at least one group member to receipt items.');
      return;
    }

    // Format splits into strings for AddExpense form
    const formattedSplits: Record<string, string> = {};
    groupMembers.forEach((m) => {
      const share = memberShares[m.user_id] || 0;
      formattedSplits[m.user_id] = share.toFixed(2);
    });

    const expenseDescription = merchant.trim()
      ? `Receipt: ${merchant.trim()}`
      : items.length <= 2
      ? items.map((i) => i.name).join(', ')
      : `Receipt (${items.length} items)`;

    onApplyReceipt({
      total: totalCalculated,
      description: expenseDescription,
      splits: formattedSplits,
      involvedMemberIds: assignedMemberIds,
      receiptImageUri: imageUri || undefined,
    });

    handleClose();
  };

  const handleSaveApiKey = async () => {
    if (!apiKeyInput.trim()) {
      Alert.alert('Error', 'Please enter a valid Gemini API key.');
      return;
    }
    await saveGeminiKey(apiKeyInput.trim());
    setHasApiKey(true);
    setShowKeyModal(false);
    Alert.alert('Success', 'Gemini API key saved! You can now scan receipts with AI.');
  };

  return (
    <Modal visible={visible} animationType="slide" presentationStyle="pageSheet" onRequestClose={handleClose}>
      <View style={styles.container}>
        {/* Header */}
        <View style={styles.header}>
          <TouchableOpacity onPress={handleClose} style={styles.closeBtn}>
            <Ionicons name="close" size={24} color="#ffffff" />
          </TouchableOpacity>
          <View style={{ alignItems: 'center' }}>
            <Text style={styles.title}>Receipt Scanner</Text>
            <Text style={styles.subtitle}>Scan & Assign Items</Text>
          </View>
          <TouchableOpacity onPress={() => setShowKeyModal(true)} style={styles.keyBtn}>
            <Ionicons name="key-outline" size={20} color={hasApiKey ? '#34C759' : '#7c9ef8'} />
          </TouchableOpacity>
        </View>

        <ScrollView
          contentContainerStyle={styles.scrollContent}
          keyboardShouldPersistTaps="handled"
          showsVerticalScrollIndicator={false}
        >
          {/* Action Row: Camera / Gallery */}
          {!imageUri && !isScanning && items.length === 0 ? (
            <View style={styles.emptyStateCard}>
              <View style={styles.emptyIconCircle}>
                <Ionicons name="receipt-outline" size={48} color="#7c9ef8" />
              </View>
              <Text style={styles.emptyTitle}>Snap or Upload a Receipt</Text>
              <Text style={styles.emptyDesc}>
                Take a photo of your restaurant or shopping bill. AI will automatically read every item and price so you can assign them to friends!
              </Text>

              <View style={styles.pickerButtonsRow}>
                <TouchableOpacity style={styles.cameraBtn} onPress={handleTakePhoto} activeOpacity={0.8}>
                  <Ionicons name="camera" size={22} color="#0b0c1a" style={{ marginRight: 8 }} />
                  <Text style={styles.cameraBtnText}>Take Photo</Text>
                </TouchableOpacity>

                <TouchableOpacity style={styles.galleryBtn} onPress={handlePickImage} activeOpacity={0.8}>
                  <Ionicons name="images-outline" size={22} color="#ffffff" style={{ marginRight: 8 }} />
                  <Text style={styles.galleryBtnText}>Choose Photo</Text>
                </TouchableOpacity>
              </View>

              <TouchableOpacity
                style={styles.sampleReceiptBtn}
                onPress={() => applyScannedData(getSampleReceipt())}
              >
                <Ionicons name="sparkles-outline" size={16} color="#7c9ef8" style={{ marginRight: 6 }} />
                <Text style={styles.sampleReceiptText}>Load Demo Receipt to Test</Text>
              </TouchableOpacity>
            </View>
          ) : null}

          {/* Scanning Progress */}
          {isScanning && (
            <View style={styles.scanningCard}>
              <ActivityIndicator size="large" color="#7c9ef8" style={{ marginBottom: 16 }} />
              <Text style={styles.scanningTitle}>Scanning Receipt...</Text>
              <Text style={styles.scanningSubtitle}>Extracting individual items, prices, tax & total</Text>
            </View>
          )}

          {/* Scanned Items Interface */}
          {items.length > 0 && !isScanning && (
            <View>
              {/* Receipt Image Strip & Controls */}
              {imageUri ? (
                <View style={styles.receiptStrip}>
                  <Image source={{ uri: imageUri }} style={styles.receiptThumb} />
                  <View style={{ flex: 1, marginLeft: 12 }}>
                    <Text style={styles.receiptStripTitle} numberOfLines={1}>
                      {merchant || 'Receipt Photo'}
                    </Text>
                    <Text style={styles.receiptStripSubtitle}>
                      {items.length} items detected
                    </Text>
                  </View>
                  <TouchableOpacity style={styles.retakeBtn} onPress={handleTakePhoto}>
                    <Ionicons name="camera-reverse-outline" size={18} color="#7c9ef8" />
                    <Text style={styles.retakeBtnText}>Retake</Text>
                  </TouchableOpacity>
                </View>
              ) : null}

              {/* Merchant input */}
              <View style={styles.merchantCard}>
                <Text style={styles.label}>Merchant / Restaurant</Text>
                <TextInput
                  style={styles.merchantInput}
                  value={merchant}
                  onChangeText={setMerchant}
                  placeholder="e.g., Sakura Sushi, Target"
                  placeholderTextColor="rgba(255,255,255,0.3)"
                />
              </View>

              {/* Items Section Header */}
              <View style={styles.sectionHeaderRow}>
                <View>
                  <Text style={styles.sectionTitle}>Itemized Expenses</Text>
                  <Text style={styles.sectionSubtitle}>Tap member avatars to assign who pays</Text>
                </View>
                <TouchableOpacity style={styles.addItemBtn} onPress={addItem}>
                  <Ionicons name="add-circle-outline" size={18} color="#7c9ef8" style={{ marginRight: 4 }} />
                  <Text style={styles.addItemBtnText}>Add Item</Text>
                </TouchableOpacity>
              </View>

              {/* Items List */}
              {items.map((item, idx) => {
                const assignedCount = item.assignedMemberIds.length;
                const perPerson = assignedCount > 0 ? (item.price / assignedCount).toFixed(2) : item.price.toFixed(2);
                const isAllAssigned = assignedCount === groupMembers.length;

                return (
                  <View key={item.id} style={styles.itemCard}>
                    {/* Item Top: Name, Price & Delete */}
                    <View style={styles.itemTopRow}>
                      <TextInput
                        style={styles.itemNameInput}
                        value={item.name}
                        onChangeText={(txt) => updateItem(item.id, 'name', txt)}
                        placeholder="Item name"
                        placeholderTextColor="rgba(255,255,255,0.3)"
                      />

                      <View style={styles.itemPriceWrapper}>
                        <Text style={styles.itemPriceSymbol}>{currencySymbol}</Text>
                        <TextInput
                          style={styles.itemPriceInput}
                          value={item.price > 0 ? String(item.price) : ''}
                          onChangeText={(txt) => updateItem(item.id, 'price', txt)}
                          placeholder="0.00"
                          placeholderTextColor="rgba(255,255,255,0.3)"
                          keyboardType="decimal-pad"
                        />
                      </View>

                      <TouchableOpacity style={styles.deleteItemBtn} onPress={() => deleteItem(item.id)}>
                        <Ionicons name="trash-outline" size={18} color="#FF3B30" />
                      </TouchableOpacity>
                    </View>

                    {/* Member Assignment Chips */}
                    <View style={styles.assignmentSection}>
                      <View style={styles.membersChipsRow}>
                        {groupMembers.map((member) => {
                          const isAssigned = item.assignedMemberIds.includes(member.user_id);
                          return (
                            <TouchableOpacity
                              key={`chip-${item.id}-${member.user_id}`}
                              style={[styles.memberChip, isAssigned && styles.memberChipSelected]}
                              onPress={() => toggleMemberForItem(item.id, member.user_id)}
                              activeOpacity={0.7}
                            >
                              <View style={[styles.avatarCircle, isAssigned && styles.avatarCircleSelected]}>
                                <Text style={[styles.avatarLetter, isAssigned && styles.avatarLetterSelected]}>
                                  {member.full_name.charAt(0).toUpperCase()}
                                </Text>
                              </View>
                              <Text
                                style={[styles.memberChipName, isAssigned && styles.memberChipNameSelected]}
                                numberOfLines={1}
                              >
                                {member.full_name.split(' ')[0]}
                              </Text>
                              {isAssigned && (
                                <Ionicons name="checkmark-circle" size={14} color="#7c9ef8" style={{ marginLeft: 4 }} />
                              )}
                            </TouchableOpacity>
                          );
                        })}

                        {/* "All" Quick Toggle */}
                        <TouchableOpacity
                          style={[styles.allChip, isAllAssigned && styles.allChipSelected]}
                          onPress={() => assignAllToItem(item.id)}
                        >
                          <Text style={[styles.allChipText, isAllAssigned && styles.allChipTextSelected]}>
                            {isAllAssigned ? 'Clear' : 'All'}
                          </Text>
                        </TouchableOpacity>
                      </View>

                      {/* Share Breakdown Text */}
                      <View style={styles.shareStatusRow}>
                        {assignedCount === 0 ? (
                          <Text style={styles.unassignedAlert}>
                            <Ionicons name="warning-outline" size={13} color="#FF9500" /> Tap friends above to assign
                          </Text>
                        ) : assignedCount === 1 ? (
                          <Text style={styles.singleAssignText}>
                            100% {groupMembers.find((m) => m.user_id === item.assignedMemberIds[0])?.full_name.split(' ')[0]} ({currencySymbol}{item.price.toFixed(2)})
                          </Text>
                        ) : (
                          <Text style={styles.sharedAssignText}>
                            Split {assignedCount} ways: {currencySymbol}{perPerson} each
                          </Text>
                        )}
                      </View>
                    </View>
                  </View>
                );
              })}

              {/* Tax & Tip Card */}
              <View style={styles.extrasCard}>
                <Text style={styles.extrasCardTitle}>Tax & Tip Distribution</Text>

                <View style={styles.extrasRow}>
                  <View style={styles.extraField}>
                    <Text style={styles.extraLabel}>Tax ({currencySymbol})</Text>
                    <TextInput
                      style={styles.extraInput}
                      value={tax}
                      onChangeText={setTax}
                      placeholder="0.00"
                      placeholderTextColor="rgba(255,255,255,0.3)"
                      keyboardType="decimal-pad"
                    />
                  </View>

                  <View style={styles.extraField}>
                    <Text style={styles.extraLabel}>Tip ({currencySymbol})</Text>
                    <TextInput
                      style={styles.extraInput}
                      value={tip}
                      onChangeText={setTip}
                      placeholder="0.00"
                      placeholderTextColor="rgba(255,255,255,0.3)"
                      keyboardType="decimal-pad"
                    />
                  </View>
                </View>

                {/* Distribution selector */}
                <View style={styles.distributionToggleRow}>
                  <Text style={styles.distribLabel}>Split Tax & Tip:</Text>
                  <View style={styles.distribOptions}>
                    <TouchableOpacity
                      style={[styles.distribBtn, taxDistribution === 'proportional' && styles.distribBtnActive]}
                      onPress={() => setTaxDistribution('proportional')}
                    >
                      <Text style={[styles.distribBtnText, taxDistribution === 'proportional' && styles.distribBtnTextActive]}>
                        Proportional (Fair)
                      </Text>
                    </TouchableOpacity>
                    <TouchableOpacity
                      style={[styles.distribBtn, taxDistribution === 'equal' && styles.distribBtnActive]}
                      onPress={() => setTaxDistribution('equal')}
                    >
                      <Text style={[styles.distribBtnText, taxDistribution === 'equal' && styles.distribBtnTextActive]}>
                        Equally
                      </Text>
                    </TouchableOpacity>
                  </View>
                </View>
              </View>

              {/* Real-time Summary Card */}
              <View style={styles.summaryCard}>
                <Text style={styles.summaryTitle}>Live Breakdown by Person</Text>
                {groupMembers.map((member) => {
                  const share = memberShares[member.user_id] || 0;
                  return (
                    <View key={`sum-${member.user_id}`} style={styles.summaryRow}>
                      <View style={styles.summaryMemberInfo}>
                        <View style={styles.summaryAvatar}>
                          <Text style={styles.summaryAvatarText}>{member.full_name.charAt(0).toUpperCase()}</Text>
                        </View>
                        <Text style={styles.summaryMemberName}>{member.full_name}</Text>
                      </View>
                      <Text style={[styles.summaryAmount, share > 0 ? styles.summaryAmountActive : styles.summaryAmountZero]}>
                        {currencySymbol}{share.toFixed(2)}
                      </Text>
                    </View>
                  );
                })}

                <View style={styles.summaryDivider} />

                <View style={styles.summaryTotalRow}>
                  <Text style={styles.summaryTotalLabel}>Grand Total</Text>
                  <Text style={styles.summaryTotalAmount}>
                    {currencySymbol}{totalCalculated.toFixed(2)}
                  </Text>
                </View>

                {unassignedCount > 0 && (
                  <View style={styles.warningBanner}>
                    <Ionicons name="alert-circle" size={16} color="#FF9500" style={{ marginRight: 6 }} />
                    <Text style={styles.warningBannerText}>
                      {unassignedCount} item(s) unassigned. Tap friends to assign every item.
                    </Text>
                  </View>
                )}
              </View>

              {/* Bottom Apply Button */}
              <TouchableOpacity
                style={[styles.applyButton, unassignedCount > 0 && styles.applyButtonDisabled]}
                onPress={handleApply}
                activeOpacity={0.8}
              >
                <Ionicons name="checkmark-circle" size={20} color="#0b0c1a" style={{ marginRight: 8 }} />
                <Text style={styles.applyButtonText}>Apply to Expense ({currencySymbol}{totalCalculated.toFixed(2)})</Text>
              </TouchableOpacity>
            </View>
          )}
        </ScrollView>

        {/* Gemini API Key Modal */}
        <Modal visible={showKeyModal} transparent animationType="fade" onRequestClose={() => setShowKeyModal(false)}>
          <View style={styles.modalBackdrop}>
            <View style={styles.keyModalCard}>
              <View style={styles.keyIconWrapper}>
                <Ionicons name="key" size={28} color="#7c9ef8" />
              </View>
              <Text style={styles.keyModalTitle}>Gemini API Key</Text>
              <Text style={styles.keyModalDesc}>
                Receipt scanning uses Google Gemini Vision to read items and prices. You can get a free API key at{' '}
                <Text style={{ color: '#7c9ef8' }}>aistudio.google.com</Text>.
              </Text>

              <TextInput
                style={styles.keyInput}
                value={apiKeyInput}
                onChangeText={setApiKeyInput}
                placeholder="AIzaSy..."
                placeholderTextColor="rgba(255,255,255,0.3)"
                autoCapitalize="none"
                autoCorrect={false}
                secureTextEntry
              />

              <View style={styles.keyModalActions}>
                <TouchableOpacity style={styles.keyCancelBtn} onPress={() => setShowKeyModal(false)}>
                  <Text style={styles.keyCancelText}>Cancel</Text>
                </TouchableOpacity>
                <TouchableOpacity style={styles.keySaveBtn} onPress={handleSaveApiKey}>
                  <Text style={styles.keySaveText}>Save Key</Text>
                </TouchableOpacity>
              </View>
            </View>
          </View>
        </Modal>
      </View>
    </Modal>
  );
}

const styles = StyleSheet.create({
  container: {
    flex: 1,
    backgroundColor: '#0b0c1a',
  },
  header: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    paddingHorizontal: 20,
    paddingTop: Platform.OS === 'ios' ? 18 : 24,
    paddingBottom: 16,
    borderBottomWidth: 1,
    borderBottomColor: 'rgba(255,255,255,0.06)',
    backgroundColor: '#12132a',
  },
  closeBtn: {
    width: 36,
    height: 36,
    borderRadius: 18,
    backgroundColor: 'rgba(255,255,255,0.06)',
    justifyContent: 'center',
    alignItems: 'center',
  },
  title: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 18,
    color: '#ffffff',
  },
  subtitle: {
    fontFamily: 'Outfit_300Light',
    fontSize: 12,
    color: 'rgba(255,255,255,0.45)',
  },
  keyBtn: {
    width: 36,
    height: 36,
    borderRadius: 18,
    backgroundColor: 'rgba(255,255,255,0.06)',
    justifyContent: 'center',
    alignItems: 'center',
  },
  scrollContent: {
    padding: 18,
    paddingBottom: 50,
  },

  // Empty State
  emptyStateCard: {
    backgroundColor: '#12132a',
    borderRadius: 24,
    padding: 26,
    alignItems: 'center',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    marginTop: 20,
  },
  emptyIconCircle: {
    width: 80,
    height: 80,
    borderRadius: 40,
    backgroundColor: 'rgba(124,158,248,0.1)',
    justifyContent: 'center',
    alignItems: 'center',
    marginBottom: 20,
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.25)',
  },
  emptyTitle: {
    fontFamily: 'CormorantGaramond_600SemiBold',
    fontSize: 26,
    color: '#ffffff',
    marginBottom: 10,
    textAlign: 'center',
  },
  emptyDesc: {
    fontFamily: 'Outfit_300Light',
    fontSize: 14,
    color: 'rgba(255,255,255,0.65)',
    textAlign: 'center',
    lineHeight: 22,
    marginBottom: 26,
  },
  pickerButtonsRow: {
    flexDirection: 'row',
    gap: 12,
    width: '100%',
    marginBottom: 16,
  },
  cameraBtn: {
    flex: 1,
    flexDirection: 'row',
    backgroundColor: '#7c9ef8',
    paddingVertical: 15,
    borderRadius: 14,
    alignItems: 'center',
    justifyContent: 'center',
  },
  cameraBtnText: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#0b0c1a',
  },
  galleryBtn: {
    flex: 1,
    flexDirection: 'row',
    backgroundColor: 'rgba(255,255,255,0.07)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.15)',
    paddingVertical: 15,
    borderRadius: 14,
    alignItems: 'center',
    justifyContent: 'center',
  },
  galleryBtnText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 15,
    color: '#ffffff',
  },
  sampleReceiptBtn: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingVertical: 8,
    paddingHorizontal: 14,
    borderRadius: 20,
    backgroundColor: 'rgba(124,158,248,0.08)',
  },
  sampleReceiptText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 13,
    color: '#7c9ef8',
  },

  // Scanning Card
  scanningCard: {
    backgroundColor: '#12132a',
    borderRadius: 20,
    padding: 30,
    alignItems: 'center',
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.3)',
    marginTop: 20,
  },
  scanningTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 18,
    color: '#ffffff',
    marginBottom: 6,
  },
  scanningSubtitle: {
    fontFamily: 'Outfit_300Light',
    fontSize: 13,
    color: 'rgba(255,255,255,0.6)',
    textAlign: 'center',
  },

  // Receipt Strip
  receiptStrip: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: '#12132a',
    borderRadius: 16,
    padding: 12,
    marginBottom: 14,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
  },
  receiptThumb: {
    width: 48,
    height: 48,
    borderRadius: 10,
    backgroundColor: '#0b0c1a',
  },
  receiptStripTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#ffffff',
  },
  receiptStripSubtitle: {
    fontFamily: 'Outfit_300Light',
    fontSize: 12,
    color: 'rgba(255,255,255,0.5)',
    marginTop: 2,
  },
  retakeBtn: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(124,158,248,0.1)',
    paddingHorizontal: 12,
    paddingVertical: 8,
    borderRadius: 12,
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.2)',
  },
  retakeBtnText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 12,
    color: '#7c9ef8',
    marginLeft: 4,
  },

  // Merchant input card
  merchantCard: {
    backgroundColor: '#12132a',
    borderRadius: 16,
    padding: 14,
    marginBottom: 16,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.06)',
  },
  label: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 12,
    color: 'rgba(255,255,255,0.4)',
    textTransform: 'uppercase',
    letterSpacing: 1,
    marginBottom: 6,
  },
  merchantInput: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 16,
    color: '#ffffff',
    paddingVertical: 6,
  },

  // Section Header
  sectionHeaderRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    marginBottom: 12,
    paddingHorizontal: 4,
  },
  sectionTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
    color: '#ffffff',
  },
  sectionSubtitle: {
    fontFamily: 'Outfit_300Light',
    fontSize: 12,
    color: 'rgba(255,255,255,0.45)',
  },
  addItemBtn: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(124,158,248,0.1)',
    paddingVertical: 6,
    paddingHorizontal: 12,
    borderRadius: 14,
  },
  addItemBtnText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 13,
    color: '#7c9ef8',
  },

  // Item Card
  itemCard: {
    backgroundColor: '#12132a',
    borderRadius: 18,
    padding: 14,
    marginBottom: 12,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.07)',
  },
  itemTopRow: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
    marginBottom: 12,
  },
  itemNameInput: {
    flex: 1,
    fontFamily: 'Outfit_500Medium',
    fontSize: 16,
    color: '#ffffff',
    paddingVertical: 4,
    marginRight: 10,
  },
  itemPriceWrapper: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(255,255,255,0.05)',
    borderRadius: 10,
    paddingHorizontal: 10,
    paddingVertical: 4,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
  },
  itemPriceSymbol: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 14,
    color: '#7c9ef8',
    marginRight: 2,
  },
  itemPriceInput: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
    color: '#ffffff',
    minWidth: 50,
    textAlign: 'right',
    paddingVertical: 2,
  },
  deleteItemBtn: {
    padding: 6,
    marginLeft: 8,
  },

  // Assignment Section
  assignmentSection: {
    borderTopWidth: 1,
    borderTopColor: 'rgba(255,255,255,0.05)',
    paddingTop: 10,
  },
  membersChipsRow: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 8,
    marginBottom: 8,
  },
  memberChip: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(255,255,255,0.04)',
    borderRadius: 20,
    paddingVertical: 5,
    paddingHorizontal: 10,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
  },
  memberChipSelected: {
    backgroundColor: 'rgba(124,158,248,0.15)',
    borderColor: '#7c9ef8',
  },
  avatarCircle: {
    width: 22,
    height: 22,
    borderRadius: 11,
    backgroundColor: 'rgba(255,255,255,0.1)',
    justifyContent: 'center',
    alignItems: 'center',
    marginRight: 6,
  },
  avatarCircleSelected: {
    backgroundColor: '#7c9ef8',
  },
  avatarLetter: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 11,
    color: 'rgba(255,255,255,0.7)',
  },
  avatarLetterSelected: {
    color: '#0b0c1a',
  },
  memberChipName: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 13,
    color: 'rgba(255,255,255,0.65)',
  },
  memberChipNameSelected: {
    color: '#ffffff',
    fontFamily: 'Outfit_600SemiBold',
  },
  allChip: {
    paddingVertical: 5,
    paddingHorizontal: 12,
    borderRadius: 20,
    backgroundColor: 'rgba(255,255,255,0.03)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    justifyContent: 'center',
  },
  allChipSelected: {
    backgroundColor: 'rgba(124,158,248,0.2)',
    borderColor: '#7c9ef8',
  },
  allChipText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 12,
    color: 'rgba(255,255,255,0.5)',
  },
  allChipTextSelected: {
    color: '#7c9ef8',
    fontFamily: 'Outfit_600SemiBold',
  },
  shareStatusRow: {
    marginTop: 2,
  },
  unassignedAlert: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: '#FF9500',
  },
  singleAssignText: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: 'rgba(255,255,255,0.65)',
  },
  sharedAssignText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 12,
    color: '#7c9ef8',
  },

  // Extras Card (Tax & Tip)
  extrasCard: {
    backgroundColor: '#12132a',
    borderRadius: 18,
    padding: 16,
    marginBottom: 16,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.06)',
  },
  extrasCardTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#ffffff',
    marginBottom: 12,
  },
  extrasRow: {
    flexDirection: 'row',
    gap: 12,
    marginBottom: 14,
  },
  extraField: {
    flex: 1,
  },
  extraLabel: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: 'rgba(255,255,255,0.45)',
    marginBottom: 6,
  },
  extraInput: {
    backgroundColor: 'rgba(255,255,255,0.04)',
    borderRadius: 10,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    paddingHorizontal: 12,
    paddingVertical: 10,
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
    color: '#ffffff',
  },
  distributionToggleRow: {
    borderTopWidth: 1,
    borderTopColor: 'rgba(255,255,255,0.05)',
    paddingTop: 12,
  },
  distribLabel: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: 'rgba(255,255,255,0.45)',
    marginBottom: 8,
  },
  distribOptions: {
    flexDirection: 'row',
    gap: 8,
  },
  distribBtn: {
    flex: 1,
    paddingVertical: 8,
    borderRadius: 10,
    backgroundColor: 'rgba(255,255,255,0.04)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    alignItems: 'center',
  },
  distribBtnActive: {
    backgroundColor: 'rgba(124,158,248,0.15)',
    borderColor: '#7c9ef8',
  },
  distribBtnText: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: 'rgba(255,255,255,0.5)',
  },
  distribBtnTextActive: {
    fontFamily: 'Outfit_600SemiBold',
    color: '#7c9ef8',
  },

  // Summary Card
  summaryCard: {
    backgroundColor: '#161836',
    borderRadius: 20,
    padding: 18,
    marginBottom: 20,
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.25)',
  },
  summaryTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#ffffff',
    marginBottom: 14,
  },
  summaryRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    marginBottom: 10,
  },
  summaryMemberInfo: {
    flexDirection: 'row',
    alignItems: 'center',
    flex: 1,
  },
  summaryAvatar: {
    width: 26,
    height: 26,
    borderRadius: 13,
    backgroundColor: 'rgba(124,158,248,0.2)',
    justifyContent: 'center',
    alignItems: 'center',
    marginRight: 10,
  },
  summaryAvatarText: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 12,
    color: '#7c9ef8',
  },
  summaryMemberName: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 15,
    color: '#ffffff',
  },
  summaryAmount: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
  },
  summaryAmountActive: {
    color: '#34C759',
  },
  summaryAmountZero: {
    color: 'rgba(255,255,255,0.25)',
  },
  summaryDivider: {
    height: 1,
    backgroundColor: 'rgba(255,255,255,0.08)',
    marginVertical: 12,
  },
  summaryTotalRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
  },
  summaryTotalLabel: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
    color: '#ffffff',
  },
  summaryTotalAmount: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 20,
    color: '#7c9ef8',
  },
  warningBanner: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(255,149,0,0.1)',
    borderRadius: 10,
    padding: 10,
    marginTop: 12,
    borderWidth: 1,
    borderColor: 'rgba(255,149,0,0.25)',
  },
  warningBannerText: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: '#FF9500',
    flex: 1,
  },

  // Apply Button
  applyButton: {
    flexDirection: 'row',
    backgroundColor: '#7c9ef8',
    borderRadius: 16,
    paddingVertical: 16,
    alignItems: 'center',
    justifyContent: 'center',
    shadowColor: '#7c9ef8',
    shadowOffset: { width: 0, height: 4 },
    shadowOpacity: 0.3,
    shadowRadius: 8,
    elevation: 4,
  },
  applyButtonDisabled: {
    opacity: 0.5,
  },
  applyButtonText: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
    color: '#0b0c1a',
  },

  // API Key Modal
  modalBackdrop: {
    flex: 1,
    backgroundColor: 'rgba(0,0,0,0.75)',
    justifyContent: 'center',
    alignItems: 'center',
    padding: 20,
  },
  keyModalCard: {
    width: '100%',
    backgroundColor: '#12132a',
    borderRadius: 24,
    padding: 24,
    alignItems: 'center',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.1)',
  },
  keyIconWrapper: {
    width: 60,
    height: 60,
    borderRadius: 30,
    backgroundColor: 'rgba(124,158,248,0.15)',
    justifyContent: 'center',
    alignItems: 'center',
    marginBottom: 16,
  },
  keyModalTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 20,
    color: '#ffffff',
    marginBottom: 8,
  },
  keyModalDesc: {
    fontFamily: 'Outfit_300Light',
    fontSize: 13,
    color: 'rgba(255,255,255,0.65)',
    textAlign: 'center',
    lineHeight: 20,
    marginBottom: 20,
  },
  keyInput: {
    width: '100%',
    backgroundColor: 'rgba(255,255,255,0.05)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.1)',
    borderRadius: 12,
    padding: 14,
    fontFamily: 'Outfit_400Regular',
    fontSize: 14,
    color: '#ffffff',
    marginBottom: 20,
  },
  keyModalActions: {
    flexDirection: 'row',
    gap: 12,
    width: '100%',
  },
  keyCancelBtn: {
    flex: 1,
    paddingVertical: 14,
    borderRadius: 12,
    backgroundColor: 'rgba(255,255,255,0.06)',
    alignItems: 'center',
  },
  keyCancelText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 15,
    color: '#ffffff',
  },
  keySaveBtn: {
    flex: 1,
    paddingVertical: 14,
    borderRadius: 12,
    backgroundColor: '#7c9ef8',
    alignItems: 'center',
  },
  keySaveText: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#0b0c1a',
  },
});
