import AsyncStorage from '@react-native-async-storage/async-storage';

export interface ReceiptItem {
  id: string;
  name: string;
  price: number;
  assignedMemberIds: string[];
}

export interface ScannedReceipt {
  merchant?: string;
  items: ReceiptItem[];
  tax: number;
  tip: number;
  total: number;
  currency?: string;
}

const GEMINI_KEY_STORAGE = '@gemini_api_key';

export const getSavedGeminiKey = async (): Promise<string> => {
  try {
    const envKey = process.env.EXPO_PUBLIC_GEMINI_API_KEY;
    if (envKey && envKey.trim().length > 0) {
      return envKey.trim();
    }
    const saved = await AsyncStorage.getItem(GEMINI_KEY_STORAGE);
    return saved ? saved.trim() : '';
  } catch {
    return '';
  }
};

export const saveGeminiKey = async (key: string): Promise<void> => {
  try {
    await AsyncStorage.setItem(GEMINI_KEY_STORAGE, key.trim());
  } catch (err) {
    console.error('Error saving Gemini API key:', err);
  }
};

/**
 * Sends receipt image base64 to Gemini Vision API to extract itemized list
 */
export const scanReceiptWithAI = async (
  base64Image: string,
  providedKey?: string
): Promise<ScannedReceipt> => {
  const apiKey = (providedKey && providedKey.trim().length > 0)
    ? providedKey.trim()
    : await getSavedGeminiKey();

  if (!apiKey) {
    throw new Error('NO_API_KEY');
  }

  const prompt = `You are an expert receipt OCR assistant. Carefully analyze this receipt image and extract:
1. "merchant": The store or restaurant name (e.g., "Olive Garden", "Target"), or empty string if unknown.
2. "items": An array of each individual food, drink, or item purchased. Each item must have:
   - "name": Clean, concise product description.
   - "price": Numeric price as a positive float (without currency symbol). If multiple quantity was purchased, list the total line price or individual item.
3. "tax": The total tax amount as a float (0 if not found).
4. "tip": The tip/gratuity amount as a float (0 if not found).
5. "total": The grand total charged on the receipt as a float.
6. "currency": The currency code if detectable (USD, EUR, GBP, JPY), default "USD".

Important:
- Skip payment lines like "Visa", "MasterCard", "Change", "Cash", "Subtotal", "Balance Due", "Auth Code".
- Do NOT wrap in markdown like \`\`\`json. Return ONLY valid, raw JSON matching this schema:
{
  "merchant": "string",
  "items": [{"name": "string", "price": 0.00}],
  "tax": 0.00,
  "tip": 0.00,
  "total": 0.00,
  "currency": "USD"
}`;

  const requestBody = {
    contents: [
      {
        parts: [
          { text: prompt },
          {
            inline_data: {
              mime_type: 'image/jpeg',
              data: base64Image,
            },
          },
        ],
      },
    ],
    generationConfig: {
      temperature: 0.1,
      response_mime_type: 'application/json',
    },
  };

  const response = await fetch(
    `https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent?key=${apiKey}`,
    {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
      },
      body: JSON.stringify(requestBody),
    }
  );

  if (!response.ok) {
    const errorText = await response.text();
    console.error('Gemini API Error Response:', errorText);
    if (response.status === 400 || response.status === 403) {
      throw new Error('INVALID_API_KEY');
    }
    throw new Error(`Receipt analysis failed: ${response.statusText}`);
  }

  const data = await response.json();
  const rawText = data?.candidates?.[0]?.content?.parts?.[0]?.text;

  if (!rawText) {
    throw new Error('Could not parse receipt contents from AI response.');
  }

  // Clean any markdown formatting if present
  let cleaned = rawText.trim();
  if (cleaned.startsWith('```json')) {
    cleaned = cleaned.replace(/^```json/, '').replace(/```$/, '').trim();
  } else if (cleaned.startsWith('```')) {
    cleaned = cleaned.replace(/^```/, '').replace(/```$/, '').trim();
  }

  const parsed = JSON.parse(cleaned);

  const items: ReceiptItem[] = (parsed.items || []).map((item: any, idx: number) => ({
    id: `item-${Date.now()}-${idx}-${Math.random().toString(36).substring(2, 7)}`,
    name: String(item.name || `Item ${idx + 1}`).trim(),
    price: Math.max(0, parseFloat(item.price) || 0),
    assignedMemberIds: [],
  }));

  const tax = Math.max(0, parseFloat(parsed.tax) || 0);
  const tip = Math.max(0, parseFloat(parsed.tip) || 0);
  let total = parseFloat(parsed.total) || 0;

  if (total <= 0) {
    const itemsSum = items.reduce((sum, it) => sum + it.price, 0);
    total = itemsSum + tax + tip;
  }

  return {
    merchant: parsed.merchant || '',
    items,
    tax,
    tip,
    total: parseFloat(total.toFixed(2)),
    currency: parsed.currency || 'USD',
  };
};

