import { Button } from "react-native";
import { supabase } from "../utils/supabase";
import * as WebBrowser from "expo-web-browser";
import { makeRedirectUri } from "expo-auth-session";
import { createSessionFromUrl } from "../utils/supabase";

WebBrowser.maybeCompleteAuthSession();

export default function GoogleSignIn() {
  
  const handleLogin = async () => {
    const redirectUrl = makeRedirectUri({
      scheme: 'xpenzes',
      path: 'auth/callback',
    });

    console.log("🚀 Redirecting to:", redirectUrl); 

    const { data, error } = await supabase.auth.signInWithOAuth({
      provider: "google",
      options: {
        redirectTo: redirectUrl,
        skipBrowserRedirect: true, 
      },
    });

    if (error) console.error(error);

    if (data?.url) {
      const result = await WebBrowser.openAuthSessionAsync(data.url, redirectUrl);
      
      if (result.type === 'success' && result.url) {
        await createSessionFromUrl(result.url);
      }
    }
  };

  return <Button title="Sign in with Google" onPress={handleLogin} />;
}