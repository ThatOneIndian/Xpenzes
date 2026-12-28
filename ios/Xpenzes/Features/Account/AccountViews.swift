import SwiftUI
import Supabase

/// specs/account.md
enum AccountLogic {
    static let minPasswordLength = 8

    /// Rule 3, in order (the last check, re-authenticating, happens on the server).
    static func passwordProblem(current: String, new: String, confirmation: String) -> (title: String, message: String)? {
        if current.isEmpty { return (String(localized: "Missing Password", bundle: .ui), String(localized: "Enter your current password.", bundle: .ui)) }
        if new.count < minPasswordLength {
            return (String(localized: "Too Short", bundle: .ui), String(localized: "Your new password needs at least \(minPasswordLength) characters.", bundle: .ui))
        }
        if new != confirmation { return (String(localized: "Passwords Don't Match", bundle: .ui), String(localized: "The new password and confirmation must be the same.", bundle: .ui)) }
        if new == current { return (String(localized: "Same Password", bundle: .ui), String(localized: "Choose a password that's different from your current one.", bundle: .ui)) }
        return nil
    }

    enum DeleteOutcome: Equatable { case deleted, wrongConfirmation, tooManyAttempts, unknown(String) }

    static func deleteOutcome(_ result: String) -> DeleteOutcome {
        switch result {
        case "deleted": .deleted
        case "wrong_confirmation": .wrongConfirmation
        case "too_many_attempts": .tooManyAttempts
        default: .unknown(result)
        }
    }
}

enum AccountAPI {
    struct Profile: Decodable, Equatable { let full_name: String?; let username: String? }

    static func profile(userID: UUID) async throws -> Profile {
        try await Backend.client.from("profiles").select("full_name, username").eq("id", value: userID).single().execute().value
    }

    /// True if another user already has this username.
    static func usernameTaken(_ username: String, by userID: UUID) async throws -> Bool {
        struct Row: Decodable { let id: UUID }
        let rows: [Row] = try await Backend.client.from("profiles").select("id")
            .eq("username", value: username).neq("id", value: userID).limit(1).execute().value
        return !rows.isEmpty
    }

    static func saveProfile(userID: UUID, fullName: String, username: String, email: String, currentEmail: String?) async throws {
        struct Update: Encodable { let full_name: String; let username: String }
        try await Backend.client.from("profiles").update(Update(full_name: fullName, username: username))
            .eq("id", value: userID).execute()
        let changedEmail = email.lowercased() != (currentEmail ?? "").lowercased() ? email : nil
        _ = try await Backend.client.auth.update(user: UserAttributes(email: changedEmail, data: ["full_name": .string(fullName)]))
        _ = try? await Backend.client.auth.refreshSession()
    }

    static func changePassword(email: String, current: String, new: String) async throws -> Bool {
        do { _ = try await Backend.client.auth.signIn(email: email, password: current) } catch { return false }
        _ = try await Backend.client.auth.update(user: UserAttributes(password: new))
        return true
    }

    static func deleteAccount(confirmation: String) async throws -> String {
        try await Backend.client.rpc("delete_my_account", params: ["p_confirmation": confirmation]).execute().value
    }
}

struct SettingsView: View {
    @Environment(SessionStore.self) private var session
    @Environment(PrefsStore.self) private var prefs
    @Environment(LanguageStore.self) private var language
    @Environment(AppearanceStore.self) private var appearance
    @State private var profile: AccountAPI.Profile?
    @State private var error: String?
    @State private var methodsModel = SignInMethodsModel()
    @State private var confirmDisconnect: SignInMethods.Method?

    /// Rule 7: from the signed-in user's identities.
    private var methods: [SignInMethods.Method] {
        SignInMethods.rows(identities: (session.user?.identities ?? []).map(\.provider),
                           googleAvailable: SocialAuth.googleSignInConfigured,
                           appleAvailable: SocialAuth.appleSignInEnabled)
    }

