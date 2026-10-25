import { File } from 'expo-file-system';
import * as Crypto from 'expo-crypto';
import { supabase } from './supabase';

const BUCKET = 'receipts';

/** Uploads a local receipt photo and returns its storage path (`<groupId>/<uuid>.jpg`). */
export const uploadReceiptPhoto = async (groupId: string, localUri: string): Promise<string> => {
  const path = `${groupId}/${Crypto.randomUUID()}.jpg`;
  const bytes = await new File(localUri).arrayBuffer();
  const { error } = await supabase.storage.from(BUCKET).upload(path, bytes, { contentType: 'image/jpeg' });
  if (error) throw error;
  return path;
};

/** A temporary (1 hour) link for viewing a private receipt photo. */
export const getReceiptPhotoUrl = async (path: string): Promise<string> => {
  const { data, error } = await supabase.storage.from(BUCKET).createSignedUrl(path, 60 * 60);
  if (error || !data) throw error || new Error('Could not load receipt photo');
  return data.signedUrl;
};

/** Best-effort cleanup; a leftover photo is harmless. */
export const removeReceiptPhotos = async (paths: (string | null | undefined)[]): Promise<void> => {
  const valid = paths.filter((p): p is string => !!p);
  if (valid.length === 0) return;
  const { error } = await supabase.storage.from(BUCKET).remove(valid);
  if (error) console.warn('Could not remove receipt photos:', error);
};
