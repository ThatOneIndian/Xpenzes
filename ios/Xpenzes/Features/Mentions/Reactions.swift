import Foundation
import Supabase
import SwiftUI

/// The six reactions (specs/reactions-mentions.md R1), in display order.
enum ReactionEmoji: String, CaseIterable, Sendable {
    case thumbsUp = "\u{1F44D}"
    case heart = "\u{2764}\u{FE0F}"
    case laugh = "\u{1F602}"
    case wow = "\u{1F62E}"
    case sad = "\u{1F622}"
    case party = "\u{1F389}"

    /// The `<name>` part of the accessibility identifiers.
    var name: String {
        switch self {
        case .thumbsUp: "thumbs_up"
        case .heart: "heart"
        case .laugh: "laugh"
        case .wow: "wow"
        case .sad: "sad"
        case .party: "party"
        }
    }
}

/// One reaction row: who reacted with what.
struct Reaction: Equatable, Hashable, Sendable, Decodable {
    let userID: UUID
    let emoji: String

    enum CodingKeys: String, CodingKey { case userID = "user_id", emoji }
}

/// One chip: an emoji, how many reacted with it, and whether I did.
struct ReactionChip: Equatable, Identifiable {
    let emoji: ReactionEmoji
    let count: Int
    let mine: Bool
    var id: String { emoji.name }
}

enum ReactionLogic {
    /// Chips in palette order, only emoji with at least one reaction (unknown emoji are ignored).
    static func chips(_ reactions: [Reaction], me: UUID?) -> [ReactionChip] {
        ReactionEmoji.allCases.compactMap { emoji in
            let matching = reactions.filter { $0.emoji == emoji.rawValue }
            guard !matching.isEmpty else { return nil }
            return ReactionChip(emoji: emoji, count: Set(matching.map(\.userID)).count,
                                mine: me != nil && matching.contains { $0.userID == me })
        }
    }

    /// Adds my reaction, or removes it when I already reacted with that emoji (R2).
    static func toggled(_ reactions: [Reaction], emoji: ReactionEmoji, me: UUID) -> (list: [Reaction], added: Bool) {
        let mine = Reaction(userID: me, emoji: emoji.rawValue)
        if reactions.contains(mine) { return (reactions.filter { $0 != mine }, false) }
        return (reactions + [mine], true)
    }

    static func adding(_ reaction: Reaction, to reactions: [Reaction]) -> [Reaction] {
        reactions.contains(reaction) ? reactions : reactions + [reaction]
    }

    /// R4: a duplicate add (23505) means it is already there, which is what we wanted.
    static func isAlreadyDone(_ error: Error) -> Bool {
        (error as? PostgrestError)?.code == "23505"
    }

    static func failureMessage() -> String { String(localized: "Couldn't update your reaction.", bundle: .ui) }

    /// A reaction from a realtime record (`comment_id` / `message_id`, `user_id`, `emoji`).
    static func decode(_ record: [String: AnyJSON], itemKey: String) -> (itemID: Int, reaction: Reaction)? {
        guard let itemID = record[itemKey]?.recordID,
              case .string(let user)? = record["user_id"], let userID = UUID(uuidString: user),
              case .string(let emoji)? = record["emoji"] else { return nil }
        return (itemID, Reaction(userID: userID, emoji: emoji))
    }
}

/// Reaction writes (specs/reactions-mentions.md, Client calls). `table` is
/// `expense_comment_reactions` (key `comment_id`) or `group_message_reactions` (key `message_id`).
struct ReactionService: Sendable {
    var add: @Sendable (_ itemID: Int, _ emoji: String) async throws -> Void
    var remove: @Sendable (_ itemID: Int, _ userID: UUID, _ emoji: String) async throws -> Void

    static func live(table: String, key: String) -> ReactionService {
        ReactionService(
            add: { itemID, emoji in
                try await Backend.client.from(table).insert([key: AnyJSON.integer(itemID), "emoji": AnyJSON.string(emoji)]).execute()
            },
            remove: { itemID, userID, emoji in
                try await Backend.client.from(table).delete()
                    .eq(key, value: itemID).eq("user_id", value: userID).eq("emoji", value: emoji).execute()
            })
    }

    static let comments = live(table: "expense_comment_reactions", key: "comment_id")
    static let messages = live(table: "group_message_reactions", key: "message_id")
}

/// The group's members someone could mention, and whether it is a direct group (no mentions there).
struct MentionDirectory: Equatable, Sendable {
    var isDirect: Bool
    var candidates: [MentionCandidate]
    /// Me: never offered as a suggestion, but others can mention me and that is highlighted.
    var me: MentionCandidate? = nil

    static let empty = MentionDirectory(isDirect: true, candidates: [])

    /// First names to highlight for the given mentioned ids, mine included (unknown ids are skipped).
    func names(for ids: [UUID]) -> [String] {
        ids.compactMap { id in (id == me?.userID ? me : candidates.first { $0.userID == id })?.firstName }
    }

    func picks(for ids: [UUID]) -> [MentionPick] {
        ids.compactMap { id in candidates.first { $0.userID == id }.map { MentionPick(userID: id, name: $0.firstName) } }
    }
}