    var body: some View {
        NavigationStack {
            List {
                Section(header: Text("Account").foregroundStyle(Theme.Colors.textMuted)) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile?.full_name ?? " ").font(Theme.body(Theme.FontSize.title, .semibold)).foregroundStyle(Theme.Colors.text)
                        if let u = profile?.username { Text("@\(u)").foregroundStyle(Theme.Colors.textMuted) }
                        if let e = session.email { Text(e).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted) }
                    }
                    NavigationLink("Edit profile") { ProfileView() }.accessibilityIdentifier("profile_button")
                    NavigationLink("How to pay me") { PayMethodsScreen() }.accessibilityIdentifier("pay_methods_button")
                    NavigationLink("Blocked people") { BlockedPeopleView() }.accessibilityIdentifier("blocked_people_button")
                }
                Section(header: Text("Preferences").foregroundStyle(Theme.Colors.textMuted)) {
                    Picker("Home currency", selection: Binding(
                        get: { prefs.homeCurrency },
                        set: { new in Task { await setCurrency(new) } })) {
                        ForEach(Currency.allCases) { Text("\($0.symbol) \($0.code)").tag($0) }
                    }
                    .accessibilityIdentifier("home_currency_picker")
                    NavigationLink { LanguagePickerView() } label: {
                        LabeledContent("Language") {
                            Text(verbatim: language.choice.nativeName ?? String(localized: "System default", bundle: .ui))
                                .foregroundStyle(Theme.Colors.textMuted)
                        }
                    }
                    .accessibilityIdentifier("language_picker")
                    // specs/appearance.md rule 1.
                    Picker("Appearance", selection: Binding(get: { appearance.choice }, set: { appearance.select($0) })) {
                        ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("appearance_picker")
                }
                Section {
                    ForEach(methods) { method in
                        HStack {
                            Text(method.title).foregroundStyle(Theme.Colors.text)
                            Spacer()
                            if methodsModel.busy == method.id {
                                ProgressView()
                            } else {
                                Text(method.connected ? "Connected" : "Not set")
                                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                                if method.canConnect {
                                    Button("Connect") { Task { await methodsModel.connect(method) } }
                                        .buttonStyle(.borderless)
                                        .accessibilityIdentifier("link_\(method.id)_button")
                                } else if method.canDisconnect {
                                    Button(role: .destructive) { confirmDisconnect = method } label: { Text("Disconnect").foregroundStyle(Theme.Colors.danger) }
                                        .buttonStyle(.borderless)
                                        .accessibilityIdentifier("unlink_\(method.id)_button")
                                }
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("sign_in_method_\(method.id)")
                    }
                } header: {
                    Text("Sign-in methods").foregroundStyle(Theme.Colors.textMuted)
                } footer: {
                    if methods.first(where: { $0.id == "email" })?.connected == false {
                        Text("To add a password, sign out and use \u{201C}Forgot password?\u{201D}.").foregroundStyle(Theme.Colors.textMuted)
                    }
                }
                Section(header: Text("Security").foregroundStyle(Theme.Colors.textMuted)) {
                    if session.hasPasswordLogin {
                        NavigationLink("Change password") { ChangePasswordView() }.accessibilityIdentifier("change_password_button")
                    }
                    NavigationLink { DeleteAccountView() } label: { Text("Delete account").foregroundStyle(Theme.Colors.danger) }
                        .accessibilityIdentifier("delete_account_button")
                }
                // Rule 9.
                Section(header: Text("Legal").foregroundStyle(Theme.Colors.textMuted)) {
                    Link(destination: AppConfig.privacyPolicyURL) { Text("Privacy policy").foregroundStyle(Theme.Colors.text) }
                        .accessibilityIdentifier("privacy_policy_button")
                    // specs/chat-safety.md, Terms.
                    Link(destination: AppConfig.termsURL) { Text("Terms of use").foregroundStyle(Theme.Colors.text) }
                        .accessibilityIdentifier("terms_of_use_button")
                }
                Section {
                    Button(role: .destructive) { Task { await session.signOut() } } label: { Text("Sign out").foregroundStyle(Theme.Colors.danger) }
                        .accessibilityIdentifier("sign_out_button")
                }
            }
            .font(Theme.body())
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationTitle("Settings")
            .alert("Error", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
            .alert("Couldn't update sign-in methods", isPresented: .constant(methodsModel.error != nil)) {
                Button("OK") { methodsModel.error = nil }
            } message: { Text(methodsModel.error ?? "") }
            .alert("Disconnect \(confirmDisconnect?.title ?? "")?", isPresented: .constant(confirmDisconnect != nil)) {
                Button("Disconnect", role: .destructive) {
                    if let method = confirmDisconnect { Task { await methodsModel.disconnect(method) } }
                    confirmDisconnect = nil
                }
                Button("Cancel", role: .cancel) { confirmDisconnect = nil }
            } message: {
                Text("You won't be able to sign in with \(confirmDisconnect?.title ?? "it") any more.")
            }
        }
        .task { await load() }
        .screenIdentifier("settings_screen")
    }

    private func load() async {
        guard let id = session.userID else { return }
        profile = try? await AccountAPI.profile(userID: id)
    }

    /// Rule 1: optimistic, rolled back by PrefsStore on failure.
    private func setCurrency(_ currency: Currency) async {
        guard let id = session.userID else { return }
        do { try await prefs.setHomeCurrency(currency, userID: id) }
        catch { self.error = String(localized: "Could not save your home currency. Please try again.", bundle: .ui) }
    }
}

