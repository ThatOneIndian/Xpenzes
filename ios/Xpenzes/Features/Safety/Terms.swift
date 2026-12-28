import SwiftUI

enum TermsState: Equatable { case checking, needed, accepted }

/// Whether an account accepted the current terms (specs/chat-safety.md rules 16-19).
@MainActor
struct TermsGate {
    /// Raise it when the terms change so much that everyone has to agree again (rule 19).
    static let version = 1

    var service: SafetyService = .live
    var defaults: UserDefaults = .standard
    var timeout: Duration = .seconds(5)

    private func key(_ userID: UUID) -> String { "terms.accepted.\(userID.uuidString.lowercased())" }

    /// Accepted on this device before.
    func isKnown(_ userID: UUID) -> Bool { defaults.integer(forKey: key(userID)) >= Self.version }

    func check(_ userID: UUID) async -> TermsState {
        if isKnown(userID) { return .accepted }
        // The first answer wins: the server's, or the timeout, which lets them in (asked again next start).
        // Not a task group, which would also wait for a request that is slow to cancel.
        let (answers, continuation) = AsyncStream.makeStream(of: TermsState.self)
        let ask = Task {
            continuation.yield(await self.ask(userID))
            continuation.finish()
        }
        let timer = Task { [timeout] in
            try? await Task.sleep(for: timeout)
            continuation.yield(.accepted)
            continuation.finish()
        }
        defer {
            ask.cancel()
            timer.cancel()
        }
        for await answer in answers { return answer }
        return .accepted
    }

    private func ask(_ userID: UUID) async -> TermsState {
        do {
            guard let accepted = try await service.acceptedTerms(userID), accepted >= Self.version else { return .needed }
            defaults.set(Self.version, forKey: key(userID))
            return .accepted
        } catch {
            return .accepted // couldn't ask: nobody is locked out offline
        }
    }

    func accept(_ userID: UUID) async throws {
        try await service.acceptTerms(Self.version)
        defaults.set(Self.version, forKey: key(userID))
    }
}

/// Shown between sign-in and the tabs until the terms are accepted.
struct TermsView: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var saving = false
    @State private var failed = false

    private let rules: [LocalizedStringKey] = [
        "Be respectful. No harassment, threats, hate speech or sexual content.",
        "Only post text and photos you have the right to share.",
        "You can report content and block people at any time.",
        "We remove content that breaks the rules and can suspend accounts.",
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenTitle(title: "Before you continue").frame(maxWidth: .infinity)
                Text("Xpenzes is for sharing costs with people you know. To use it, you agree to the Terms of use. The main rules:")
                ForEach(rules.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: "•").foregroundStyle(Theme.Colors.accent)
                        Text(rules[index])
                    }
                }
                VStack(spacing: 16) {
                    LinkButton(title: "Terms of use", id: "terms_link") { openURL(AppConfig.termsURL) }
                    LinkButton(title: "Privacy policy", id: "terms_privacy_link") { openURL(AppConfig.privacyPolicyURL) }
                    if failed {
                        MessageText(text: String(localized: "Couldn't save your choice. Check your connection and try again.", bundle: .ui),
                                    kind: .error, id: "terms_error")
                    }
                    PrimaryButton(title: "Agree and continue", id: "terms_agree_button", isLoading: saving) { Task { await agree() } }
                    LinkButton(title: "Sign out", id: "terms_sign_out_button") { Task { await session.signOut() } }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
            }
            .font(Theme.body())
            .foregroundStyle(Theme.Colors.text)
            .padding(24)
        }
        .screenBackground()
        .screenIdentifier("terms_screen")
    }

    private func agree() async {
        saving = true
        defer { saving = false }
        failed = !(await session.acceptTerms())
    }
}
