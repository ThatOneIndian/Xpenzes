import Foundation

/// A member the composer can mention (specs/reactions-mentions.md M2).
struct MentionCandidate: Identifiable, Equatable, Sendable {
    let userID: UUID
    let fullName: String
    let username: String?

    var id: UUID { userID }
    /// The text inserted after "@": the first word of the full name.
    var firstName: String { MentionText.firstWord(fullName) ?? fullName }
}

/// A user picked from the suggestions, with the name that was inserted for them.
struct MentionPick: Equatable, Sendable {
    let userID: UUID
    let name: String
}

/// Pure @mention text rules, golden-tested by shared/fixtures/mentions.json.
enum MentionText {
    static let maxQueryLength = 30
    static let maxMentions = 20

    /// The comment trim set without the zero-width characters (U+200B-U+200D, U+2060, U+FEFF).
    static let whitespace: Set<Unicode.Scalar> = {
        var values: [UInt32] = Array(0x09...0x0D)
        values += [0x20, 0x85, 0xA0, 0x1680]
        values += Array(0x2000...0x200A)
        values += [0x2028, 0x2029, 0x202F, 0x205F, 0x3000]
        return Set(values.compactMap(Unicode.Scalar.init))
    }()

    static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool { whitespace.contains(scalar) }

    /// A letter, digit or "_": what may not follow a mention token.
    static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "_" { return true }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    static func firstWord(_ text: String) -> String? {
        text.unicodeScalars.split(whereSeparator: isWhitespace).first.map { String($0) }
    }

    /// The text after the last "@" when that "@" starts a token and what follows is a short word; else nil.
    static func query(_ text: String) -> String? {
        let scalars = Array(text.unicodeScalars)
        guard let at = scalars.lastIndex(of: "@") else { return nil }
        if at > 0, !isWhitespace(scalars[at - 1]) { return nil }
        let rest = scalars[(at + 1)...]
        if rest.count > maxQueryLength || rest.contains(where: isWhitespace) { return nil }
        return String(String.UnicodeScalarView(rest))
    }

    /// Replaces the trailing "@query" with "@name ". Call only when `query(text)` is not nil.
    static func insert(_ text: String, name: String) -> String {
        var scalars = Array(text.unicodeScalars)
        if let at = scalars.lastIndex(of: "@") { scalars.removeSubrange(at...) }
        return String(String.UnicodeScalarView(scalars)) + "@" + name + " "
    }

    /// Start offsets (in scalars) of every whole-token "@name" in `scalars`.
    private static func occurrences(of name: String, in scalars: [Unicode.Scalar]) -> [Int] {
        let token = Array(("@" + name).unicodeScalars)
        guard !name.isEmpty, token.count <= scalars.count else { return [] }
        var out: [Int] = []
        for start in 0...(scalars.count - token.count) where scalars[start] == "@" {
            guard Array(scalars[start..<(start + token.count)]) == token else { continue }
            let end = start + token.count
            let before = start == 0 || isWhitespace(scalars[start - 1])
            let after = end == scalars.count || !isWordScalar(scalars[end])
            if before && after { out.append(start) }
        }
        return out
    }

    /// The picked users whose "@name" is still in the text, in pick order, each once, at most 20 (M3).
    static func resolve(_ text: String, picked: [MentionPick]) -> [UUID] {
        let scalars = Array(text.unicodeScalars)
        var out: [UUID] = []
        for pick in picked where !out.contains(pick.userID) && out.count < maxMentions {
            if !occurrences(of: pick.name, in: scalars).isEmpty { out.append(pick.userID) }
        }
        return out
    }

    /// (start, length) in UTF-16 code units of every whole-token "@name" for the given names, sorted.
    static func ranges(_ body: String, names: [String]) -> [NSRange] {
        let scalars = Array(body.unicodeScalars)
        // UTF-16 offset of each scalar index.
        var utf16Offsets: [Int] = []
        utf16Offsets.reserveCapacity(scalars.count + 1)
        var offset = 0
        for scalar in scalars { utf16Offsets.append(offset); offset += scalar.utf16.count }
        utf16Offsets.append(offset)
        var found = Set<[Int]>()
        for name in Set(names) {
            let tokenScalars = Array(("@" + name).unicodeScalars).count
            for start in occurrences(of: name, in: scalars) {
                found.insert([utf16Offsets[start], utf16Offsets[start + tokenScalars] - utf16Offsets[start]])
            }
        }
        return found.sorted { $0[0] < $1[0] }.map { NSRange(location: $0[0], length: $0[1]) }
    }

    /// Empty query, or (ignoring case) a word of the full name or the username starts with it (M2).
    static func matches(_ query: String, fullName: String, username: String?) -> Bool {
        if query.isEmpty { return true }
        let q = query.lowercased()
        let words = fullName.unicodeScalars.split(whereSeparator: isWhitespace).map { String($0).lowercased() }
        if words.contains(where: { $0.hasPrefix(q) }) { return true }
        return username?.lowercased().hasPrefix(q) ?? false
    }

    /// Up to 5 candidates for the current draft, or empty when no "@query" is being typed.
    static func suggestions(for draft: String, candidates: [MentionCandidate], limit: Int = 5) -> [MentionCandidate] {
        guard let q = query(draft) else { return [] }
        return Array(candidates.filter { matches(q, fullName: $0.fullName, username: $0.username) }.prefix(limit))
    }
}
