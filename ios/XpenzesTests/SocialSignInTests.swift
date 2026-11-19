import AuthenticationServices
import Foundation
import Testing
@testable import Xpenzes

@MainActor
final class FakeGoogleFlow: GoogleSignInFlow {
    var result: Result<GoogleTokens?, Error> = .success(GoogleTokens(idToken: "google-id", accessToken: "google-access"))
    private(set) var hashedNonces: [String] = []

    func signIn(hashedNonce: String) async throws -> GoogleTokens? {
        hashedNonces.append(hashedNonce)
        return try result.get()
    }
}

@Suite("Social sign-in helpers")
struct SocialAuthTests {
    @Test func sha256MatchesKnownVector() {
        #expect(SocialAuth.sha256("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func noncesAreRandomAndUrlSafe() {
        let a = SocialAuth.makeNonce(), b = SocialAuth.makeNonce()
        #expect(a.count == 32)
        #expect(a != b)
        #expect(a.allSatisfy { $0.isLetter || $0.isNumber || "-._".contains($0) })
    }

    @Test func appleNameFormatting() {
        var name = PersonNameComponents()
        #expect(SocialAuth.fullName(from: nil) == nil)
        #expect(SocialAuth.fullName(from: name) == nil)
        name.givenName = "Aiko"
        name.familyName = "Tanaka"
        #expect(SocialAuth.fullName(from: name)?.contains("Aiko") == true)
        #expect(SocialAuth.fullName(from: name)?.contains("Tanaka") == true)
    }

    @Test func profileNamePrefersFullName() {
        #expect(SocialAuth.profileName(fromMetadata: ["name": "N", "full_name": " Full "]) == "Full")
        #expect(SocialAuth.profileName(fromMetadata: ["name": "N"]) == "N")
        #expect(SocialAuth.profileName(fromMetadata: ["full_name": "  "]) == "")
        #expect(SocialAuth.profileName(fromMetadata: [:]) == "")
    }

    @Test func googleIsConfiguredInTheBuild() {
        #expect(SocialAuth.googleSignInConfigured)
    }
}

@MainActor
@Suite("Sign in with Google / Apple")
struct SocialSignInModelTests {
    @Test func googlePassesHashedNonceToGoogleAndRawToSupabase() async throws {
        let api = FakeAuthAPI(), google = FakeGoogleFlow()
        let model = SignInModel(api: api, google: google)
        await model.signInWithGoogle()
        let call = try #require(api.idTokenSignIns.first)
        #expect(call.provider == .google)
        #expect(call.idToken == "google-id")
        #expect(call.accessToken == "google-access")
        #expect(google.hashedNonces == [SocialAuth.sha256(try #require(call.nonce))])
        #expect(model.errorMessage == nil)
        #expect(model.socialLoading == nil)
    }

    @Test func googleCancelShowsNothing() async {
        let api = FakeAuthAPI(), google = FakeGoogleFlow()
        google.result = .success(nil)
        let model = SignInModel(api: api, google: google)
        await model.signInWithGoogle()
        #expect(api.idTokenSignIns.isEmpty)
        #expect(model.errorMessage == nil)
    }

    @Test func googleSdkErrorShowsGenericMessage() async {
        struct SDKError: Error {}
        let google = FakeGoogleFlow()
        google.result = .failure(SDKError())
        let model = SignInModel(api: FakeAuthAPI(), google: google)
        await model.signInWithGoogle()
        #expect(model.errorMessage == "Google sign-in failed. Please try again.")
    }

    @Test func supabaseRejectionShowsServerText() async {
        let api = FakeAuthAPI()
        api.idTokenError = AuthAPIError.server("Provider is not enabled")
        let model = SignInModel(api: api, google: FakeGoogleFlow())
        await model.signInWithGoogle()
        #expect(model.errorMessage == "Provider is not enabled")
    }

    @Test func appleSendsHashedNonceAndSavesFirstTimeName() async throws {
        let api = FakeAuthAPI()
        let model = SignInModel(api: api, google: FakeGoogleFlow())
        let request = ASAuthorizationAppleIDProvider().createRequest()
        model.prepareAppleRequest(request)
        #expect(request.requestedScopes == [.fullName, .email])
        var name = PersonNameComponents()
        name.givenName = "Aiko"
        await model.finishApple(identityToken: Data("apple-id".utf8), fullName: name)
        let call = try #require(api.idTokenSignIns.first)
        #expect(call.provider == .apple)
        #expect(call.idToken == "apple-id")
        #expect(call.accessToken == nil)
        #expect(request.nonce == SocialAuth.sha256(try #require(call.nonce)))
        #expect(api.savedNames == ["Aiko"])
    }

    @Test func appleWithoutTokenShowsError() async {
        let api = FakeAuthAPI()
        let model = SignInModel(api: api, google: FakeGoogleFlow())
        model.prepareAppleRequest(ASAuthorizationAppleIDProvider().createRequest())
        await model.finishApple(identityToken: nil, fullName: nil)
        #expect(api.idTokenSignIns.isEmpty)
        #expect(model.errorMessage == "Apple sign-in failed. Please try again.")
    }

    @Test func createProfilePrefillsSuggestedName() {
        let model = CreateProfileModel(userID: UUID(), suggestedName: "Aiko Tanaka", api: FakeAuthAPI())
        #expect(model.fullName == "Aiko Tanaka")
    }
}
