import Foundation

/// Where a tapped push opens (specs/notifications.md P5).
enum PushRoute: Equatable, Sendable {
    case notifications
    case chat(groupID: UUID)

    /// `data.type == "chat_message"` with a valid `group_id` opens that chat; anything else
    /// (including a malformed chat push) opens the Notifications tab. APNs puts the custom
    /// keys at the top level of userInfo, next to `aps`.
    static func from(userInfo: [AnyHashable: Any]) -> PushRoute {
        let type = userInfo["type"] as? String
        if type == "chat_message",
           let raw = userInfo["group_id"] as? String,
           let id = UUID(uuidString: raw) {
            return .chat(groupID: id)
        }
        return .notifications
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