struct ProfileView: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var fullName = ""
    @State private var username = ""
    @State private var email = ""
    @State private var saving = false
    @State private var alert: (title: String, message: String, done: Bool)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                label("Full name"); XTextField(placeholder: "Your name", text: $fullName, id: "profile_name_field").textInputAutocapitalization(.words)
                label("Username"); XTextField(placeholder: "username", text: $username, id: "profile_username_field")
                label("Email"); XTextField(placeholder: "you@example.com", text: $email, id: "profile_email_field", keyboard: .emailAddress)
                PrimaryButton(title: "Save", id: "profile_save_button", isLoading: saving) { Task { await save() } }.padding(.top, 8)
            }
            .padding(20)
        }
        .screenBackground()
        .navigationTitle("Profile")
        .task {
            guard let id = session.userID, let p = try? await AccountAPI.profile(userID: id) else { return }
            fullName = p.full_name ?? ""; username = p.username ?? ""; email = session.email ?? ""
        }
        .alert(alert?.title ?? "", isPresented: .constant(alert != nil)) {
            Button("OK") { let done = alert?.done ?? false; alert = nil; if done { dismiss() } }
        } message: { Text(alert?.message ?? "") }
    }

    private func label(_ text: LocalizedStringKey) -> some View {
        Text(text).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
    }

    /// Rule 2: all three required; username unique.
    private func save() async {
        let name = fullName.trimmingCharacters(in: .whitespaces)
        let user = AuthValidation.normalizedUsername(username)
        let mail = email.trimmingCharacters(in: .whitespaces).lowercased()
        guard !name.isEmpty, !user.isEmpty, !mail.isEmpty else {
            alert = (String(localized: "Missing Fields", bundle: .ui), String(localized: "Name, username and email are required.", bundle: .ui), false); return
        }
        guard let id = session.userID else { return }
        saving = true
        defer { saving = false }
        do {
            if try await AccountAPI.usernameTaken(user, by: id) {
                alert = (String(localized: "Username Taken", bundle: .ui), String(localized: "This username is already taken by another user.", bundle: .ui), false); return
            }
            try await AccountAPI.saveProfile(userID: id, fullName: name, username: user, email: mail, currentEmail: session.email)
            alert = (String(localized: "Saved", bundle: .ui), mail != (session.email ?? String(localized: "", bundle: .ui)).lowercased()
                     ? String(localized: "Check your new email address to confirm the change.", bundle: .ui) : String(localized: "Account details updated.", bundle: .ui), true)
        } catch {
            let e = AuthAPIError.from(error)
            alert = (e == .usernameTaken ? String(localized: "Username Taken", bundle: .ui) : String(localized: "Update Error", bundle: .ui), e.userMessage, false)
        }
    }
}

struct ChangePasswordView: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var saving = false
    @State private var alert: (title: String, message: String, done: Bool)?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                XTextField(placeholder: "Current password", text: $current, id: "current_password_field", isSecure: true, contentType: .password)
                XTextField(placeholder: "New password (at least \(AccountLogic.minPasswordLength) characters)", text: $new,
                           id: "new_password_field", isSecure: true, contentType: .newPassword)
                XTextField(placeholder: "Confirm new password", text: $confirmation, id: "confirm_password_field", isSecure: true, contentType: .newPassword)
                PrimaryButton(title: "Change password", id: "change_password_submit", isLoading: saving) { Task { await submit() } }.padding(.top, 8)
            }
            .padding(20)
        }
        .screenBackground()
        .navigationTitle("Change password")
        .alert(alert?.title ?? "", isPresented: .constant(alert != nil)) {
            Button("OK") { let done = alert?.done ?? false; alert = nil; if done { dismiss() } }
        } message: { Text(alert?.message ?? "") }
    }

    private func submit() async {
        if let problem = AccountLogic.passwordProblem(current: current, new: new, confirmation: confirmation) {
            alert = (problem.title, problem.message, false); return
        }
        guard let email = session.email else { return }
        saving = true
        defer { saving = false }
        do {
            guard try await AccountAPI.changePassword(email: email, current: current, new: new) else {
                alert = (String(localized: "Incorrect Password", bundle: .ui), String(localized: "Your current password is incorrect.", bundle: .ui), false); return
            }
            alert = (String(localized: "Password Changed", bundle: .ui), String(localized: "Your password has been updated.", bundle: .ui), true)
        } catch {
            alert = (String(localized: "Couldn't Change Password", bundle: .ui), AuthAPIError.from(error).userMessage, false)
        }
    }
}

