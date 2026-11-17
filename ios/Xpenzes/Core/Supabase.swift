import Foundation
import Supabase

/// The one shared Supabase client. Sessions are stored in the Keychain (supabase-swift default).
enum Backend {
    static let client = SupabaseClient(
        supabaseURL: AppConfig.supabaseURL,
        supabaseKey: AppConfig.supabasePublishableKey,
        options: SupabaseClientOptions(
            auth: .init(
                redirectToURL: AppConfig.authCallbackURL,
                flowType: .pkce,
                // Emit the stored session immediately on launch (the upcoming default); the
                // client refreshes it in the background if it has expired.
                emitLocalSessionAsInitialSession: true
            )
        )
    )
}
