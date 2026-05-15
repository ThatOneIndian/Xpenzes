import { Button } from "react-native";
import { supabase } from "../utils/supabase";
import * as WebBrowser from "expo-web-browser";
import { makeRedirectUri } from "expo-auth-session";
import { createSessionFromUrl } from "../utils/supabase";

WebBrowser.maybeCompleteAuthSession();

export default function GoogleSignIn() {
  
  const handleLogin = async () => {
    console.log("--- STARTING LOGIN FLOW ---");
    
    // CHECKPOINT 1: Are the keys loaded?
    console.log("1. Supabase URL loaded:", process.env.EXPO_PUBLIC_SUPABASE_URL ? "YES" : "NO");

    const redirectUrl = makeRedirectUri({
      scheme: 'hoshizora-xpenzes',
      path: 'auth/callback',
    });
    console.log("2. App expects redirect to:", redirectUrl); 

    try {
      // CHECKPOINT 2: Can we reach the database?
      console.log("3. Contacting Supabase servers...");
      const { data, error } = await supabase.auth.signInWithOAuth({
        provider: "google",
        options: {
          redirectTo: redirectUrl,
          skipBrowserRedirect: true, 
        },
      });

      if (error) {
        console.error("❌ 4. SUPABASE API ERROR:", error.message);
        return;
      }

      console.log("✅ 4. Supabase responded! Opening browser...");

      if (data?.url) {
        const result = await WebBrowser.openAuthSessionAsync(data.url, redirectUrl);
        
        // CHECKPOINT 3: What did the browser send back?
        console.log("5. Browser returned result:", result.type);
        if (result.type === 'success') {
          console.log("6. Returned URL:", result.url);
        }
        
        if (result.type === 'success' && result.url) {
          await createSessionFromUrl(result.url);
        }
      }
    } catch (err) {
      console.error("🚨 CRITICAL NETWORK ERROR:", err);
    }
  };

  return <Button title="Sign in with Google" onPress={handleLogin} />;
}