struct DeleteAccountView: View {
    @Environment(SessionStore.self) private var session
    @State private var confirmation = ""
    @State private var deleting = false
    @State private var askFinal = false
    @State private var alert: (title: String, message: String)?

    var body: some View {
        let hasPassword = session.hasPasswordLogin
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("This can't be undone").font(Theme.display(28, .semibold)).foregroundStyle(Theme.Colors.text)
                Text("Your profile is anonymized and stays in your groups as \"Deleted user\" so their balances stay complete. Your friendships end, groups with nobody else left are deleted, and groups you own pass to their longest-standing member.")
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                Text(hasPassword ? String(localized: "Enter your password to confirm", bundle: .ui)
                     : String(localized: "Type \(session.email ?? String(localized: "your email", bundle: .ui)) to confirm", bundle: .ui))
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                XTextField(placeholder: hasPassword ? "Password" : session.email.map { "\($0)" } ?? "Email", text: $confirmation,
                           id: "delete_confirmation_field", isSecure: hasPassword)
                Button(role: .destructive) {
                    if confirmation.isEmpty {
                        alert = (String(localized: "Confirmation Needed", bundle: .ui), hasPassword ? String(localized: "Enter your password to continue.", bundle: .ui) : String(localized: "Type your email to continue.", bundle: .ui))
                    } else { askFinal = true }
                } label: {
                    Text(deleting ? "Deleting…" : "Delete my account").frame(maxWidth: .infinity).frame(height: 52)
                        .background(Theme.Colors.danger, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                        .foregroundStyle(.white).font(Theme.body(Theme.FontSize.bodyLarge, .semibold))
                }
                .disabled(deleting)
                .accessibilityIdentifier("delete_account_submit")
            }
            .padding(20)
        }
        .screenBackground()
        .navigationTitle("Delete account")
        .confirmationDialog("Delete your account?", isPresented: $askFinal, titleVisibility: .visible) {
            Button("Delete account", role: .destructive) { Task { await delete(hasPassword: hasPassword) } }
        } message: { Text("This is permanent.") }
        .alert(alert?.title ?? "", isPresented: .constant(alert != nil)) { Button("OK") { alert = nil } } message: { Text(alert?.message ?? "") }
    }

    /// Rule 5.
    private func delete(hasPassword: Bool) async {
        deleting = true
        defer { deleting = false }
        do {
            switch AccountLogic.deleteOutcome(try await AccountAPI.deleteAccount(confirmation: confirmation)) {
            case .deleted:
                session.notice = (String(localized: "Account Deleted", bundle: .ui), String(localized: "Your account has been deleted. Sorry to see you go!", bundle: .ui))
                await session.signOutLocally()
            case .wrongConfirmation:
                alert = hasPassword ? (String(localized: "Incorrect Password", bundle: .ui), String(localized: "That password is incorrect.", bundle: .ui))
                                    : (String(localized: "Email Doesn't Match", bundle: .ui), String(localized: "Type the email address on your account exactly.", bundle: .ui))
            case .tooManyAttempts:
                alert = (String(localized: "Too Many Attempts", bundle: .ui), String(localized: "Please wait 15 minutes and try again.", bundle: .ui))
            case .unknown:
                alert = (String(localized: "Couldn't Delete Account", bundle: .ui), String(localized: "Something went wrong. Please try again.", bundle: .ui))
            }
        } catch {
            alert = (String(localized: "Couldn't Delete Account", bundle: .ui), AuthAPIError.from(error).userMessage)
        }
    }
}
