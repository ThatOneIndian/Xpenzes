import Foundation
import Supabase

/// One `group_messages` row. `get_group_messages` also returns `author_name`; inserts, updates and
/// realtime rows don't (specs/group-chat.md, Data).
struct ChatMessage: Identifiable, Equatable, Sendable, Decodable {
    let id: Int
    let groupID: UUID
    let authorID: UUID
    var authorName: String? = nil
    let body: String
    let createdAt: Date
    let editedAt: Date?
    let deletedAt: Date?
    /// `mentions` (specs/reactions-mentions.md M1); nil from servers without it.
    var mentionIDs: [UUID]? = nil
    /// Only `get_group_messages` returns reactions; the model keeps them apart, by message id.
    var reactions: [Reaction]? = nil

    /// The photo (specs/chat-photos.md); all nil without one, once deleted, and from older servers.
    var photoPath: String? = nil
    var photoWidth: Int? = nil
    var photoHeight: Int? = nil

    var photo: ChatPhotoRef? {
        guard let photoPath, let photoWidth, let photoHeight else { return nil }
        return ChatPhotoRef(path: photoPath, width: photoWidth, height: photoHeight)
    }
    var isDeleted: Bool { deletedAt != nil }
    var mentions: [UUID] { mentionIDs ?? [] }

    enum CodingKeys: String, CodingKey {
        case id, body, reactions
        case groupID = "group_id", authorID = "author_id", authorName = "author_name"
        case createdAt = "created_at", editedAt = "edited_at", deletedAt = "deleted_at"
        case mentionIDs = "mentions"
        case photoPath = "photo_path", photoWidth = "photo_width", photoHeight = "photo_height"
    }
}

/// One row of `get_group_chat_unread()`.
struct ChatUnreadRow: Equatable, Sendable, Decodable {
    let groupID: UUID
    let unreadCount: Int
    let muted: Bool
    let lastMessageAt: Date?

    enum CodingKeys: String, CodingKey {
        case groupID = "group_id", unreadCount = "unread_count", muted, lastMessageAt = "last_message_at"
    }
}

/// An own message that isn't on the server yet. Lives in memory only (rule 3).
struct PendingMessage: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case sending
        /// `rateLimited`: GC429, never retried automatically (rule 4).
        case failed(rateLimited: Bool)
    }

    let localID: UUID
    let body: String
    /// Mentioned users, sent with the message (M3).
    var mentions: [UUID] = []
    var status: Status = .sending
    /// The one automatic retry on network return was used (rule 3).
    var autoRetried = false
    var photo: ChatPhotoDraft? = nil
    /// Where the photo was uploaded; a retry after a failed insert reuses the file (chat-photos rule 5).
    var uploadedPath: String? = nil

    var id: UUID { localID }
}

/// A line of the conversation list: day separator, server message or pending message.
struct ChatRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case separator(label: String)
        case message(ChatMessage, own: Bool, showName: Bool)
        case pending(PendingMessage)
    }

    /// Doubles as the accessibility identifier.
    let id: String
    let kind: Kind
}

/// Pure rules for the group chat: body validation (rule 2), paging merge (rule 7), day separators,
/// badge text (rule 9), GC429 mapping (rule 4) and the offline retry queue (rule 3).
enum ChatLogic {
    static let maxLength = 2000
    static let pageSize = 50

    // MARK: Body (rule 2). The trim set is the comments' one; do not duplicate it.

    static func trimmed(_ text: String) -> String { CommentsLogic.trimmed(text) }
    /// Length in Unicode code points after trimming.
    static func length(_ text: String) -> Int { trimmed(text).unicodeScalars.count }
    static func isEmpty(_ text: String) -> Bool { trimmed(text).isEmpty }
    static func isTooLong(_ text: String) -> Bool { length(text) > maxLength }
    static func isValid(_ text: String) -> Bool { let n = length(text); return n >= 1 && n <= maxLength }

    /// The local copy of a server row that just arrived (my own realtime echo).
    static func isEcho(_ message: ChatMessage, of item: PendingMessage) -> Bool {
        guard item.status == .sending else { return false }
        if message.photoPath != nil { return item.uploadedPath == message.photoPath }
        return item.photo == nil && item.body == message.body
    }

    // MARK: Paging merge (rule 7)

    /// Oldest first by (createdAt, id).
    static func areInOrder(_ a: ChatMessage, _ b: ChatMessage) -> Bool {
        a.createdAt != b.createdAt ? a.createdAt < b.createdAt : a.id < b.id
    }

    /// Merges server rows into the list: de-duplicated by id (the incoming row wins, keeping a known
    /// author name it lacks), ordered oldest first.
    static func merge(_ existing: [ChatMessage], _ incoming: [ChatMessage]) -> [ChatMessage] {
        var byID: [Int: ChatMessage] = [:]
        for message in existing { byID[message.id] = message }
        for var message in incoming {
            if message.authorName == nil { message.authorName = byID[message.id]?.authorName }
            byID[message.id] = message
        }
        return byID.values.sorted(by: areInOrder)
    }

