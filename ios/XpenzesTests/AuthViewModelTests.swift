import Foundation
import Testing
@testable import Xpenzes

/// Records calls and returns scripted results.
final class FakeAuthAPI: AuthAPI, @unchecked Sendable {
    var signInError: Error?
    var signUpResult: Result<Bool, Error> = .success(true)
    var resetError: Error?
    var updateError: Error?
    var takenUsernames: Set<String> = []
    var createError: Error?

    private(set) var resetEmails: [String] = []
    private(set) var createdProfiles: [(UUID, String, String)] = []
    private(set) var updatedPasswords: [String] = []
    var idTokenError: Error?
    private(set) var idTokenSignIns: [(provider: SocialProvider, idToken: String, accessToken: String?, nonce: String?)] = []
    private(set) var savedNames: [String] = []

    func signInWithIdToken(provider: SocialProvider, idToken: String, accessToken: String?, nonce: String?) async throws {
        if let idTokenError { throw idTokenError }
        idTokenSignIns.append((provider, idToken, accessToken, nonce))
    }
    func saveFullName(_ name: String) async throws { savedNames.append(name) }

    func signIn(email: String, password: String) async throws {
        if let signInError { throw signInError }
    }
    func signUp(email: String, password: String) async throws -> Bool { try signUpResult.get() }
    func sendPasswordReset(email: String) async throws {
        resetEmails.append(email)
        if let resetError { throw resetError }
    }
    var verifyError: Error?
    private(set) var verifiedCodes: [(email: String, code: String)] = []
    func verifyRecoveryCode(email: String, code: String) async throws {
        verifiedCodes.append((email, code))
        if let verifyError { throw verifyError }
    }
    func updatePassword(_ password: String) async throws {
        if let updateError { throw updateError }
        updatedPasswords.append(password)
    }
    func isUsernameTaken(_ username: String) async throws -> Bool { takenUsernames.contains(username) }
    func createProfile(userID: UUID, username: String, fullName: String) async throws {
        if let createError { throw createError }
        createdProfiles.append((userID, username, fullName))
    }
}

@MainActor
@Suite("Sign in")
struct SignInModelTests {
    @Test func requiresEmailAndPassword() async {
        let model = SignInModel(api: FakeAuthAPI())
        await model.submit()
        #expect(model.errorMessage == "Please enter both email and password.")
    }

    @Test func showsServerErrorText() async {
        let api = FakeAuthAPI()
        api.signInError = AuthAPIError.server("Invalid login credentials")
        let model = SignInModel(api: api)
        model.email = "a@b.co"; model.password = "x"
        await model.submit()
        #expect(model.errorMessage == "Invalid login credentials")
    }

    @Test func signUpNeedingConfirmationShowsInfoAndSwitchesToSignIn() async {
        let api = FakeAuthAPI()
        api.signUpResult = .success(false)
        let model = SignInModel(api: api)
        model.toggleMode()
        model.email = "a@b.co"; model.password = "secret1"
        await model.submit()
        #expect(model.infoMessage != nil)
        #expect(model.mode == .signIn)
        #expect(model.errorMessage == nil)
    }
}

@MainActor
@Suite("Forgot password")
struct ForgotPasswordModelTests {
    @Test func rejectsInvalidEmailWithoutCallingServer() async {
        let api = FakeAuthAPI()
        let model = ForgotPasswordModel(email: "nope", api: api)
        await model.send()
        #expect(model.errorMessage == "Enter a valid email address.")
        #expect(api.resetEmails.isEmpty)
    }

    @Test func successShowsConfirmationAndStartsCooldown() async {
        let api = FakeAuthAPI()
        let model = ForgotPasswordModel(email: " a@b.co ", api: api)
        let now = Date(timeIntervalSince1970: 0)
        await model.send(now: now)
        #expect(api.resetEmails == ["a@b.co"])
        #expect(model.confirmationText == "If an account exists for a@b.co, we've sent a code.")
        #expect(model.secondsUntilResend(now: now.addingTimeInterval(10)) == 50)
    }

    @Test("an unknown-account style server error still shows the same confirmation")
    func doesNotRevealAccounts() async {
        let api = FakeAuthAPI()
        api.resetError = AuthAPIError.server("User not found")
        let model = ForgotPasswordModel(email: "nobody@b.co", api: api)
        await model.send()
        #expect(model.confirmationText == "If an account exists for nobody@b.co, we've sent a code.")
        #expect(model.errorMessage == nil)
    }

    @Test func rateLimitAndNetworkErrorsAreShown() async {
        for error in [AuthAPIError.rateLimited, .network] {
            let api = FakeAuthAPI()
            api.resetError = error
            let model = ForgotPasswordModel(email: "a@b.co", api: api)
            await model.send()
            #expect(model.errorMessage == error.userMessage)
            #expect(model.confirmationText == nil)
        }
    }

    @Test func resendIsBlockedDuringCooldown() async {
        let api = FakeAuthAPI()
        let model = ForgotPasswordModel(email: "a@b.co", api: api)
        let now = Date(timeIntervalSince1970: 0)
        await model.send(now: now)
        await model.send(now: now.addingTimeInterval(30))
        #expect(api.resetEmails.count == 1)
        await model.send(now: now.addingTimeInterval(61))
        #expect(api.resetEmails.count == 2)
    }

