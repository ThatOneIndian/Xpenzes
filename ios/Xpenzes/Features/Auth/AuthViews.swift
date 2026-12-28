import AuthenticationServices
import SwiftUI

// MARK: - Sign in / sign up

struct SignInView: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var model = SignInModel()
    @State private var showForgotPassword = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    Spacer(minLength: 48)
                    Image("LogoMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 72, height: 72)
                        .accessibilityHidden(true)
                    ScreenTitle(title: "Xpenzes", subtitle: "split expenses, not friendships")
                        .padding(.bottom, 16)

                    VStack(spacing: 12) {
                        XTextField(placeholder: "Email", text: $model.email, id: "email_field",
                                   keyboard: .emailAddress, contentType: .emailAddress)
                        XTextField(placeholder: "Password", text: $model.password, id: "password_field",
                                   isSecure: true, contentType: model.mode == .signIn ? .password : .newPassword)

                        if let error = model.errorMessage { MessageText(text: error, kind: .error) }
                        if let info = model.infoMessage { MessageText(text: info, kind: .info) }

                        PrimaryButton(
                            title: model.mode == .signIn ? "Sign In" : "Create Account",
                            id: model.mode == .signIn ? "sign_in_button" : "sign_up_button",
                            isLoading: model.isLoading,
                            isEnabled: model.socialLoading == nil
                        ) {
                            Task { await model.submit() }
                        }
                        .padding(.top, 4)

                        LinkButton(
                            title: model.mode == .signIn ? "Don't have an account? Sign Up" : "Already have an account? Sign In",
                            id: "auth_mode_toggle"
                        ) { model.toggleMode() }

                        if model.mode == .signIn {
                            LinkButton(title: "Forgot password?", id: "forgot_password_button") {
                                showForgotPassword = true
                            }
                        }
                    }

                    SocialSignInButtons(model: model)

                    // specs/account.md rule 9.
                    LinkButton(title: "Privacy policy", id: "auth_privacy_policy_link") { openURL(AppConfig.privacyPolicyURL) }
                }
                .padding(.horizontal, 30)
            }
            .scrollDismissesKeyboard(.interactively)
            .screenBackground()
            .screenIdentifier("sign_in_screen")
            .navigationDestination(isPresented: $showForgotPassword) {
                ForgotPasswordView(email: model.email)
            }
        }
        .onAppear(perform: openForgotPasswordIfRequested)
        .onChange(of: session.wantsForgotPassword) { openForgotPasswordIfRequested() }
    }

    private func openForgotPasswordIfRequested() {
        guard session.wantsForgotPassword else { return }
        session.wantsForgotPassword = false
        showForgotPassword = true
    }
}

/// Rule 4: "Continue with Google" and Sign in with Apple, under an "or" divider.
private struct SocialSignInButtons: View {
    let model: SignInModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if SocialAuth.googleSignInConfigured || SocialAuth.appleSignInEnabled {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Rectangle().fill(Theme.Colors.border).frame(height: 1)
                    Text("or").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                    Rectangle().fill(Theme.Colors.border).frame(height: 1)
                }
                .padding(.vertical, 4)

                if SocialAuth.appleSignInEnabled {
                    SignInWithAppleButton(.continue) { request in
                        model.prepareAppleRequest(request)
                    } onCompletion: { result in
                        Task { await model.completeApple(result) }
                    }
                    .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                    .id(colorScheme) // the button keeps its first style otherwise
                    .frame(height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .disabled(model.isBusy)
                    .overlay {
                        if model.socialLoading == .apple { ProgressView().tint(colorScheme == .dark ? .black : .white) }
                    }
                    .accessibilityIdentifier("apple_sign_in_button")
                }

                if SocialAuth.googleSignInConfigured {
                    Button {
                        Task { await model.signInWithGoogle() }
                    } label: {
                        ZStack {
                            HStack(spacing: 10) {
                                Text("G").font(.system(size: 18, weight: .bold))
                                Text("Continue with Google")
                            }
                            .opacity(model.socialLoading == .google ? 0 : 1)
                            if model.socialLoading == .google { ProgressView().tint(Theme.Colors.text) }
                        }
                        .font(Theme.body(Theme.FontSize.bodyLarge, .medium))
                        .foregroundStyle(Theme.Colors.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.Colors.border))
                    }
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("google_sign_in_button")
                }
            }
        }
    }
}

// MARK: - Forgot password

struct ForgotPasswordView: View {
    @Environment(SessionStore.self) private var session
    @State private var model: ForgotPasswordModel

