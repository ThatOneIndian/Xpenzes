import AsyncStorage from '@react-native-async-storage/async-storage';
import * as SecureStore from 'expo-secure-store';
import { Platform } from 'react-native';

// Supabase auth storage backed by the device keychain/keystore.
// SecureStore values are size-limited (~2 KB), and Supabase sessions can be bigger,
// so each value is split into chunks: `${key}.count` plus `${key}.0`, `${key}.1`, ...
// Sessions saved by older builds in AsyncStorage are moved over on first read.

const CHUNK_SIZE = 1800;

const countKey = (key: string) => `${key}.count`;
const chunkKey = (key: string, i: number) => `${key}.${i}`;

const removeChunks = async (key: string) => {
  const count = Number(await SecureStore.getItemAsync(countKey(key))) || 0;
  for (let i = 0; i < count; i++) {
    await SecureStore.deleteItemAsync(chunkKey(key, i));
  }
  await SecureStore.deleteItemAsync(countKey(key));
};

const setItem = async (key: string, value: string) => {
  await removeChunks(key);
  const chunks = Math.max(1, Math.ceil(value.length / CHUNK_SIZE));
  for (let i = 0; i < chunks; i++) {
    await SecureStore.setItemAsync(chunkKey(key, i), value.slice(i * CHUNK_SIZE, (i + 1) * CHUNK_SIZE));
  }
  // Write the count last so a half-written value is never read back
  await SecureStore.setItemAsync(countKey(key), String(chunks));
};

const getItem = async (key: string): Promise<string | null> => {
  const countRaw = await SecureStore.getItemAsync(countKey(key));

  if (countRaw === null) {
    // One-time migration from AsyncStorage (pre-SecureStore builds)
    const legacy = await AsyncStorage.getItem(key);
    if (legacy !== null) {
      await setItem(key, legacy);
      await AsyncStorage.removeItem(key);
    }
    return legacy;
  }

  const parts: string[] = [];
  for (let i = 0; i < Number(countRaw); i++) {
    const part = await SecureStore.getItemAsync(chunkKey(key, i));
    if (part === null) return null; // corrupted/partial write
    parts.push(part);
  }
  return parts.join('');
};

const removeItem = async (key: string) => {
  await removeChunks(key);
  await AsyncStorage.removeItem(key);
};

// SecureStore isn't available on web, so keep AsyncStorage there
export const authStorage = Platform.OS === 'web' ? AsyncStorage : { getItem, setItem, removeItem };