enum MentionsAPI {
    /// Accepted members other than me, in member order, without names that read "Deleted user" /
    /// "Unknown member" (M2). Direct groups get no candidates.
    static func directory(groupID: UUID, me: UUID?) async throws -> MentionDirectory {
        struct GroupRow: Decodable { let is_direct: Bool? }
        struct MemberRow: Decodable {
            struct Profile: Decodable { let full_name: String?; let username: String? }
            let user_id: UUID
            let profiles: Profile?
        }
        let client = Backend.client
        async let group: GroupRow = client.from("groups").select("is_direct").eq("id", value: groupID).single().execute().value
        async let members: [MemberRow] = client.from("group_members").select("user_id, profiles(full_name, username)")
            .eq("group_id", value: groupID).eq("status", value: "accepted").order("id", ascending: true).execute().value
        let isDirect = try await group.is_direct ?? false
        let rows = try await members
        if isDirect { return MentionDirectory(isDirect: true, candidates: []) }
        return groupDirectory(rows.map { ($0.user_id, $0.profiles?.full_name, $0.profiles?.username) }, me: me)
    }

    /// The directory of a normal group from its accepted members, me included.
    static func groupDirectory(_ rows: [(UUID, String?, String?)], me: UUID?) -> MentionDirectory {
        MentionDirectory(isDirect: false, candidates: candidates(rows, me: me),
                         me: candidates(rows.filter { $0.0 == me }, me: nil).first)
    }

    static func candidates(_ rows: [(UUID, String?, String?)], me: UUID?) -> [MentionCandidate] {
        rows.compactMap { id, fullName, username in
            guard id != me, let name = fullName, name != "Deleted user", MentionText.firstWord(name) != nil else { return nil }
            return MentionCandidate(userID: id, fullName: name, username: username)
        }
    }
}

// MARK: Views

/// The chips under a comment or a chat bubble. Tapping one toggles my reaction.
struct ReactionChipsView: View {
    let chips: [ReactionChip]
    /// e.g. "chat_reaction_12"; the emoji name is appended.
    let idPrefix: String
    let onTap: (ReactionEmoji) -> Void

    var body: some View {
        if !chips.isEmpty {
            HStack(spacing: 6) {
                ForEach(chips) { chip in
                    Button { onTap(chip.emoji) } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: chip.emoji.rawValue)
                            Text(verbatim: "\(chip.count)").font(Theme.body(Theme.FontSize.caption, .semibold))
                                .foregroundStyle(chip.mine ? Theme.Colors.accent : Theme.Colors.textMuted)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(chip.mine ? Theme.Colors.accent.opacity(0.18) : Theme.Colors.fill, in: Capsule())
                        .overlay(Capsule().stroke(chip.mine ? Theme.Colors.accent : Theme.Colors.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: "\(chip.emoji.rawValue) \(chip.count)"))
                    .accessibilityAddTraits(chip.mine ? .isSelected : [])
                    .accessibilityIdentifier("\(idPrefix)_\(chip.emoji.name)")
                }
            }
        }
    }
}

/// The emoji row at the top of a long-press menu.
struct ReactionPickerMenuSection: View {
    let onPick: (ReactionEmoji) -> Void

    var body: some View {
        ControlGroup {
            ForEach(ReactionEmoji.allCases, id: \.self) { emoji in
                Button { onPick(emoji) } label: { Text(verbatim: emoji.rawValue) }
                    .accessibilityIdentifier("reaction_pick_\(emoji.name)")
            }
        }
        .controlGroupStyle(.palette)
        // A palette keeps its menu open by default; picking an emoji closes it (Screens & states).
        .menuActionDismissBehavior(.enabled)
    }
}

/// The suggestion list above a composer while "@query" is being typed.
struct MentionSuggestionsView: View {
    let suggestions: [MentionCandidate]
    let onPick: (MentionCandidate) -> Void

    var body: some View {
        if !suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(suggestions) { candidate in
                    Button { onPick(candidate) } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: candidate.fullName).font(Theme.body()).foregroundStyle(Theme.Colors.text)
                            if let username = candidate.username, !username.isEmpty {
                                Text(verbatim: "@\(username)").font(Theme.body(Theme.FontSize.small))
                                    .foregroundStyle(Theme.Colors.textMuted)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mention_suggestion_\(candidate.userID.uuidString.lowercased())")
                }
            }
            .background(Theme.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.Colors.border, lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("mention_suggestions")
        }
    }
}

enum MentionStyle {
    /// The body with every `@<first name>` of a mentioned user in semibold (accent colour, or
    /// underlined when `onAccent`, i.e. on my own accent-coloured chat bubble).
    static func attributed(_ body: String, names: [String], onAccent: Bool = false) -> AttributedString {
        var result = AttributedString()
        let utf16 = body.utf16
        var cursor = 0
        func piece(_ from: Int, _ to: Int) -> String {
            let start = utf16.index(utf16.startIndex, offsetBy: from)
            let end = utf16.index(utf16.startIndex, offsetBy: to)
            return String(utf16[start..<end]) ?? ""
        }
        for range in MentionText.ranges(body, names: names) where range.location >= cursor {
            result += AttributedString(piece(cursor, range.location))
            var mention = AttributedString(piece(range.location, range.location + range.length))
            mention.font = Theme.body(Theme.FontSize.body, .semibold)
            if onAccent { mention.underlineStyle = .single } else { mention.foregroundColor = Theme.Colors.accent }
            result += mention
            cursor = range.location + range.length
        }
        result += AttributedString(piece(cursor, utf16.count))
        return result
    }
}