    init(email: String) {
        _model = State(initialValue: ForgotPasswordModel(email: email))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ScreenTitle(title: "Reset password",
                            subtitle: "We'll email you a code to set a new one.")
                    .padding(.vertical, 24)

                XTextField(placeholder: "Email", text: $model.email, id: "reset_email_field",
                           keyboard: .emailAddress, contentType: .emailAddress)

                if let error = model.errorMessage { MessageText(text: error, kind: .error) }

                if let confirmation = model.confirmationText {
                    MessageText(text: confirmation, kind: .info, id: "reset_confirmation")
                    XTextField(placeholder: "Code from the email", text: $model.code, id: "reset_code_field",
                               keyboard: .numberPad, contentType: .oneTimeCode)
                    PrimaryButton(title: "Continue", id: "verify_reset_code_button", isLoading: model.isVerifying) {
                        Task { await model.verify(begin: session.beginCodeRecovery, cancel: session.cancelCodeRecovery) }
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let wait = model.secondsUntilResend(now: context.date)
                        PrimaryButton(
                            title: wait > 0 ? "Resend in \(wait)s" : "Resend",
                            id: "resend_reset_link_button",
                            isLoading: model.isSending,
                            isEnabled: wait == 0
                        ) {
                            Task { await model.send() }
                        }
                    }
                    Text("You can also tap the link in the email on this phone.")
                        .font(Theme.body(Theme.FontSize.caption))
                        .foregroundStyle(Theme.Colors.textMuted)
                } else {
                    PrimaryButton(title: "Send code", id: "send_reset_link_button", isLoading: model.isSending) {
                        Task { await model.send() }
                    }
                }
            }
            .padding(.horizontal, 30)
        }
        .screenBackground()
        .screenIdentifier("forgot_password_screen")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Set new password (opened from the reset link)

struct SetNewPasswordView: View {
    @Environment(SessionStore.self) private var session
    @State private var model = SetNewPasswordModel()

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ScreenTitle(title: "New password", subtitle: "Choose a new password for your account.")
                    .padding(.vertical, 48)
                XTextField(placeholder: "New password", text: $model.password, id: "new_password_field",
                           isSecure: true, contentType: .newPassword)
                XTextField(placeholder: "Confirm new password", text: $model.confirmation, id: "confirm_password_field",
                           isSecure: true, contentType: .newPassword)
                if let error = model.errorMessage { MessageText(text: error, kind: .error) }
                PrimaryButton(title: "Save password", id: "save_password_button", isLoading: model.isSaving) {
                    Task { await model.save() }
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 30)
        }
        .screenBackground()
        .screenIdentifier("set_new_password_screen")
        .onChange(of: model.saved) { _, saved in
            if saved { session.passwordUpdated() }
        }
    }
}

struct ResetLinkInvalidView: View {
    @Environment(SessionStore.self) private var session

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "link.badge.plus")
                .font(.system(size: 40))
                .foregroundStyle(Theme.Colors.warning)
            ScreenTitle(title: "Link expired",
                        subtitle: "This reset link is no longer valid. Request a new one on this device.")
            PrimaryButton(title: "Send a new link", id: "send_new_link_button") {
                session.requestNewResetLink()
            }
        }
        .padding(.horizontal, 30)
        .screenBackground()
        .screenIdentifier("reset_link_invalid_screen")
    }
}

// MARK: - Create account (profile setup)

struct CreateProfileView: View {
    @Environment(SessionStore.self) private var session
    @State private var model: CreateProfileModel

    init(userID: UUID, suggestedName: String = "") {
        _model = State(initialValue: CreateProfileModel(userID: userID, suggestedName: suggestedName))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ScreenTitle(title: "Complete your profile", subtitle: session.email.map { "\($0)" })
                    .padding(.vertical, 48)
                XTextField(placeholder: "Choose a username", text: $model.username, id: "username_field",
                           contentType: .username)
                XTextField(placeholder: "Full name", text: $model.fullName, id: "full_name_field",
                           contentType: .name)
                if let error = model.errorMessage { MessageText(text: error, kind: .error) }
                PrimaryButton(title: "Save profile", id: "create_profile_button", isLoading: model.isSaving) {
                    Task { await model.save() }
                }
                .padding(.top, 4)
                LinkButton(title: "Sign out", id: "sign_out_button") {
                    Task { await session.signOut() }
                }
            }
            .padding(.horizontal, 30)
        }
        .screenBackground()
        .onAppear { model.adoptSuggestedName(session.suggestedName) }
        .onChange(of: session.suggestedName) { _, name in model.adoptSuggestedName(name) }
        .screenIdentifier("create_profile_screen")
        .onChange(of: model.created) { _, created in
            if created { session.profileCreated() }
        }
    }
}

// MARK: - Loading and errors

struct LoadingView: View {
    var body: some View {
        ProgressView()
            .tint(Theme.Colors.accent)
            .screenBackground()
            .accessibilityIdentifier("loading_screen")
    }
}

struct ProfileErrorView: View {
    @Environment(SessionStore.self) private var session
    let message: String

    var body: some View {
        VStack(spacing: 16) {
            MessageText(text: message, kind: .error)
            PrimaryButton(title: "Try again", id: "retry_button") {
                Task { await session.checkProfile() }
            }
            LinkButton(title: "Sign out", id: "sign_out_button") {
                Task { await session.signOut() }
            }
        }
        .padding(.horizontal, 30)
        .screenBackground()
        .screenIdentifier("profile_error_screen")
    }
}
