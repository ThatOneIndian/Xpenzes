import * as Notifications from 'expo-notifications';
import * as Device from 'expo-device';
import Constants from 'expo-constants';
import { Platform } from 'react-native';
import { supabase } from './supabase';

// Show pushes as banners even while the app is open
Notifications.setNotificationHandler({
  handleNotification: async () => ({
    shouldShowBanner: true,
    shouldShowList: true,
    shouldPlaySound: true,
    shouldSetBadge: false,
  }),
});

let currentToken: string | null = null;

/** Asks for permission (once) and saves this device's push token for the signed-in user. */
export const registerForPushNotifications = async (): Promise<void> => {
  // Simulators and emulators can't receive pushes
  if (!Device.isDevice) return;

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
