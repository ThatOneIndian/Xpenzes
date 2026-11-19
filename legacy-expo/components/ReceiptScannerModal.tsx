import React, { useState, useRef } from 'react';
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
} from 'react-native';
import { Ionicons } from '@expo/vector-icons';
import { CameraView, useCameraPermissions } from 'expo-camera';
import * as ImagePicker from 'expo-image-picker';
import { prepareReceiptImage } from '../utils/receiptImage';
import { scanReceiptImage } from '../utils/receiptOcr';
import {
  ReceiptItem,
  ScannedReceipt,
  parseReceiptText,
  calculateMemberSplits,
  getSampleReceipt,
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
  currencyCode?: string;
  onApplyReceipt: (result: {
    total: number;
    description: string;
    splits: Record<string, string>;
    involvedMemberIds: string[];
    receiptImageUri?: string;
    currency?: string;
  }) => void;
}

const CURRENCY_SYMBOLS: Record<string, string> = {
  USD: '$',
  JPY: '¥',
  EUR: '€',
  GBP: '£',
};

export default function ReceiptScannerModal({
  visible,
  onClose,
  groupMembers,
  currencySymbol,
  currencyCode = 'USD',
  onApplyReceipt,
}: ReceiptScannerModalProps) {
  const [cameraPermission, requestCameraPermission] = useCameraPermissions();
  const cameraRef = useRef<CameraView | null>(null);

  // Camera viewfinder state
  const [isCameraActive, setIsCameraActive] = useState(false);
  const [enableTorch, setEnableTorch] = useState(false);
  const [isCapturing, setIsCapturing] = useState(false);

  // Scanned receipt state
  const [imageUri, setImageUri] = useState<string | null>(null);
  const [isPreviewExpanded, setIsPreviewExpanded] = useState(false);
  const [isScanning, setIsScanning] = useState(false);
  const [merchant, setMerchant] = useState('');
  const [items, setItems] = useState<ReceiptItem[]>([]);
  const [tax, setTax] = useState('0');
  const [tip, setTip] = useState('0');
  const [detectedCurrency, setDetectedCurrency] = useState<string | null>(null);
  const [taxDistribution, setTaxDistribution] = useState<'proportional' | 'equal'>('proportional');

  // Optional raw text editor modal if user wants to paste or tweak OCR lines
  const [rawOcrText, setRawOcrText] = useState('');
  const [showTextParserModal, setShowTextParserModal] = useState(false);

  const activeCurrencyCode = detectedCurrency || currencyCode || 'USD';
  const activeSymbol = CURRENCY_SYMBOLS[activeCurrencyCode] || currencySymbol || '$';
  const decimalPlaces = activeCurrencyCode === 'JPY' ? 0 : 2;

  // Explicitly clear scanned receipt state when starting a new scan
  const handleReset = () => {
    setIsCameraActive(false);
    setEnableTorch(false);
    setImageUri(null);
    setIsPreviewExpanded(false);
    setIsScanning(false);
    setMerchant('');
    setItems([]);
    setTax('0');
    setTip('0');
    setRawOcrText('');
    setDetectedCurrency(null);
  };

  // Close modal WITHOUT wiping state so "Review" re-opens with existing items intact
  const handleClose = () => {
    setIsCameraActive(false);
    setEnableTorch(false);
    onClose();
  };

  // Open in-app Expo Camera viewfinder
  const handleOpenCamera = async () => {
    try {
      if (!cameraPermission?.granted) {
        const perm = await requestCameraPermission();
        if (!perm.granted) {
          Alert.alert(
            'Camera Permission Needed',
            'Please grant camera permission to take a photo of your receipt.'
          );
          return;
        }
      }
      setIsCameraActive(true);
    } catch (err: any) {
      console.error('Error requesting camera permission:', err);
      Alert.alert('Camera Error', err.message || 'Could not access camera.');
    }
  };

  // Snap photo from embedded Expo CameraView
  const handleCaptureFromCamera = async () => {
    if (!cameraRef.current || isCapturing) return;
    setIsCapturing(true);
    try {
      const photo = await cameraRef.current.takePictureAsync({ quality: 0.9 });

      if (photo && photo.uri) {
        setIsCameraActive(false);
        setEnableTorch(false);
        await handleReceiptPhoto(photo.uri, photo.width);
      }
    } catch (err: any) {
      console.error('Capture error:', err);
      Alert.alert('Capture Error', err.message || 'Failed to capture photo.');
    } finally {
      setIsCapturing(false);
    }
  };

  // Pick image from gallery using expo-image-picker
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
        quality: 1,
      });

      if (!result.canceled && result.assets && result.assets.length > 0) {
        const asset = result.assets[0];
        setIsCameraActive(false);
        await handleReceiptPhoto(asset.uri, asset.width);
      }
    } catch (err: any) {
      console.error('Gallery error:', err);
      Alert.alert('Gallery Error', err.message || 'Could not open photo library.');
    }
  };

  // Shrinks the photo (faster to read, smaller to store), then reads it on the device
  const handleReceiptPhoto = async (uri: string, width?: number) => {
    let photoUri = uri;
    try {
      photoUri = await prepareReceiptImage(uri, width);
    } catch (err) {
      console.warn('Could not shrink receipt photo, using the original:', err);
    }
    setImageUri(photoUri);
    await processReceiptImage(photoUri);
  };

  const startManualEntryWithPhoto = () => {
    setItems([
      {
        id: `manual-${Date.now()}-1`,
        name: 'Item 1',
        price: 0,
        priceText: '',
        assignedMemberIds: [],
      },
    ]);
  };

  // Read the photo with on-device OCR, then the line-item parser
  const processReceiptImage = async (photoUri: string) => {
    setIsScanning(true);
    try {
      const scanned = await scanReceiptImage(photoUri);
      if (scanned.rawText) {
        setRawOcrText(scanned.rawText);
      }
      if (scanned.items.length === 0) {
        Alert.alert(
          'No Line Items Detected',
          'We captured your receipt photo, but could not automatically separate the item prices. You can add the items below while viewing the receipt photo, or edit the scanned text.',
          [
            {
              text: 'Add Items Manually',
              onPress: () => {
                setMerchant(scanned.merchant || '');
                startManualEntryWithPhoto();
              },
            },
            ...(scanned.rawText
              ? [
                  {
                    text: 'View Scanned Text',
                    onPress: () => {
                      setMerchant(scanned.merchant || '');
                      startManualEntryWithPhoto();
                      setShowTextParserModal(true);
                    },
                  },
                ]
              : []),
          ]
        );
        return;
      }
      applyScannedData(scanned);
    } catch (err: any) {
      console.error('Receipt OCR Error:', err);
      Alert.alert(
        'Could Not Auto-Read Receipt',
        'We saved your receipt photo so you can view it and enter the items below, or try scanning again with brighter lighting.',
        [
          { text: 'Enter Items from Photo', onPress: startManualEntryWithPhoto },
          { text: 'Load Demo Receipt', onPress: () => applyScannedData(getSampleReceipt()) },
          { text: 'Retake', onPress: handleOpenCamera, style: 'cancel' },
        ]
      );
    } finally {
      setIsScanning(false);
    }
  };

  const applyScannedData = (scanned: ScannedReceipt) => {
    const scannedCurr = scanned.currency || currencyCode || 'USD';
    const decimals = scannedCurr === 'JPY' ? 0 : 2;
    setDetectedCurrency(scannedCurr);
    setMerchant(scanned.merchant || '');
    if (scanned.rawText) {
      setRawOcrText(scanned.rawText);
    }
    setItems(
      (scanned.items || []).map((it) => ({
        ...it,
        priceText: it.priceText ?? (it.price > 0 ? it.price.toFixed(decimals) : ''),
      }))
    );
    setTax(scanned.tax > 0 ? scanned.tax.toFixed(decimals) : '0');
    setTip(scanned.tip > 0 ? scanned.tip.toFixed(decimals) : '0');
  };

  // Re-parse edited raw text
  const handleReparseText = () => {
    if (!rawOcrText.trim()) {
      Alert.alert('Empty Text', 'Please enter or paste receipt lines (e.g. "Burger 14.99").');
      return;
    }
    const parsed = parseReceiptText(rawOcrText);
    if (parsed.items.length === 0) {
      Alert.alert(
        'No Items Matched',
        'Make sure each item line ends with a price (for example: "Spicy Tuna Roll 14.50").'
      );
      return;
    }
    applyScannedData(parsed);
    setShowTextParserModal(false);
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

  // Edit item name or price while preserving raw decimal string input
  const updateItem = (itemId: string, field: 'name' | 'price', value: string) => {
    setItems((prev) =>
      prev.map((item) => {
        if (item.id !== itemId) return item;
        if (field === 'name') return { ...item, name: value };
        const parsed = parseFloat(value);
        return {
          ...item,
          priceText: value,
          price: isNaN(parsed) || parsed < 0 ? 0 : parsed,
        };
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
      priceText: '',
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
    taxDistribution,
    decimalPlaces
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
      formattedSplits[m.user_id] = share.toFixed(decimalPlaces);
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
      currency: activeCurrencyCode,
    });

    handleClose();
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
            <Text style={styles.subtitle}>
              {isCameraActive ? 'Position Receipt in Frame' : 'Scan & Assign Items'}
            </Text>
          </View>
          <TouchableOpacity
            onPress={() => setShowTextParserModal(true)}
            style={styles.keyBtn}
          >
            <Ionicons name="document-text-outline" size={20} color="#7c9ef8" />
          </TouchableOpacity>
        </View>

        {/* --- IN-APP EXPO CAMERA VIEWFINDER --- */}
        {isCameraActive ? (
          <View style={styles.cameraContainer}>
            <CameraView
              ref={cameraRef}
              style={styles.cameraView}
              facing="back"
              enableTorch={enableTorch}
            >
              {/* Framing Guide Overlay */}
              <View style={styles.cameraOverlay}>
                <View style={styles.cameraTopBar}>
                  <TouchableOpacity
                    style={[styles.cameraControlPill, enableTorch && styles.cameraControlPillActive]}
                    onPress={() => setEnableTorch((prev) => !prev)}
                  >
                    <Ionicons
                      name={enableTorch ? 'flash' : 'flash-off-outline'}
                      size={18}
                      color={enableTorch ? '#0b0c1a' : '#ffffff'}
                    />
                    <Text style={[styles.cameraControlText, enableTorch && { color: '#0b0c1a' }]}>
                      {enableTorch ? 'Flash On' : 'Flash'}
                    </Text>
                  </TouchableOpacity>

                  <TouchableOpacity
                    style={styles.cameraControlPill}
                    onPress={() => {
                      setIsCameraActive(false);
                      setEnableTorch(false);
                    }}
                  >
                    <Ionicons name="close" size={18} color="#ffffff" />
                    <Text style={styles.cameraControlText}>Cancel</Text>
                  </TouchableOpacity>
                </View>

                <View style={styles.receiptGuideBox}>
                  <View style={[styles.guideCorner, styles.cornerTL]} />
                  <View style={[styles.guideCorner, styles.cornerTR]} />
                  <View style={[styles.guideCorner, styles.cornerBL]} />
                  <View style={[styles.guideCorner, styles.cornerBR]} />
                  <Text style={styles.guideHintText}>
                    Align receipt edges & prices clearly inside frame
                  </Text>
                </View>

                {/* Bottom Shutter & Gallery Bar */}
                <View style={styles.cameraBottomBar}>
                  <TouchableOpacity style={styles.cameraSideBtn} onPress={handlePickImage}>
                    <Ionicons name="images-outline" size={24} color="#ffffff" />
                    <Text style={styles.cameraSideBtnLabel}>Photos</Text>
                  </TouchableOpacity>

                  <TouchableOpacity
                    style={styles.shutterOuter}
                    onPress={handleCaptureFromCamera}
                    disabled={isCapturing}
                    activeOpacity={0.8}
                  >
                    <View style={styles.shutterInner}>
                      {isCapturing ? (
                        <ActivityIndicator color="#0b0c1a" />
                      ) : (
                        <Ionicons name="camera" size={28} color="#0b0c1a" />
                      )}
                    </View>
                  </TouchableOpacity>

                  <TouchableOpacity
                    style={styles.cameraSideBtn}
                    onPress={() => {
                      setIsCameraActive(false);
                      setShowTextParserModal(true);
                    }}
                  >
                    <Ionicons name="create-outline" size={24} color="#ffffff" />
                    <Text style={styles.cameraSideBtnLabel}>Paste Text</Text>
                  </TouchableOpacity>
                </View>
              </View>
            </CameraView>
          </View>
        ) : (
          <ScrollView
            contentContainerStyle={styles.scrollContent}
            keyboardShouldPersistTaps="handled"
            showsVerticalScrollIndicator={false}
          >
            {/* Empty State: Launch Expo Camera / Gallery / Demo */}
            {!imageUri && !isScanning && items.length === 0 ? (
              <View style={styles.emptyStateCard}>
                <View style={styles.emptyIconCircle}>
                  <Ionicons name="camera-outline" size={48} color="#7c9ef8" />
                </View>
                <Text style={styles.emptyTitle}>Snap or Upload a Receipt</Text>
                <Text style={styles.emptyDesc}>
                  Use the built-in camera to take a photo of your receipt. We will automatically extract the items and prices so you can tap friends to split each item!
                </Text>

                <View style={styles.pickerButtonsRow}>
                  <TouchableOpacity style={styles.cameraBtn} onPress={handleOpenCamera} activeOpacity={0.8}>
                    <Ionicons name="camera" size={22} color="#0b0c1a" style={{ marginRight: 8 }} />
                    <Text style={styles.cameraBtnText}>Open Camera</Text>
                  </TouchableOpacity>

                  <TouchableOpacity style={styles.galleryBtn} onPress={handlePickImage} activeOpacity={0.8}>
                    <Ionicons name="images-outline" size={22} color="#ffffff" style={{ marginRight: 8 }} />
                    <Text style={styles.galleryBtnText}>Choose Photo</Text>
                  </TouchableOpacity>
                </View>

                <View style={styles.secondaryActionsRow}>
                  <TouchableOpacity
                    style={styles.sampleReceiptBtn}
                    onPress={() => applyScannedData(getSampleReceipt())}
                  >
                    <Ionicons name="receipt-outline" size={16} color="#7c9ef8" style={{ marginRight: 6 }} />
                    <Text style={styles.sampleReceiptText}>Load Demo Receipt</Text>
                  </TouchableOpacity>

                  <TouchableOpacity
                    style={styles.sampleReceiptBtn}
                    onPress={() => setShowTextParserModal(true)}
                  >
                    <Ionicons name="document-text-outline" size={16} color="#7c9ef8" style={{ marginRight: 6 }} />
                    <Text style={styles.sampleReceiptText}>Paste Receipt Text</Text>
                  </TouchableOpacity>
                </View>
              </View>
            ) : null}

            {/* Scanning Progress */}
            {isScanning && (
              <View style={styles.scanningCard}>
                {imageUri && <Image source={{ uri: imageUri }} style={styles.scanningPreviewImage} />}
                <ActivityIndicator size="large" color="#7c9ef8" style={{ marginBottom: 16 }} />
                <Text style={styles.scanningTitle}>Reading Receipt...</Text>
                <Text style={styles.scanningSubtitle}>Detecting line items, prices, tax & total</Text>
              </View>
            )}

            {/* Scanned Items Interface */}
            {items.length > 0 && !isScanning && (
              <View>
                {/* Receipt Image Strip & Controls */}
                <View style={styles.receiptStrip}>
                  {imageUri ? (
                    <TouchableOpacity onPress={() => setIsPreviewExpanded((prev) => !prev)}>
                      <Image source={{ uri: imageUri }} style={styles.receiptThumb} />
                    </TouchableOpacity>
                  ) : (
                    <View
                      style={[
                        styles.receiptThumb,
                        { justifyContent: 'center', alignItems: 'center', backgroundColor: 'rgba(124,158,248,0.12)' },
                      ]}
                    >
                      <Ionicons name="receipt-outline" size={22} color="#7c9ef8" />
                    </View>
                  )}
                  <View style={{ flex: 1, marginLeft: 12 }}>
                    <Text style={styles.receiptStripTitle} numberOfLines={1}>
                      {merchant || 'Receipt Items'}
                    </Text>
                    <Text style={styles.receiptStripSubtitle}>
                      {items.length} item(s) • {activeCurrencyCode} ({activeSymbol})
                      {imageUri ? ' • Tap photo to zoom' : ''}
                    </Text>
                  </View>
                  <TouchableOpacity style={styles.retakeBtn} onPress={handleReset}>
                    <Ionicons name="camera-reverse-outline" size={16} color="#7c9ef8" />
                    <Text style={styles.retakeBtnText}>New Scan</Text>
                  </TouchableOpacity>
                </View>

                {/* Expandable Receipt Photo Preview */}
                {imageUri && isPreviewExpanded && (
                  <View style={styles.expandedPhotoCard}>
                    <Image source={{ uri: imageUri }} style={styles.expandedPhoto} resizeMode="contain" />
                    <TouchableOpacity
                      style={styles.collapsePhotoBtn}
                      onPress={() => setIsPreviewExpanded(false)}
                    >
                      <Text style={styles.collapsePhotoBtnText}>Hide Photo Preview</Text>
                    </TouchableOpacity>
                  </View>
                )}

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
                {items.map((item) => {
                  const assignedCount = item.assignedMemberIds.length;
                  const perPerson =
                    assignedCount > 0
                      ? (item.price / assignedCount).toFixed(decimalPlaces)
                      : item.price.toFixed(decimalPlaces);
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
                          <Text style={styles.itemPriceSymbol}>{activeSymbol}</Text>
                          <TextInput
                            style={styles.itemPriceInput}
                            value={
                              item.priceText !== undefined
                                ? item.priceText
                                : item.price > 0
                                ? item.price.toFixed(decimalPlaces)
                                : ''
                            }
                            onChangeText={(txt) => updateItem(item.id, 'price', txt)}
                            placeholder={decimalPlaces === 0 ? '0' : '0.00'}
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
                              100%{' '}
                              {groupMembers
                                .find((m) => m.user_id === item.assignedMemberIds[0])
                                ?.full_name.split(' ')[0]}{' '}
                              ({activeSymbol}
                              {item.price.toFixed(decimalPlaces)})
                            </Text>
                          ) : (
                            <Text style={styles.sharedAssignText}>
                              Split {assignedCount} ways: {activeSymbol}
                              {perPerson} each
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
                      <Text style={styles.extraLabel}>Tax ({activeSymbol})</Text>
                      <TextInput
                        style={styles.extraInput}
                        value={tax}
                        onChangeText={setTax}
                        placeholder={decimalPlaces === 0 ? '0' : '0.00'}
                        placeholderTextColor="rgba(255,255,255,0.3)"
                        keyboardType="decimal-pad"
                      />
                    </View>

                    <View style={styles.extraField}>
                      <Text style={styles.extraLabel}>Tip ({activeSymbol})</Text>
                      <TextInput
                        style={styles.extraInput}
                        value={tip}
                        onChangeText={setTip}
                        placeholder={decimalPlaces === 0 ? '0' : '0.00'}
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
                        <Text
                          style={[
                            styles.distribBtnText,
                            taxDistribution === 'proportional' && styles.distribBtnTextActive,
                          ]}
                        >
                          Proportional (Fair)
                        </Text>
                      </TouchableOpacity>
                      <TouchableOpacity
                        style={[styles.distribBtn, taxDistribution === 'equal' && styles.distribBtnActive]}
                        onPress={() => setTaxDistribution('equal')}
                      >
                        <Text
                          style={[styles.distribBtnText, taxDistribution === 'equal' && styles.distribBtnTextActive]}
                        >
                          Equally
                        </Text>
                      </TouchableOpacity>
                    </View>
                  </View>
                </View>

                {/* Live Per-Person Summary Card */}
                <View style={styles.summaryCard}>
                  <Text style={styles.summaryTitle}>Per-Person Breakdown</Text>

                  {groupMembers.map((member) => {
                    const personTotal = memberShares[member.user_id] || 0;
                    const isAssignedAny = personTotal > 0;

                    return (
                      <View
                        key={`summary-${member.user_id}`}
                        style={[styles.summaryMemberRow, !isAssignedAny && { opacity: 0.4 }]}
                      >
                        <View style={styles.summaryMemberLeft}>
                          <View style={styles.summaryAvatar}>
                            <Text style={styles.summaryAvatarText}>
                              {member.full_name.charAt(0).toUpperCase()}
                            </Text>
                          </View>
                          <Text style={styles.summaryMemberName}>{member.full_name}</Text>
                        </View>
                        <Text style={styles.summaryMemberAmount}>
                          {activeSymbol}
                          {personTotal.toFixed(decimalPlaces)}
                        </Text>
                      </View>
                    );
                  })}

                  <View style={styles.summaryDivider} />

                  <View style={styles.summaryFooterRow}>
                    <Text style={styles.summaryFooterLabel}>Assigned Items Subtotal</Text>
                    <Text style={styles.summaryFooterValue}>
                      {activeSymbol}
                      {subtotal.toFixed(decimalPlaces)}
                    </Text>
                  </View>
                  <View style={styles.summaryFooterRow}>
                    <Text style={styles.summaryFooterLabel}>Tax + Tip</Text>
                    <Text style={styles.summaryFooterValue}>
                      {activeSymbol}
                      {(numericTax + numericTip).toFixed(decimalPlaces)}
                    </Text>
                  </View>
                  <View style={[styles.summaryFooterRow, { marginTop: 6 }]}>
                    <Text style={styles.summaryGrandTotalLabel}>Total Receipt Split</Text>
                    <Text style={styles.summaryGrandTotalValue}>
                      {activeSymbol}
                      {totalCalculated.toFixed(decimalPlaces)}
                    </Text>
                  </View>
                </View>

                {/* Apply Button */}
                <TouchableOpacity
                  style={[styles.applyBtn, unassignedCount > 0 && styles.applyBtnWarning]}
                  onPress={handleApply}
                  activeOpacity={0.85}
                >
                  <Ionicons
                    name={unassignedCount > 0 ? 'alert-circle-outline' : 'checkmark-done-circle'}
                    size={22}
                    color="#0b0c1a"
                    style={{ marginRight: 8 }}
                  />
                  <Text style={styles.applyBtnText}>
                    {unassignedCount > 0
                      ? `Assign Remaining ${unassignedCount} Item(s)`
                      : `Apply Splits to Expense (${activeSymbol}${totalCalculated.toFixed(decimalPlaces)})`}
                  </Text>
                </TouchableOpacity>
              </View>
            )}
          </ScrollView>
        )}

        {/* Raw Receipt Text Parser / Editor Modal */}
        <Modal
          visible={showTextParserModal}
          transparent
          animationType="fade"
          onRequestClose={() => setShowTextParserModal(false)}
        >
          <View style={styles.keyModalBackdrop}>
            <View style={styles.keyModalCard}>
              <View style={styles.keyModalHeader}>
                <Ionicons name="document-text" size={28} color="#7c9ef8" />
                <Text style={styles.keyModalTitle}>Receipt Text Parser</Text>
              </View>
              <Text style={styles.keyModalDesc}>
                Paste or edit receipt lines below (one item per line with its price at the end, e.g.{' '}
                <Text style={{ color: '#7c9ef8' }}>Spicy Tuna Roll 14.50</Text>) to automatically build your itemized list:
              </Text>

              <TextInput
                style={[styles.keyInput, { height: 150, textAlignVertical: 'top' }]}
                value={rawOcrText}
                onChangeText={setRawOcrText}
                placeholder={'Sakura Sushi\nSpicy Tuna Roll 14.50\nChicken Karaage 12.00\nTax 2.35\nTotal 28.85'}
                placeholderTextColor="rgba(255,255,255,0.3)"
                multiline
              />

              <View style={styles.keyModalButtons}>
                <TouchableOpacity
                  style={styles.keyCancelBtn}
                  onPress={() => setShowTextParserModal(false)}
                >
                  <Text style={styles.keyCancelText}>Cancel</Text>
                </TouchableOpacity>
                <TouchableOpacity style={styles.keySaveBtn} onPress={handleReparseText}>
                  <Text style={styles.keySaveText}>Extract Items</Text>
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
    alignItems: 'center',
    justifyContent: 'space-between',
    paddingHorizontal: 20,
    paddingVertical: 16,
    backgroundColor: '#12132a',
    borderBottomWidth: 1,
    borderBottomColor: 'rgba(255,255,255,0.08)',
  },
  closeBtn: {
    width: 38,
    height: 38,
    borderRadius: 19,
    backgroundColor: 'rgba(255,255,255,0.06)',
    justifyContent: 'center',
    alignItems: 'center',
  },
  keyBtn: {
    width: 38,
    height: 38,
    borderRadius: 19,
    backgroundColor: 'rgba(255,255,255,0.06)',
    justifyContent: 'center',
    alignItems: 'center',
  },
  title: {
    fontFamily: 'CormorantGaramond_600SemiBold',
    fontSize: 24,
    color: '#ffffff',
  },
  subtitle: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: 'rgba(255,255,255,0.45)',
  },
  // --- Camera Viewfinder Styles ---
  cameraContainer: {
    flex: 1,
    backgroundColor: '#000',
  },
  cameraView: {
    flex: 1,
  },
  cameraOverlay: {
    flex: 1,
    backgroundColor: 'rgba(0,0,0,0.25)',
    justifyContent: 'space-between',
    padding: 20,
  },
  cameraTopBar: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    marginTop: 8,
  },
  cameraControlPill: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(11,12,26,0.75)',
    paddingHorizontal: 14,
    paddingVertical: 8,
    borderRadius: 20,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.18)',
    gap: 6,
  },
  cameraControlPillActive: {
    backgroundColor: '#7c9ef8',
    borderColor: '#7c9ef8',
  },
  cameraControlText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 13,
    color: '#ffffff',
  },
  receiptGuideBox: {
    flex: 1,
    marginVertical: 24,
    marginHorizontal: 12,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.22)',
    borderRadius: 20,
    justifyContent: 'flex-end',
    alignItems: 'center',
    paddingBottom: 16,
  },
  guideCorner: {
    position: 'absolute',
    width: 28,
    height: 28,
    borderColor: '#7c9ef8',
  },
  cornerTL: {
    top: -2,
    left: -2,
    borderTopWidth: 4,
    borderLeftWidth: 4,
    borderTopLeftRadius: 16,
  },
  cornerTR: {
    top: -2,
    right: -2,
    borderTopWidth: 4,
    borderRightWidth: 4,
    borderTopRightRadius: 16,
  },
  cornerBL: {
    bottom: -2,
    left: -2,
    borderBottomWidth: 4,
    borderLeftWidth: 4,
    borderBottomLeftRadius: 16,
  },
  cornerBR: {
    bottom: -2,
    right: -2,
    borderBottomWidth: 4,
    borderRightWidth: 4,
    borderBottomRightRadius: 16,
  },
  guideHintText: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 13,
    color: '#ffffff',
    backgroundColor: 'rgba(11,12,26,0.75)',
    paddingHorizontal: 14,
    paddingVertical: 6,
    borderRadius: 12,
    overflow: 'hidden',
  },
  cameraBottomBar: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-around',
    paddingBottom: 20,
  },
  cameraSideBtn: {
    alignItems: 'center',
    justifyContent: 'center',
    width: 72,
  },
  cameraSideBtnLabel: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: '#ffffff',
    marginTop: 4,
  },
  shutterOuter: {
    width: 78,
    height: 78,
    borderRadius: 39,
    borderWidth: 4,
    borderColor: '#ffffff',
    justifyContent: 'center',
    alignItems: 'center',
    backgroundColor: 'rgba(255,255,255,0.15)',
  },
  shutterInner: {
    width: 62,
    height: 62,
    borderRadius: 31,
    backgroundColor: '#7c9ef8',
    justifyContent: 'center',
    alignItems: 'center',
  },
  scrollContent: {
    padding: 20,
    paddingBottom: 50,
  },
  emptyStateCard: {
    backgroundColor: '#12132a',
    borderRadius: 24,
    padding: 28,
    alignItems: 'center',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    marginTop: 10,
  },
  emptyIconCircle: {
    width: 88,
    height: 88,
    borderRadius: 44,
    backgroundColor: 'rgba(124,158,248,0.12)',
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.3)',
    justifyContent: 'center',
    alignItems: 'center',
    marginBottom: 18,
  },
  emptyTitle: {
    fontFamily: 'CormorantGaramond_600SemiBold',
    fontSize: 26,
    color: '#ffffff',
    marginBottom: 8,
    textAlign: 'center',
  },
  emptyDesc: {
    fontFamily: 'Outfit_300Light',
    fontSize: 14,
    color: 'rgba(255,255,255,0.6)',
    textAlign: 'center',
    lineHeight: 21,
    marginBottom: 24,
  },
  pickerButtonsRow: {
    flexDirection: 'row',
    gap: 12,
    width: '100%',
  },
  cameraBtn: {
    flex: 1,
    flexDirection: 'row',
    backgroundColor: '#7c9ef8',
    paddingVertical: 14,
    borderRadius: 14,
    justifyContent: 'center',
    alignItems: 'center',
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
    paddingVertical: 14,
    borderRadius: 14,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.14)',
    justifyContent: 'center',
    alignItems: 'center',
  },
  galleryBtnText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 15,
    color: '#ffffff',
  },
  secondaryActionsRow: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    justifyContent: 'center',
    gap: 10,
    marginTop: 18,
  },
  sampleReceiptBtn: {
    flexDirection: 'row',
    alignItems: 'center',
    paddingVertical: 9,
    paddingHorizontal: 14,
    borderRadius: 20,
    backgroundColor: 'rgba(124,158,248,0.08)',
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.2)',
  },
  sampleReceiptText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 13,
    color: '#7c9ef8',
  },
  scanningCard: {
    backgroundColor: '#12132a',
    borderRadius: 20,
    padding: 35,
    alignItems: 'center',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    marginTop: 20,
  },
  scanningPreviewImage: {
    width: 110,
    height: 140,
    borderRadius: 12,
    marginBottom: 16,
    opacity: 0.7,
  },
  scanningTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 18,
    color: '#ffffff',
    marginBottom: 6,
  },
  scanningSubtitle: {
    fontFamily: 'Outfit_300Light',
    fontSize: 14,
    color: 'rgba(255,255,255,0.5)',
    textAlign: 'center',
  },
  receiptStrip: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: '#12132a',
    padding: 12,
    borderRadius: 16,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    marginBottom: 14,
  },
  receiptThumb: {
    width: 48,
    height: 48,
    borderRadius: 10,
    backgroundColor: 'rgba(255,255,255,0.05)',
  },
  receiptStripTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
    color: '#ffffff',
  },
  receiptStripSubtitle: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: 'rgba(255,255,255,0.45)',
    marginTop: 2,
  },
  retakeBtn: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(124,158,248,0.12)',
    paddingHorizontal: 12,
    paddingVertical: 8,
    borderRadius: 12,
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.25)',
  },
  retakeBtnText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 13,
    color: '#7c9ef8',
    marginLeft: 4,
  },
  expandedPhotoCard: {
    backgroundColor: '#12132a',
    borderRadius: 16,
    padding: 12,
    marginBottom: 14,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    alignItems: 'center',
  },
  expandedPhoto: {
    width: '100%',
    height: 280,
    borderRadius: 10,
  },
  collapsePhotoBtn: {
    marginTop: 10,
    paddingVertical: 6,
    paddingHorizontal: 14,
    borderRadius: 12,
    backgroundColor: 'rgba(255,255,255,0.06)',
  },
  collapsePhotoBtnText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 12,
    color: '#7c9ef8',
  },
  merchantCard: {
    backgroundColor: '#12132a',
    padding: 14,
    borderRadius: 16,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    marginBottom: 18,
  },
  label: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 11,
    color: 'rgba(255,255,255,0.4)',
    textTransform: 'uppercase',
    letterSpacing: 1.2,
    marginBottom: 6,
  },
  merchantInput: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 16,
    color: '#ffffff',
    paddingVertical: 4,
  },
  sectionHeaderRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    marginBottom: 12,
  },
  sectionTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#ffffff',
  },
  sectionSubtitle: {
    fontFamily: 'Outfit_300Light',
    fontSize: 12,
    color: 'rgba(255,255,255,0.45)',
    marginTop: 2,
  },
  addItemBtn: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(124,158,248,0.12)',
    paddingHorizontal: 12,
    paddingVertical: 7,
    borderRadius: 16,
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.25)',
  },
  addItemBtnText: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 13,
    color: '#7c9ef8',
  },
  itemCard: {
    backgroundColor: '#12132a',
    borderRadius: 16,
    padding: 14,
    marginBottom: 12,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
  },
  itemTopRow: {
    flexDirection: 'row',
    alignItems: 'center',
    marginBottom: 12,
  },
  itemNameInput: {
    flex: 1,
    fontFamily: 'Outfit_500Medium',
    fontSize: 15,
    color: '#ffffff',
    backgroundColor: 'rgba(255,255,255,0.04)',
    borderRadius: 10,
    paddingHorizontal: 12,
    paddingVertical: 8,
    marginRight: 8,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.07)',
  },
  itemPriceWrapper: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(255,255,255,0.04)',
    borderRadius: 10,
    paddingHorizontal: 10,
    paddingVertical: 8,
    width: 95,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.07)',
    marginRight: 8,
  },
  itemPriceSymbol: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 14,
    color: 'rgba(255,255,255,0.45)',
    marginRight: 3,
  },
  itemPriceInput: {
    flex: 1,
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#ffffff',
    padding: 0,
  },
  deleteItemBtn: {
    width: 34,
    height: 34,
    borderRadius: 10,
    backgroundColor: 'rgba(255,59,48,0.1)',
    justifyContent: 'center',
    alignItems: 'center',
  },
  assignmentSection: {
    borderTopWidth: 1,
    borderTopColor: 'rgba(255,255,255,0.06)',
    paddingTop: 10,
  },
  membersChipsRow: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 8,
  },
  memberChip: {
    flexDirection: 'row',
    alignItems: 'center',
    backgroundColor: 'rgba(255,255,255,0.04)',
    paddingVertical: 6,
    paddingHorizontal: 10,
    borderRadius: 20,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
  },
  memberChipSelected: {
    backgroundColor: 'rgba(124,158,248,0.16)',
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
    fontFamily: 'Outfit_500Medium',
    fontSize: 13,
    color: 'rgba(255,255,255,0.6)',
    maxWidth: 80,
  },
  memberChipNameSelected: {
    color: '#ffffff',
    fontFamily: 'Outfit_600SemiBold',
  },
  allChip: {
    paddingVertical: 6,
    paddingHorizontal: 12,
    borderRadius: 20,
    backgroundColor: 'rgba(255,255,255,0.04)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.1)',
    justifyContent: 'center',
    alignItems: 'center',
  },
  allChipSelected: {
    backgroundColor: 'rgba(52,199,89,0.18)',
    borderColor: '#34C759',
  },
  allChipText: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 12,
    color: 'rgba(255,255,255,0.55)',
  },
  allChipTextSelected: {
    color: '#34C759',
  },
  shareStatusRow: {
    marginTop: 8,
  },
  unassignedAlert: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: '#FF9500',
  },
  singleAssignText: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: '#34C759',
  },
  sharedAssignText: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 12,
    color: '#7c9ef8',
  },
  extrasCard: {
    backgroundColor: '#12132a',
    borderRadius: 16,
    padding: 16,
    marginTop: 6,
    marginBottom: 16,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
  },
  extrasCardTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 14,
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
    color: 'rgba(255,255,255,0.5)',
    marginBottom: 6,
  },
  extraInput: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
    color: '#ffffff',
    backgroundColor: 'rgba(255,255,255,0.04)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
    borderRadius: 10,
    paddingHorizontal: 12,
    paddingVertical: 10,
  },
  distributionToggleRow: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'space-between',
  },
  distribLabel: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 13,
    color: 'rgba(255,255,255,0.6)',
  },
  distribOptions: {
    flexDirection: 'row',
    backgroundColor: 'rgba(255,255,255,0.04)',
    borderRadius: 10,
    padding: 3,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.08)',
  },
  distribBtn: {
    paddingVertical: 6,
    paddingHorizontal: 10,
    borderRadius: 8,
  },
  distribBtnActive: {
    backgroundColor: 'rgba(124,158,248,0.2)',
  },
  distribBtnText: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 12,
    color: 'rgba(255,255,255,0.45)',
  },
  distribBtnTextActive: {
    color: '#7c9ef8',
    fontFamily: 'Outfit_600SemiBold',
  },
  summaryCard: {
    backgroundColor: '#12132a',
    borderRadius: 16,
    padding: 16,
    marginBottom: 20,
    borderWidth: 1,
    borderColor: 'rgba(124,158,248,0.2)',
  },
  summaryTitle: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 15,
    color: '#7c9ef8',
    marginBottom: 12,
  },
  summaryMemberRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    alignItems: 'center',
    paddingVertical: 8,
  },
  summaryMemberLeft: {
    flexDirection: 'row',
    alignItems: 'center',
  },
  summaryAvatar: {
    width: 28,
    height: 28,
    borderRadius: 14,
    backgroundColor: 'rgba(124,158,248,0.15)',
    justifyContent: 'center',
    alignItems: 'center',
    marginRight: 10,
  },
  summaryAvatarText: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 13,
    color: '#7c9ef8',
  },
  summaryMemberName: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 15,
    color: '#ffffff',
  },
  summaryMemberAmount: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
    color: '#ffffff',
  },
  summaryDivider: {
    height: 1,
    backgroundColor: 'rgba(255,255,255,0.08)',
    marginVertical: 12,
  },
  summaryFooterRow: {
    flexDirection: 'row',
    justifyContent: 'space-between',
    marginBottom: 4,
  },
  summaryFooterLabel: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 13,
    color: 'rgba(255,255,255,0.5)',
  },
  summaryFooterValue: {
    fontFamily: 'Outfit_500Medium',
    fontSize: 13,
    color: 'rgba(255,255,255,0.75)',
  },
  summaryGrandTotalLabel: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
    color: '#ffffff',
  },
  summaryGrandTotalValue: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 18,
    color: '#34C759',
  },
  applyBtn: {
    flexDirection: 'row',
    backgroundColor: '#7c9ef8',
    paddingVertical: 16,
    borderRadius: 14,
    justifyContent: 'center',
    alignItems: 'center',
  },
  applyBtnWarning: {
    backgroundColor: '#FF9500',
  },
  applyBtnText: {
    fontFamily: 'Outfit_600SemiBold',
    fontSize: 16,
    color: '#0b0c1a',
  },
  keyModalBackdrop: {
    flex: 1,
    backgroundColor: 'rgba(11,12,26,0.85)',
    justifyContent: 'center',
    alignItems: 'center',
    padding: 20,
  },
  keyModalCard: {
    width: '100%',
    backgroundColor: '#12132a',
    borderRadius: 20,
    padding: 22,
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.1)',
  },
  keyModalHeader: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 8,
    marginBottom: 10,
  },
  keyModalTitle: {
    fontFamily: 'CormorantGaramond_600SemiBold',
    fontSize: 24,
    color: '#ffffff',
  },
  keyModalDesc: {
    fontFamily: 'Outfit_300Light',
    fontSize: 14,
    color: 'rgba(255,255,255,0.65)',
    lineHeight: 20,
    marginBottom: 16,
  },
  keyInput: {
    fontFamily: 'Outfit_400Regular',
    fontSize: 14,
    color: '#ffffff',
    backgroundColor: 'rgba(255,255,255,0.05)',
    borderWidth: 1,
    borderColor: 'rgba(255,255,255,0.12)',
    borderRadius: 12,
    padding: 12,
    marginBottom: 18,
  },
  keyModalButtons: {
    flexDirection: 'row',
    gap: 10,
  },
  keyCancelBtn: {
    flex: 1,
    paddingVertical: 12,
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
    paddingVertical: 12,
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
