import Foundation

/// Where a tapped push opens (specs/notifications.md P5, P13).
enum PushRoute: Equatable, Sendable {
    case notifications
    case chat(groupID: UUID)
    /// A comment push, before its notification row has been read (P13). `resolved(lookup:)` turns
    /// it into `.expense` or `.notifications`.
    case comment(notificationID: Int, groupID: UUID)
    /// The group's detail screen with this expense's sheet open (P13).
    case expense(groupID: UUID, expenseID: Int)

    /// `data.type == "chat_message"` (or `"chat_mention"`, specs/reactions-mentions.md M8) with a
    /// valid `group_id` opens that chat; `comment` with a
    /// numeric `notification_id` and a valid `group_id` opens the expense (after a lookup);
    /// anything else (including a malformed chat or comment push) opens the Notifications tab.
    /// APNs puts the custom keys at the top level of userInfo, next to `aps`.
    static func from(userInfo: [AnyHashable: Any]) -> PushRoute {
        let type = userInfo["type"] as? String
        guard let raw = userInfo["group_id"] as? String, let groupID = UUID(uuidString: raw) else {
            return .notifications
        }
        switch type {
        case "chat_message", "chat_mention":
            return .chat(groupID: groupID)
        case "comment":
            guard let text = userInfo["notification_id"] as? String,
                  text.wholeMatch(of: /[0-9]{1,18}/) != nil, let id = Int(text) else { return .notifications }
            return .comment(notificationID: id, groupID: groupID)
        default:
            return .notifications
        }
    }

    /// P13: a comment push becomes the expense its notification row points at; no row, no usable
    /// target, or a failed read means the Notifications tab. Other routes are returned unchanged.
    @MainActor func resolved(lookup: (Int) async throws -> CommentTarget?) async -> PushRoute {
        guard case .comment(let notificationID, _) = self else { return self }
        guard let target = try? await lookup(notificationID) else { return .notifications }
        return .expense(groupID: target.groupID, expenseID: target.expenseID)
    }
}

/// The expense a comment notification points at (specs/notifications.md P13).
struct CommentTarget: Equatable, Sendable {
    let groupID: UUID
    let expenseID: Int

    /// Only `comment` / `comment_mention` rows whose params carry a valid `group_id` and `expense_id`.
    static func from(kind: String?, params: NotificationParams?) -> CommentTarget? {
        guard kind == NotificationKind.comment.rawValue || kind == NotificationKind.commentMention.rawValue,
              let raw = params?.groupID, let groupID = UUID(uuidString: raw),
              let expenseID = params?.expenseID else { return nil }
        return CommentTarget(groupID: groupID, expenseID: expenseID)
    }
}

enum PushToken {
    /// APNs device token as lowercase hex (P2).
    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

/// `sandbox` for Debug builds, `production` for Release (TestFlight / App Store), from
/// Config/Base.xcconfig `APNS_ENVIRONMENT` via Info.plist `ApnsEnvironment`.
enum PushEnvironment {
    static func resolve(_ raw: String?) -> String {
        raw?.trimmingCharacters(in: .whitespacesAndNewlines) == "production" ? "production" : "sandbox"
    }

    static var current: String {
        resolve(Bundle.main.object(forInfoDictionaryKey: "ApnsEnvironment") as? String)
    }
}
