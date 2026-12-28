import SwiftUI

/// The small top bar spinner while fresh data loads behind the saved data (specs/saved-data.md).
struct SavedDataSpinner: ToolbarContent {
    let saved: SavedState?

    var body: some ToolbarContent {
        if let saved, !saved.failed {
            ToolbarItem(placement: .topBarTrailing) {
                ProgressView().controlSize(.small).tint(Theme.Colors.textMuted)
                    .accessibilityLabel("Updating")
                    .accessibilityIdentifier("saved_data_updating")
            }
            .withoutGlassBackground()
        }
    }
}

/// "Couldn't update. Last updated 3:45 PM."
struct SavedDataNotice: View {
    let saved: SavedState?

    var body: some View {
        if let saved, saved.failed {
            let time = BalanceUpdatedText.format(saved.savedAt, now: .now, locale: L10n.locale)
            Text("Couldn't update. Last updated \(time).")
                .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("saved_data_notice")
        }
    }
}