/**
 * Calculates how much each group member owes based on:
 * 1. Assigned item prices (split equally if shared across multiple people)
 * 2. Tax and tip distribution (proportional to their item spend)
 */
export const calculateMemberSplits = (
  items: ReceiptItem[],
  tax: number,
  tip: number,
  taxDistribution: 'proportional' | 'equal' = 'proportional'
): { memberShares: Record<string, number>; subtotal: number; totalCalculated: number } => {
  const memberItemTotals: Record<string, number> = {};

  items.forEach((item) => {
    const sharers = item.assignedMemberIds;
    if (sharers.length > 0) {
      const share = item.price / sharers.length;
      sharers.forEach((memberId) => {
        memberItemTotals[memberId] = (memberItemTotals[memberId] || 0) + share;
      });
    }
  });

  const allAssignedMembers = Object.keys(memberItemTotals);
  const itemsSubtotal = Object.values(memberItemTotals).reduce((a, b) => a + b, 0);
  const totalExtra = (tax || 0) + (tip || 0);

  const memberShares: Record<string, number> = {};

  if (allAssignedMembers.length === 0) {
    return { memberShares: {}, subtotal: 0, totalCalculated: 0 };
  }

  allAssignedMembers.forEach((memberId) => {
    const personItemTotal = memberItemTotals[memberId] || 0;
    let extraShare = 0;

    if (totalExtra > 0) {
      if (taxDistribution === 'proportional' && itemsSubtotal > 0) {
        extraShare = (personItemTotal / itemsSubtotal) * totalExtra;
      } else {
        extraShare = totalExtra / allAssignedMembers.length;
      }
    }

    const personGrandTotal = personItemTotal + extraShare;
    memberShares[memberId] = parseFloat(personGrandTotal.toFixed(2));
  });

  const totalCalculated = Object.values(memberShares).reduce((a, b) => a + b, 0);

  return {
    memberShares,
    subtotal: parseFloat(itemsSubtotal.toFixed(2)),
    totalCalculated: parseFloat(totalCalculated.toFixed(2)),
  };
};

/**
 * Demo fallback receipt for instant testing without an API key
 */
export const getSampleReceipt = (): ScannedReceipt => {
  return {
    merchant: 'Sakura Japanese Bistro',
    currency: 'USD',
    tax: 4.25,
    tip: 8.00,
    total: 54.75,
    items: [
      {
        id: `demo-${Date.now()}-1`,
        name: 'Spicy Salmon Roll',
        price: 12.50,
        assignedMemberIds: [],
      },
      {
        id: `demo-${Date.now()}-2`,
        name: 'Tonkotsu Ramen',
        price: 16.00,
        assignedMemberIds: [],
      },
      {
        id: `demo-${Date.now()}-3`,
        name: 'Gyoza Dumplings (6pcs)',
        price: 8.00,
        assignedMemberIds: [],
      },
      {
        id: `demo-${Date.now()}-4`,
        name: 'Japanese Iced Green Tea',
        price: 6.00,
        assignedMemberIds: [],
      },
    ],
  };
};
