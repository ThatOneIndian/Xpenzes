import SwiftUI

/// Settings › Language (specs/localization.md rules 1–3). Each language is listed in its own
/// language; picking one re-renders the app in it straight away.
struct LanguagePickerView: View {
    @Environment(LanguageStore.self) private var language

    var body: some View {
        List {
            ForEach([AppLanguage.system] + AppLanguage.shipped) { option in
                Button {
                    language.select(option)
                } label: {
                    HStack {
                        if let name = option.nativeName {
                            Text(verbatim: name)
                        } else {
                            Text("System default")
                        }
                        Spacer()
                        if option == language.choice {
                            Image(systemName: "checkmark").foregroundStyle(Theme.Colors.accent)
                        }
                    }
                    .foregroundStyle(Theme.Colors.text)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier(option.accessibilityID)
                .accessibilityAddTraits(option == language.choice ? .isSelected : [])
            }
        }
        .font(Theme.body())
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("Language")
        .screenIdentifier("language_screen")
    }
}
