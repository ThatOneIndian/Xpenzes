import type * as NotificationsTypes from 'expo-notifications';
import * as Device from 'expo-device';
import Constants, { ExecutionEnvironment } from 'expo-constants';
import { Platform } from 'react-native';
import { supabase } from './supabase';

type NotificationsModule = typeof NotificationsTypes;

// Expo Go doesn't include push support (importing expo-notifications crashes on Android),
// so the module is loaded lazily and push is simply turned off there.
const isExpoGo = Constants.executionEnvironment === ExecutionEnvironment.StoreClient;
let notificationsModule: NotificationsModule | null | undefined;

export const getNotifications = (): NotificationsModule | null => {
  if (notificationsModule !== undefined) return notificationsModule;
  if (isExpoGo) {
    notificationsModule = null;
    return null;
  }
  try {
    notificationsModule = require('expo-notifications') as NotificationsModule;
    // Show pushes as banners even while the app is open
    notificationsModule.setNotificationHandler({
      handleNotification: async () => ({
        shouldShowBanner: true,
        shouldShowList: true,
        shouldPlaySound: true,
        shouldSetBadge: false,
      }),
    });
  } catch (error) {
    console.warn('Push notifications unavailable:', error);
    notificationsModule = null;
  }
  return notificationsModule;
};

let currentToken: string | null = null;

/** Asks for permission (once) and saves this device's push token for the signed-in user. */
export const registerForPushNotifications = async (): Promise<void> => {
  const Notifications = getNotifications();
  // Simulators, emulators and Expo Go can't receive pushes
  if (!Notifications || !Device.isDevice) return;

  try {
    if (Platform.OS === 'android') {
      await Notifications.setNotificationChannelAsync('default', {
        name: 'Default',
        importance: Notifications.AndroidImportance.HIGH,
      });
    }

    const { status: existing } = await Notifications.getPermissionsAsync();
    const status = existing === 'granted' ? existing : (await Notifications.requestPermissionsAsync()).status;
    if (status !== 'granted') return;

    const projectId = Constants.expoConfig?.extra?.eas?.projectId ?? Constants.easConfig?.projectId;
    const { data: token } = await Notifications.getExpoPushTokenAsync({ projectId });

    const { error } = await supabase.rpc('register_push_token', { p_token: token });
    if (error) throw error;
    currentToken = token;
  } catch (error) {
    console.warn('Push registration failed:', error);
  }
};

/** Stops pushes to this device. Call before signing out (needs the session). */
export const unregisterPushNotifications = async (): Promise<void> => {
  if (!currentToken) return;
  try {
    await supabase.from('push_tokens').delete().eq('token', currentToken);
  } catch (error) {
    console.warn('Push unregister failed:', error);
  }
  currentToken = null;
};

/** Runs `onTap` when the user taps a push. Returns a cleanup function. */
export const onNotificationTapped = (onTap: () => void): (() => void) => {
  const Notifications = getNotifications();
  if (!Notifications) return () => {};
  const subscription = Notifications.addNotificationResponseReceivedListener(onTap);
  return () => subscription.remove();
};
