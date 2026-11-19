import TextRecognition, { TextRecognitionScript, TextRecognitionResult } from '@react-native-ml-kit/text-recognition';
import { parseReceiptText, rowsFromOcrLines, ScannedReceipt } from './receiptScanner';

// On-device OCR (Google ML Kit, models bundled in the app). The photo never leaves the phone.

const toRows = (result: TextRecognitionResult) =>
  rowsFromOcrLines(result.blocks.flatMap((block) => block.lines));

/** Reads a local receipt photo on the device and parses items, tax, tip, total and currency. */
export const scanReceiptImage = async (imageUri: string): Promise<ScannedReceipt> => {
  let text = toRows(await TextRecognition.recognize(imageUri, TextRecognitionScript.LATIN));

  // Japanese receipts: re-read with the Japanese model so item names come through too
  if (/¥|円|[぀-ヿ]/.test(text)) {
    try {
      const japanese = toRows(await TextRecognition.recognize(imageUri, TextRecognitionScript.JAPANESE));
      if (japanese.trim()) text = japanese;
    } catch (err) {
      console.warn('Japanese text recognition failed, using Latin result:', err);
    }
  }

  if (!text.trim()) {
    throw new Error('Could not detect any readable text on the receipt. Try a clearer photo with good lighting.');
  }
  return parseReceiptText(text);
};