    @Test("code: verified against the email it was sent to, recovery entered first")
    func verifyCodeEntersRecovery() async {
        let api = FakeAuthAPI()
        let model = ForgotPasswordModel(email: "a@b.co", api: api)
        await model.send()
        model.code = " 123 456 "
        var events: [String] = []
        await model.verify(begin: { events.append("begin") }, cancel: { events.append("cancel") })
        #expect(api.verifiedCodes.map(\.email) == ["a@b.co"])
        #expect(api.verifiedCodes.map(\.code) == ["123456"])
        #expect(events == ["begin"])
        #expect(model.errorMessage == nil)
    }

    @Test("code: a rejected code leaves recovery and says so")
    func wrongCodeCancelsRecovery() async {
        let api = FakeAuthAPI()
        api.verifyError = AuthAPIError.server("Token has expired or is invalid")
        let model = ForgotPasswordModel(email: "a@b.co", api: api)
        await model.send()
        model.code = "654321"
        var events: [String] = []
        await model.verify(begin: { events.append("begin") }, cancel: { events.append("cancel") })
        #expect(events == ["begin", "cancel"])
        #expect(model.errorMessage == "That code is wrong or has expired. Check the email or send a new one.")
    }

    @Test("code: malformed code never reaches the server")
    func malformedCodeIsLocal() async {
        let api = FakeAuthAPI()
        let model = ForgotPasswordModel(email: "a@b.co", api: api)
        await model.send()
        model.code = "12ab"
        var began = false
        await model.verify(begin: { began = true }, cancel: {})
        #expect(!began)
        #expect(api.verifiedCodes.isEmpty)
        #expect(model.errorMessage == "Enter the code from the email.")
    }
}

@MainActor
@Suite("Set new password")
struct SetNewPasswordModelTests {
    @Test func mismatchIsRejectedLocally() async {
        let api = FakeAuthAPI()
        let model = SetNewPasswordModel(api: api)
        model.password = "abcdef"; model.confirmation = "abcdeg"
        await model.save()
        #expect(model.errorMessage == "The passwords don't match.")
        #expect(api.updatedPasswords.isEmpty)
        #expect(!model.saved)
    }

    @Test func serverRejectionShowsServerText() async {
        let api = FakeAuthAPI()
        api.updateError = AuthAPIError.server("Password should be at least 6 characters.")
        let model = SetNewPasswordModel(api: api)
        model.password = "abc"; model.confirmation = "abc"
        await model.save()
        #expect(model.errorMessage == "Password should be at least 6 characters.")
    }

    @Test func savesMatchingPassword() async {
        let api = FakeAuthAPI()
        let model = SetNewPasswordModel(api: api)
        model.password = "abcdef1"; model.confirmation = "abcdef1"
        await model.save()
        #expect(model.saved)
        #expect(api.updatedPasswords == ["abcdef1"])
    }
}

@MainActor
@Suite("Create profile")
struct CreateProfileModelTests {
    let userID = UUID()

    @Test func appleNameArrivingLateIsFilledIn() {
        // Apple's one-time name is saved just after sign-in, possibly after this screen appeared.
        let model = CreateProfileModel(userID: userID, suggestedName: "", api: FakeAuthAPI())
        model.adoptSuggestedName("Darshan Patel")
        #expect(model.fullName == "Darshan Patel")
    }

    @Test func lateNameDoesNotOverwriteTypedName() {
        let model = CreateProfileModel(userID: userID, suggestedName: "", api: FakeAuthAPI())
        model.fullName = "D. Patel"
        model.adoptSuggestedName("Darshan Patel")
        #expect(model.fullName == "D. Patel")
        model.fullName = "   "
        model.adoptSuggestedName("")
        #expect(model.fullName == "   ")
    }

    @Test func requiresUsername() async {
        let model = CreateProfileModel(userID: userID, api: FakeAuthAPI())
        model.username = "   "
        await model.save()
        #expect(model.errorMessage == "Please enter a username.")
    }

    @Test func rejectsTakenUsernameCaseInsensitively() async {
        let api = FakeAuthAPI()
        api.takenUsernames = ["darsh"]
        let model = CreateProfileModel(userID: userID, api: api)
        model.username = " Darsh "
        await model.save()
        #expect(model.errorMessage == "This username has already been taken.")
        #expect(api.createdProfiles.isEmpty)
    }

    @Test func raceOnInsertIsReportedAsTaken() async {
        let api = FakeAuthAPI()
        api.createError = AuthAPIError.usernameTaken
        let model = CreateProfileModel(userID: userID, api: api)
        model.username = "darsh"
        await model.save()
        #expect(model.errorMessage == "This username has already been taken.")
    }

    @Test func fullNameDefaultsToUsername() async {
        let api = FakeAuthAPI()
        let model = CreateProfileModel(userID: userID, api: api)
        model.username = "Darsh"
        await model.save()
        #expect(model.created)
        #expect(api.createdProfiles.first?.1 == "darsh")
        #expect(api.createdProfiles.first?.2 == "darsh")
    }
}
