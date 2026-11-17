import { ImageManipulator, SaveFormat } from 'expo-image-manipulator';

// 2000px wide keeps receipt text sharp for on-device OCR while keeping the saved
// receipt photo small (a few hundred KB instead of several MB).
const MAX_WIDTH = 2000;
const JPEG_QUALITY = 0.7;

/** Shrinks a receipt photo for scanning and storage. Returns the new local file. */
export const prepareReceiptImage = async (uri: string, width?: number): Promise<string> => {
  const context = ImageManipulator.manipulate(uri);
  // Only shrink; never upscale small images
  if (!width || width > MAX_WIDTH) context.resize({ width: MAX_WIDTH });
  const image = await context.renderAsync();
  const result = await image.saveAsync({ format: SaveFormat.JPEG, compress: JPEG_QUALITY });
  return result.uri;
};
