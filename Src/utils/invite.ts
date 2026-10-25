import AsyncStorage from '@react-native-async-storage/async-storage';

// Matches the "scheme" in app.json
const APP_SCHEME = 'hoshizora-xpenzes';
const PENDING_KEY = '@pending_group_invite';

export const buildInviteUrl = (code: string) => `${APP_SCHEME}://join/${code}`;

/** Pulls the invite code out of any URL shaped like ".../join/<code>". */
export const parseInviteCode = (url?: string | null): string | null => {
  if (!url) return null;
  const match = url.match(/\/join\/([A-Za-z0-9]+)/);
  return match ? match[1] : null;
};

// An invite opened while signed out is saved and used right after sign-in
export const savePendingInvite = (code: string) => AsyncStorage.setItem(PENDING_KEY, code).catch(() => {});

export const takePendingInvite = async (): Promise<string | null> => {
  try {
    const code = await AsyncStorage.getItem(PENDING_KEY);
    if (code) await AsyncStorage.removeItem(PENDING_KEY);
    return code;
  } catch {
    return null;
  }
};
