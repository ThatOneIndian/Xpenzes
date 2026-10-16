export interface ReceiptItem {
  id: string;
  name: string;
  price: number;
  priceText?: string;
  assignedMemberIds: string[];
}

export interface ScannedReceipt {
  merchant?: string;
  items: ReceiptItem[];
  tax: number;
  tip: number;
  total: number;
  currency?: string;
  rawText?: string;
}

const SUPPORTED_CURRENCIES = ['USD', 'JPY', 'EUR', 'GBP'];

// Keywords that indicate a line is a summary/footer/payment row rather than an individual item
const TOTAL_KEYWORDS = /\b(total|grand\s*total|amount\s*due|balance\s*due|total\s*due|amt\s*due|order\s*total)\b/i;
const SUBTOTAL_KEYWORDS = /\b(sub\s*total|subtotal|sub-total|net\s*amount|food\s*total|item\s*total)\b/i;
const TAX_KEYWORDS = /\b(sales\s*tax|state\s*tax|city\s*tax|local\s*tax|tax|vat|gst|hst|pst)\b/i;
const TIP_KEYWORDS = /\b(tip|gratuity|service\s*charge|auto\s*grat|srv\s*chg)\b/i;
const IGNORE_LINE_KEYWORDS = /\b(visa|mastercard|amex|discover|debit|credit|cash|change|tender|tendered|card\s*#|auth\s*code|approval|aid\s*:|tvr\s*:|thank\s*you|welcome|customer\s*copy|merchant\s*copy|server\s*:|table\s*:|guests?\s*:|check\s*#|order\s*#|receipt\s*#|trans\s*#|terminal|tel\s*:|phone|www\.|http|cashier|register|points|balance|savings|you\s*saved|discount\s*total)\b/i;

/**
 * Detects currency code from raw OCR text based on currency symbols or ISO codes
 */
const detectCurrencyFromText = (text: string): string => {
  if (/¥|\bJPY\b|円/.test(text)) return 'JPY';
  if (/€|\bEUR\b/.test(text)) return 'EUR';
  if (/£|\bGBP\b/.test(text)) return 'GBP';
  return 'USD';
};

/**
 * Parses a price token like "$14.99", "1,250", "14,50" into a numeric value
 */
const parsePriceValue = (rawPrice: string, isJPY: boolean): number => {
  const cleaned = rawPrice.replace(/[$€£¥,\s]/g, '').trim();
  const val = parseFloat(cleaned);
  if (isNaN(val) || val < 0) return 0;
  return isJPY ? Math.round(val) : val;
};

/**
 * Heuristic receipt text parser: converts raw OCR text lines into structured merchant,
 * individual line items, tax, tip, total, and currency without needing an LLM API key.
 */
export const parseReceiptText = (rawText: string): ScannedReceipt => {
  const detectedCurrency = detectCurrencyFromText(rawText);
  const isJPY = detectedCurrency === 'JPY';
  const decimals = isJPY ? 0 : 2;

  const lines = rawText
    .split(/\r?\n/)
    .map((l) => l.replace(/\t+/g, '   ').trim())
    .filter((l) => l.length > 0);

  let merchant = '';
  const items: ReceiptItem[] = [];
  let tax = 0;
  let tip = 0;
  let total = 0;
  let subtotal = 0;

  // Price regex at the end of a line:
  // Supports "$12.99", "12.99", "12.99 T", "12.99 F", "¥1,200", "1,200" (for JPY)
  const decimalPriceEndRegex = /^(.*?)\s+[$€£¥]?\s*(\d{1,5}(?:,\d{3})*\.\d{2})\s*[A-Z%]?$/i;
  const jpyPriceEndRegex = /^(.*?)\s+[¥$]?\s*(\d{2,6}(?:,\d{3})*|\d{1,3},\d{3})\s*[A-Z*]?$/i;

  // 1. Identify Merchant Name from top lines (first non-numeric, non-address, non-date line)
  for (let i = 0; i < Math.min(lines.length, 6); i++) {
    const candidate = lines[i].replace(/[*#=_~-]+/g, '').trim();
    if (
      candidate.length >= 3 &&
      candidate.length <= 40 &&
      !/^\d+$/.test(candidate) &&
      !/\d{1,2}[\/\-]\d{1,2}[\/\-]\d{2,4}/.test(candidate) &&
      !/\d{3}[\-\.\s]\d{3}[\-\.\s]\d{4}/.test(candidate) &&
      !/\b(st|ave|rd|blvd|dr|ln|way|suite|ste|fl|floor|tel|phone|receipt|welcome)\b/i.test(candidate) &&
      !decimalPriceEndRegex.test(candidate)
    ) {
      merchant = candidate;
      break;
    }
  }

  // 2. Scan lines for items, subtotal, tax, tip, and grand total
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];

    // Match line ending with a price
    const match = isJPY
      ? line.match(decimalPriceEndRegex) || line.match(jpyPriceEndRegex)
      : line.match(decimalPriceEndRegex);

    if (!match) continue;

    let label = match[1].trim();
    const priceNum = parsePriceValue(match[2], isJPY);

    if (priceNum <= 0 || priceNum > (isJPY ? 500000 : 10000)) continue;

    // Clean leading quantity or bullet markers (e.g., "1 x ", "2x ", "1 ", "- ")
    let quantity = 1;
    const qtyMatch = label.match(/^(\d{1,2})\s*[xX@]?\s+(.+)$/);
    if (qtyMatch && !/^\d{3,}$/.test(qtyMatch[2])) {
      quantity = parseInt(qtyMatch[1], 10) || 1;
      label = qtyMatch[2].trim();
    }

    // Remove trailing dots/dashes used as receipt leaders ("Burger ......... 14.99")
    label = label.replace(/[\.\-_]{2,}\s*$/, '').trim();
    // Remove trailing "@ 12.00" unit price annotations
    label = label.replace(/\s*@\s*[$€£¥]?\d+(\.\d{2})?$/, '').trim();

    if (!label || label.length < 2) continue;

    // Check if this line is Subtotal, Tax, Tip, or Grand Total
    if (SUBTOTAL_KEYWORDS.test(label)) {
      subtotal = priceNum;
      continue;
    }

    if (TAX_KEYWORDS.test(label)) {
      // Accumulate if multiple tax lines exist (e.g. State Tax + Local Tax)
      tax = parseFloat((tax + priceNum).toFixed(decimals));
      continue;
    }

    if (TIP_KEYWORDS.test(label)) {
      // Ignore suggested tip helper lines ("18% Tip 4.50", "20% = 5.00")
      if (/\b(15|18|20|22|25)\s*%|\bsuggested\b/i.test(line)) {
        continue;
      }
      tip = parseFloat((tip + priceNum).toFixed(decimals));
      continue;
    }

    if (TOTAL_KEYWORDS.test(label)) {
      if (priceNum >= total) {
        total = priceNum;
      }
      continue;
    }

    // Skip payment, card, change, date/time, or metadata lines
    if (IGNORE_LINE_KEYWORDS.test(label)) {
      continue;
    }

    // Skip lines that look like dates, times, or pure numbers/codes
    if (/^\d+[\-\/\s:]\d+/.test(label) || /^[\d\s#*\-]+$/.test(label)) {
      continue;
    }

    const displayItemName = quantity > 1 ? `${quantity}x ${label}` : label;

    items.push({
      id: `item-${Date.now()}-${i}-${Math.random().toString(36).substring(2, 7)}`,
      name: displayItemName,
      price: priceNum,
      priceText: priceNum.toFixed(decimals),
      assignedMemberIds: [],
    });
  }

  const itemsSum = items.reduce((sum, it) => sum + it.price, 0);

  // If tax wasn't explicitly matched, but total > itemsSum + tip and subtotal == itemsSum, infer tax
  if (tax === 0 && total > itemsSum + tip && subtotal > 0 && Math.abs(subtotal - itemsSum) < 0.05) {
    const inferredTax = total - subtotal - tip;
    if (inferredTax > 0 && inferredTax < subtotal * 0.25) {
      tax = parseFloat(inferredTax.toFixed(decimals));
    }
  }

  if (total <= 0) {
    total = parseFloat((itemsSum + tax + tip).toFixed(decimals));
  }

  return {
    merchant,
    items,
    tax,
    tip,
    total,
    currency: detectedCurrency,
    rawText,
  };
};

/**
 * Extracts text from a receipt image using a zero-config OCR pipeline
 * (no Google AI or user API key required) and parses line items, tax, tip, and total.
 */
export const scanReceiptImage = async (base64Image: string): Promise<ScannedReceipt> => {
  // Clean base64 prefix if present
  const cleanBase64 = base64Image.replace(/^data:image\/\w+;base64,/, '');
  const dataUri = `data:image/jpeg;base64,${cleanBase64}`;

  const runOcrEngine = async (engine: '1' | '2'): Promise<string> => {
    const formData = new FormData();
    formData.append('apikey', 'helloworld');
    formData.append('base64Image', dataUri);
    formData.append('language', 'eng');
    formData.append('isTable', 'true');
    formData.append('scale', 'true');
    formData.append('OCREngine', engine);

    const response = await fetch('https://api.ocr.space/parse/image', {
      method: 'POST',
      body: formData,
    });

    if (!response.ok) {
      throw new Error(`OCR service returned status ${response.status}`);
    }

    const result = await response.json();
    if (result?.IsErroredOnProcessing) {
      const errMsg = Array.isArray(result.ErrorMessage)
        ? result.ErrorMessage.join(', ')
        : String(result.ErrorMessage || 'OCR processing error');
      throw new Error(errMsg);
    }

    const parsedText = result?.ParsedResults?.[0]?.ParsedText || '';
    return parsedText.trim();
  };

  let extractedText = '';
  try {
    // Engine 2 is specialized for receipts, numbers, and special characters
    extractedText = await runOcrEngine('2');
  } catch {
    // Fallback to Engine 1 if Engine 2 is busy or fails
    extractedText = await runOcrEngine('1');
  }

  if (!extractedText) {
    throw new Error('Could not detect any readable text on the receipt. Try taking a clearer photo with good lighting.');
  }

  return parseReceiptText(extractedText);
};

/**
 * Calculates how much each group member owes based on:
 * 1. Assigned item prices (split equally if shared across multiple people)
 * 2. Tax and tip distribution (proportional to their item spend or equal)
 * 3. Deterministic cent-remainder distribution so shares sum to the exact total
 */
export const calculateMemberSplits = (
  items: ReceiptItem[],
  tax: number,
  tip: number,
  taxDistribution: 'proportional' | 'equal' = 'proportional',
  decimalPlaces: number = 2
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
  if (allAssignedMembers.length === 0) {
    return { memberShares: {}, subtotal: 0, totalCalculated: 0 };
  }

  const factor = Math.pow(10, decimalPlaces);
  const itemsSubtotal = Object.values(memberItemTotals).reduce((a, b) => a + b, 0);
  const totalExtra = (tax || 0) + (tip || 0);
  const exactExpectedTotal = itemsSubtotal + totalExtra;
  const targetTotalUnits = Math.round(exactExpectedTotal * factor);

  // Compute raw unrounded shares and floored integer units
  const rawUnitsMap: { memberId: string; flooredUnits: number; fractionalRemainder: number }[] =
    allAssignedMembers.map((memberId) => {
      const personItemTotal = memberItemTotals[memberId] || 0;
      let extraShare = 0;

      if (totalExtra > 0) {
        if (taxDistribution === 'proportional' && itemsSubtotal > 0) {
          extraShare = (personItemTotal / itemsSubtotal) * totalExtra;
        } else {
          extraShare = totalExtra / allAssignedMembers.length;
        }
      }

      const rawTotalUnits = (personItemTotal + extraShare) * factor;
      const flooredUnits = Math.floor(rawTotalUnits + 1e-9);
      return {
        memberId,
        flooredUnits,
        fractionalRemainder: rawTotalUnits - flooredUnits,
      };
    });

  const currentSumUnits = rawUnitsMap.reduce((sum, entry) => sum + entry.flooredUnits, 0);
  let remainderUnits = targetTotalUnits - currentSumUnits;

  // Sort by largest fractional remainder so the extra cent(s) go to the closest-to-rounding-up member
  const sortedForRemainder = [...rawUnitsMap].sort(
    (a, b) => b.fractionalRemainder - a.fractionalRemainder
  );

  for (let i = 0; i < sortedForRemainder.length && remainderUnits > 0; i++) {
    sortedForRemainder[i].flooredUnits += 1;
    remainderUnits -= 1;
  }

  const memberShares: Record<string, number> = {};
  rawUnitsMap.forEach((entry) => {
    memberShares[entry.memberId] = parseFloat((entry.flooredUnits / factor).toFixed(decimalPlaces));
  });

  const totalCalculated = Object.values(memberShares).reduce((a, b) => a + b, 0);

  return {
    memberShares,
    subtotal: parseFloat(itemsSubtotal.toFixed(decimalPlaces)),
    totalCalculated: parseFloat(totalCalculated.toFixed(decimalPlaces)),
  };
};

/**
 * Demo fallback receipt for instant testing
 */
export const getSampleReceipt = (): ScannedReceipt => {
  return {
    merchant: 'Sakura Izakaya',
    items: [
      {
        id: 'sample-1',
        name: 'Spicy Tuna Roll',
        price: 14.5,
        priceText: '14.50',
        assignedMemberIds: [],
      },
      {
        id: 'sample-2',
        name: 'Chicken Karaage (Shared)',
        price: 12.0,
        priceText: '12.00',
        assignedMemberIds: [],
      },
      {
        id: 'sample-3',
        name: 'Tonkotsu Ramen',
        price: 18.0,
        priceText: '18.00',
        assignedMemberIds: [],
      },
      {
        id: 'sample-4',
        name: 'Matcha Cheesecake',
        price: 9.5,
        priceText: '9.50',
        assignedMemberIds: [],
      },
    ],
    tax: 4.86,
    tip: 10.0,
    total: 68.86,
    currency: 'USD',
  };
};