    /// A page arrives newest first; the list shows it oldest first.
    static func displayOrder(page: [ChatMessage]) -> [ChatMessage] { page.sorted(by: areInOrder) }

    /// The server returned a full page, so older messages may exist (hidden once a page is shorter).
    static func hasMore(afterPageOf count: Int) -> Bool { count >= pageSize }

    // MARK: Author names (rule 16)

    /// First word of the name; a missing profile or exactly "Deleted user" reads "Deleted user",
    /// any other blank name "Unknown member".
    static func displayName(_ fullName: String?) -> String {
        guard let fullName else { return String(localized: "Deleted user", bundle: .ui) }
        if fullName == "Deleted user" { return String(localized: "Deleted user", bundle: .ui) }
        guard let first = fullName.split(whereSeparator: \.isWhitespace).first else {
            return String(localized: "Unknown member", bundle: .ui)
        }
        return String(first)
    }

    // MARK: Days and times

    /// `yyyy-MM-dd` of the message's local calendar date.
    static func dayID(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// "Today", "Yesterday", otherwise the localized medium date.
    static func dayLabel(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = L10n.locale) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today", bundle: .ui) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return String(localized: "Yesterday", bundle: .ui)
        }
        // yMMMd skeleton: "Dec 8, 2026", "2026年12月8日" (the locale's best pattern, like Android).
        var style = Date.FormatStyle().year().month(.abbreviated).day().locale(locale)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// Short time style in the app language ("14:05" / "2:05 PM").
    static func timeText(_ date: Date, calendar: Calendar = .current, locale: Locale = L10n.locale) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// The list: a separator before the first message of each day, names on the first message of
    /// a same-author same-day run, pending messages last.
    static func rows(messages: [ChatMessage], pending: [PendingMessage], me: UUID?, now: Date = .now,
                     calendar: Calendar = .current, locale: Locale = L10n.locale) -> [ChatRow] {
        var rows: [ChatRow] = []
        var lastDay: String?
        var lastAuthor: UUID?
        for message in messages {
            let day = dayID(message.createdAt, calendar: calendar)
            if day != lastDay {
                rows.append(ChatRow(id: "chat_day_separator_\(day)",
                                    kind: .separator(label: dayLabel(message.createdAt, now: now, calendar: calendar, locale: locale))))
                lastDay = day
                lastAuthor = nil
            }
            let own = me != nil && message.authorID == me
            rows.append(ChatRow(id: "chat_message_row_\(message.id)",
                                kind: .message(message, own: own, showName: !own && lastAuthor != message.authorID)))
            lastAuthor = message.authorID
        }
        let today = dayID(now, calendar: calendar)
        if !pending.isEmpty, lastDay != today {
            // Pending rows land on today: show the "Today" separator now, not when the first one arrives.
            rows.append(ChatRow(id: "chat_day_separator_\(today)", kind: .separator(label: dayLabel(now, now: now, calendar: calendar, locale: locale))))
        }
        for item in pending {
            rows.append(ChatRow(id: "chat_message_row_local_\(item.localID.uuidString.lowercased())", kind: .pending(item)))
        }
        return rows
    }

    // MARK: Badges (rule 9)

    /// nil = hidden (0 or less); "99+" above 99.
    static func badgeText(_ count: Int) -> String? {
        if count <= 0 { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    // MARK: Errors (rule 4)

    /// `refused`: the server won't take this message, now or later (specs/chat-safety.md rule 14).
    enum SendFailure: Equatable { case rateLimited, refused(SafetyError), other }

    static let rateLimitCode = "GC429"

    static func sendFailure(from error: Error) -> SendFailure {
        if let error = error as? PostgrestError, error.code == rateLimitCode { return .rateLimited }
        if let refusal = refusal(from: error) { return .refused(refusal) }
        return .other
    }

    static func refusal(from error: Error) -> SafetyError? {
        switch SafetyError(error) {
        case .offensive: .offensive
        case .noContact: .noContact
        default: nil
        }
    }

    /// The chat calls answer 42501 "You can only ..." to a signed-in user who isn't an accepted member,
    /// also when the group no longer exists (rule 20). Other 42501s (a lost session) say something else.
    static func isNoAccess(_ error: Error) -> Bool {
        guard let error = error as? PostgrestError else { return false }
        return error.code == "42501" && error.message.hasPrefix("You can only")
    }

    static func rateLimitMessage() -> String {
        String(localized: "You're sending messages too fast. Wait a moment and try again.", bundle: .ui)
    }

    // MARK: Offline retry queue (rule 3)

    /// Failed messages to retry when the network returns: in order, once each, never the ones the
    /// rate limit rejected.
    static func autoRetryIDs(_ pending: [PendingMessage]) -> [UUID] {
        pending.filter { $0.status == .failed(rateLimited: false) && !$0.autoRetried }.map(\.localID)
    }
}

extension L10n {
    /// "1 unread message" / "5 unread messages" (plural key, see `acrossGroups`).
    static func unreadMessages(_ count: Int) -> String {
        let format = Bundle.ui.localizedString(forKey: "%lld unread messages", value: nil, table: nil)
        return String(format: format, locale: locale, count)
    }
}
