import Foundation

/// One `expense_comments` row with its embedded author (specs/expense-comments.md, Client calls).
struct ExpenseComment: Identifiable, Equatable, Sendable, Decodable {
    struct Author: Equatable, Sendable, Decodable {
        let fullName: String?
        let username: String?
        enum CodingKeys: String, CodingKey { case fullName = "full_name", username }
    }

    let id: Int
    let expenseID: Int
    let authorID: UUID
    let body: String
    let createdAt: Date
    let editedAt: Date?
    let author: Author?
    /// Mentioned users (specs/reactions-mentions.md M1); [] for rows from before mentions existed.
    var mentions: [UUID] = []
    /// Everyone's reactions on this comment (R1-R2).
    var reactions: [Reaction] = []

    enum CodingKeys: String, CodingKey {
        case id, body, author, mentions, reactions
        case expenseID = "expense_id", authorID = "author_id", createdAt = "created_at", editedAt = "edited_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        expenseID = try c.decode(Int.self, forKey: .expenseID)
        authorID = try c.decode(UUID.self, forKey: .authorID)
        body = try c.decode(String.self, forKey: .body)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        editedAt = try c.decodeIfPresent(Date.self, forKey: .editedAt)
        author = try c.decodeIfPresent(Author.self, forKey: .author)
        mentions = try c.decodeIfPresent([UUID].self, forKey: .mentions) ?? []
        reactions = try c.decodeIfPresent([Reaction].self, forKey: .reactions) ?? []
    }
}

/// Pure rules for comments: body validation (rule 2), author names (rule 8), relative time.
enum CommentsLogic {
    static let maxLength = 1000

    /// Rule 2's exact trim set. `.whitespacesAndNewlines` misses U+200B-U+200D, U+2060 and U+FEFF.
    static let trimSet: CharacterSet = {
        var scalars: [UInt32] = Array(0x09...0x0D)
        scalars += [0x20, 0x85, 0xA0, 0x1680]
        scalars += Array(0x2000...0x200A)
        scalars += [0x2028, 0x2029, 0x202F, 0x205F, 0x3000]
        scalars += [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF]
        var set = CharacterSet()
        for value in scalars { set.insert(Unicode.Scalar(value)!) }
        return set
    }()

    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: trimSet) }

    /// Length counted in Unicode code points, after trimming.
    static func length(_ text: String) -> Int { trimmed(text).unicodeScalars.count }

    static func isEmpty(_ text: String) -> Bool { trimmed(text).isEmpty }
    static func isTooLong(_ text: String) -> Bool { length(text) > maxLength }
    /// 1...1000 code points once trimmed.
    static func isValid(_ text: String) -> Bool { let n = length(text); return n >= 1 && n <= maxLength }

    /// Rule 8: first word of the name; a missing author or exactly "Deleted user" reads "Deleted user".
    static func authorName(_ author: ExpenseComment.Author?) -> String {
        guard let author else { return String(localized: "Deleted user", bundle: .ui) }
        let full = author.fullName ?? ""
        if full == "Deleted user" { return String(localized: "Deleted user", bundle: .ui) }
        guard let first = full.split(whereSeparator: \.isWhitespace).first else {
            return String(localized: "Unknown member", bundle: .ui)
        }
        return String(first)
    }

    /// "just now", "5 min ago", "3 h ago", "2 d ago", then the medium date (older than a week).
    static func relativeTime(from date: Date, now: Date = .now) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return String(localized: "just now", bundle: .ui) }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return String(localized: "\(minutes) min ago", bundle: .ui) }
        let hours = minutes / 60
        if hours < 24 { return String(localized: "\(hours) h ago", bundle: .ui) }
        let days = hours / 24
        if days < 7 { return String(localized: "\(days) d ago", bundle: .ui) }
        // yMMMd: "Dec 8, 2026" / "2026年12月8日", same as Android.
        return date.formatted(Date.FormatStyle().year().month(.abbreviated).day().locale(L10n.locale))
    }
}

extension L10n {
    /// "1 comment" / "3 comments" for the expense row's accessibility label (plural key, see `acrossGroups`).
    static func comments(_ count: Int) -> String {
        let format = Bundle.ui.localizedString(forKey: "%lld comments", value: nil, table: nil)
        return String(format: format, locale: locale, count)
    }
}
