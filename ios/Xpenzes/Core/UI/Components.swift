import SwiftUI

/// Shared building blocks styled from the design tokens. Feature screens compose these.

struct ScreenBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.Colors.background.ignoresSafeArea())
    }
}

extension View {
    func screenBackground() -> some View { modifier(ScreenBackground()) }

    /// Identifies a whole screen without overwriting its children's identifiers. A bare
    /// `.accessibilityIdentifier` on a container is copied onto every child element.
    func screenIdentifier(_ id: String) -> some View {
        accessibilityElement(children: .contain).accessibilityIdentifier(id)
    }

    /// A "Done" button above the keyboard. The decimal and number pads have no return key, so
    /// without it the keyboard can't be closed and covers the buttons below the field.
    func keyboardDoneButton() -> some View { keyboardBar { EmptyView() } }

    /// "Done" with the screen's own keys before it. Turn it off while a sheet over the screen has the keyboard.
    func keyboardBar(enabled: Bool = true, @ViewBuilder keys: () -> some View) -> some View {
        modifier(KeyboardBar(enabled: enabled, keys: keys()))
    }
}

/// A bar above the keyboard. An inset, never a `.keyboard` toolbar: after one of those closed with the keyboard,
/// the next screen or sheet got the wrong keyboard height, and the chat's message box ended up behind the keyboard.
private struct KeyboardBar<Keys: View>: ViewModifier {
    let enabled: Bool
    let keys: Keys
    @State private var keyboardShown = false

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if keyboardShown && enabled {
                    HStack(spacing: 8) {
                        keys
                        Spacer()
                        Button("Done") {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                        .font(Theme.body(Theme.FontSize.body, .semibold))
                        .frame(minWidth: 44, minHeight: 44)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .background(Theme.Colors.surface)
                    // Clear space, part of the inset: the system scrolls only a field's text line above it, so
                    // without this the bar cuts off the bottom of the field's box.
                    .padding(.top, 16)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardShown = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardShown = false }
    }
}

struct XTextField: View {
    let placeholder: LocalizedStringKey
    @Binding var text: String
    let id: String
    var isSecure = false
    var keyboard: UIKeyboardType = .default
    var contentType: UITextContentType?

    var body: some View {
        Group {
            if isSecure {
                SecureField("", text: $text, prompt: prompt)
            } else {
                TextField("", text: $text, prompt: prompt)
                    .keyboardType(keyboard)
            }
        }
        .textContentType(contentType)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .font(Theme.body(Theme.FontSize.bodyLarge))
        .foregroundStyle(Theme.Colors.text)
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.Colors.border, lineWidth: 1))
        .accessibilityIdentifier(id)
    }

    private var prompt: Text {
        Text(placeholder).foregroundStyle(Theme.Colors.text.opacity(0.38))
    }
}

struct PrimaryButton: View {
    let title: LocalizedStringKey
    let id: String
    var isLoading = false
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(isLoading ? 0 : 1)
                if isLoading { ProgressView().tint(Theme.Colors.background) }
            }
            .font(Theme.body(Theme.FontSize.bodyLarge, .semibold))
            .foregroundStyle(Theme.Colors.background)
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(Theme.Colors.accent.opacity(isEnabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        }
        .disabled(isLoading || !isEnabled)
        .accessibilityIdentifier(id)
    }
}

struct LinkButton: View {
    let title: LocalizedStringKey
    let id: String
    let action: () -> Void

    var body: some View {
        Button(title, action: action)
            .font(Theme.body(Theme.FontSize.body))
            .foregroundStyle(Theme.Colors.accent)
            .accessibilityIdentifier(id)
    }
}

struct MessageText: View {
    enum Kind { case error, info }
    let text: String
    let kind: Kind
    var id: String?

    var body: some View {
        Text(text)
            .font(Theme.body(Theme.FontSize.small))
            .foregroundStyle(kind == .error ? Theme.Colors.danger : Theme.Colors.textMuted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier(id ?? (kind == .error ? "error_message" : "info_message"))
    }
}

struct ScreenTitle: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(Theme.display(40, .semibold))
                .foregroundStyle(Theme.Colors.text)
                .multilineTextAlignment(.center)
            if let subtitle {
                Text(subtitle)
                    .font(Theme.bodyOblique(Theme.FontSize.bodyLarge, .light))
                    .foregroundStyle(Theme.Colors.textMuted)
                    .multilineTextAlignment(.center)
            }
        }
    }
}
