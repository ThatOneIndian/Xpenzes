import type { User } from '@supabase/supabase-js';

/** True when the account can sign in with email + password (not Google-only). */
export const hasPasswordLogin = (user?: User | null): boolean => {
  if (!user) return false;
  const providers = (user.app_metadata?.providers as string[] | undefined) ?? [user.app_metadata?.provider];
  return providers.includes('email') || (user.identities ?? []).some((i) => i.provider === 'email');
};
