import SwiftUI

/// Why a group I had open is gone (specs/group-detail.md rule 9, specs/group-chat.md rule 20): it is
/// known to be deleted, or it is that or I'm out of it.
enum GroupGone: Equatable { case deleted, noAccess }

/// What a group's screen or chat shows instead of its content once the group is gone.
struct GroupGoneNotice: View {
    let reason: GroupGone
    /// Accessibility ids: `<idPrefix>_closed` and `<idPrefix>_closed_back`.
    let idPrefix: String
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            (reason == .deleted ? Text("This group was deleted.") : Text("This group was deleted, or you're no longer in it."))
                .font(Theme.body()).foregroundStyle(Theme.Colors.text)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("\(idPrefix)_closed")
            Button("Back to groups", action: onBack)
                .font(Theme.body(Theme.FontSize.body, .medium))
                .accessibilityIdentifier("\(idPrefix)_closed_back")
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
