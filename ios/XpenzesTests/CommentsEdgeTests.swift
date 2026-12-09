import Foundation
import Supabase
import Testing
@testable import Xpenzes

/// Adversarial edge cases for trim/length, PostgREST decoding and notification rendering.
struct CommentsEdgeTests {
    // MARK: Trim and length

    @Test func trimWorksOnScalarsNotGraphemes() {
        // A combining mark after a trimmed space: scalar-level trim (like Postgres) strips the space only at the ends.
        #expect(CommentsLogic.trimmed("a \u{301}") == "a \u{301}")            // mark is the last scalar: nothing to trim
        #expect(CommentsLogic.trimmed("a\u{301} ") == "a\u{301}")
        #expect(CommentsLogic.trimmed(" \u{301}a").unicodeScalars.map(\.value) == [0x301, 0x61])
        // Body of only a combining mark is not empty (it is not in the set).
        #expect(!CommentsLogic.isEmpty("\u{301}"))
        #expect(CommentsLogic.length("e\u{301}") == 2)
    }

    @Test func surrogatePairsAndZWJSequences() {
        #expect(CommentsLogic.trimmed("\u{200B}😀\u{200B}") == "😀")
        // ZWJ inside an emoji sequence is kept, only an edge ZWJ goes.
        let family = "👨\u{200D}👩\u{200D}👧"
        #expect(CommentsLogic.trimmed(family) == family)
        #expect(CommentsLogic.length(family) == 5)
        #expect(CommentsLogic.trimmed("\u{200D}" + family + "\u{200D}") == family)
        // 1000 code points of a 4-scalar family sequence boundary: 200 x 5 scalars = 1000 valid, +1 invalid.
        #expect(CommentsLogic.isValid(String(repeating: family, count: 200)))
        #expect(!CommentsLogic.isValid(String(repeating: family, count: 200) + "a"))
        // 1000 scalars that form 500 characters or fewer still count by scalar.
        #expect(CommentsLogic.length(String(repeating: "e\u{301}", count: 500)) == 1000)
        #expect(CommentsLogic.isValid(String(repeating: "e\u{301}", count: 500)))
        #expect(!CommentsLogic.isValid(String(repeating: "e\u{301}", count: 501)))
    }

    @Test func crlfIsTrimmedAndKeptInside() {
        #expect(CommentsLogic.trimmed("\r\n a\r\nb \r\n") == "a\r\nb")
        #expect(CommentsLogic.isEmpty("\r\n\r\n"))
    }

    @Test func onlyTheTrimSetCharactersAreTrimmed() {
        // Neighbours of the set must stay: U+008F? no; U+180E (Mongolian vowel sep), U+00AD, U+034F, U+200E, U+2061.
        for value: UInt32 in [0x1C, 0x1F, 0x180E, 0xAD, 0x34F, 0x200E, 0x200F, 0x2061, 0x2064, 0xFFFE, 0x84, 0x86] {
            let ch = String(Unicode.Scalar(value)!)
            #expect(CommentsLogic.trimmed("\(ch)x\(ch)") == "\(ch)x\(ch)", "U+\(String(value, radix: 16))")
            #expect(!CommentsLogic.isEmpty(ch))
        }
    }

    @Test func trimCharOnlyInTheMiddleIsKept() {
        #expect(CommentsLogic.trimmed("a\u{200B}b") == "a\u{200B}b")
        #expect(CommentsLogic.trimmed("a\u{3000}\u{FEFF}b") == "a\u{3000}\u{FEFF}b")
        #expect(CommentsLogic.length("a\u{200B}b") == 3)
    }

    @Test func fullBodyOfTheTrimSetIsEmptyEvenWhenHuge() {
        let junk = String(repeating: "\u{200B}\u{3000}\n", count: 5000)
        #expect(CommentsLogic.isEmpty(junk) && !CommentsLogic.isValid(junk) && !CommentsLogic.isTooLong(junk))
    }

    @Test func exactBoundaryAfterTrimming() {
        let thousand = String(repeating: "x", count: 1000)
        #expect(CommentsLogic.isValid("\u{FEFF}" + thousand + "\u{200B}\n"))
        #expect(!CommentsLogic.isValid("\u{FEFF}" + thousand + "y\n"))
        #expect(CommentsLogic.isValid("x"))
        #expect(!CommentsLogic.isValid(""))
    }

    @Test func nulAndLoneControlCharsAreNotWhitespace() {
        #expect(CommentsLogic.trimmed("\u{0}a") == "\u{0}a")
        #expect(!CommentsLogic.isEmpty("\u{0}"))
    }

    // MARK: Author names

    @Test func authorNameEdgeCases() {
        #expect(CommentsLogic.authorName(.init(fullName: "\u{3000}Ana Lopez", username: nil)) == "Ana")
        #expect(CommentsLogic.authorName(.init(fullName: "Ana\u{A0}Lopez", username: nil)) == "Ana")
        #expect(CommentsLogic.authorName(.init(fullName: "山田 太郎", username: nil)) == "山田")
        #expect(CommentsLogic.authorName(.init(fullName: "山田太郎", username: nil)) == "山田太郎")
        #expect(CommentsLogic.authorName(.init(fullName: "Deleted user ", username: nil)) == "Deleted")
    }

    // MARK: Relative time

    @Test func relativeTimeBoundaries() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ago = { (s: TimeInterval) in CommentsLogic.relativeTime(from: now.addingTimeInterval(-s), now: now) }
        #expect(ago(59.999) == "just now")
        #expect(ago(3599) == "59 min ago")
        #expect(ago(3600 + 59 * 60) == "1 h ago")
        #expect(ago(24 * 3600 - 1) == "23 h ago")
        #expect(ago(7 * 86400 - 1) == "6 d ago")
        let exactlySeven = ago(7 * 86400)
        #expect(!exactlySeven.hasSuffix("ago"))
        #expect(ago(-86400 * 400) == "just now")   // far-future timestamp from a skewed clock
    }

    // MARK: Decoding PostgREST shapes

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PostgrestClient.Configuration.jsonDecoder.decode(type, from: Data(json.utf8))
    }

    @Test func dateShapesFromPostgres() throws {
        let shapes = [
            "2026-12-08T09:30:15+00:00", "2026-12-08T09:30:15.1+00:00", "2026-12-08T09:30:15.123+00:00",
            "2026-12-08T09:30:15.123456+00:00", "2026-12-08T09:30:15Z", "2026-12-08T09:30:15.123456Z",
                    ]
        let expected = try decode(Date.self, "\"2026-12-08T09:30:15+00:00\"").timeIntervalSince1970
        for shape in shapes {
            let d = try decode(Date.self, "\"\(shape)\"")
            #expect(abs(d.timeIntervalSince1970 - expected) < 1, "\(shape)")
        }
        let micro = try decode(Date.self, "\"2026-12-08T09:30:15.123456+00:00\"")
        #expect(abs(micro.timeIntervalSince1970 - expected - 0.123456) < 0.001)
    }

    @Test func commentRowWithHostileBodiesAndMissingEmbed() throws {
        let rows = try decode([ExpenseComment].self, """
        [{"id": 1, "expense_id": 2, "author_id": "5f3b7a8e-0000-4000-8000-000000000001",
          "body": "line1\\nline2 \\"quoted\\" \\\\ \\ud83d\\ude00 %@ {1}", "created_at": "2026-12-08T09:30:15.5+00:00",
          "edited_at": null}]
        """)
        #expect(rows[0].body == "line1\nline2 \"quoted\" \\ 😀 %@ {1}")
        #expect(rows[0].author == nil)
    }

    @Test func idsAbove32BitsDecode() throws {
        let row = try decode(ExpenseComment.self, """
        {"id": 9007199254740991, "expense_id": 5000000000, "author_id": "5f3b7a8e-0000-4000-8000-000000000001",
         "body": "x", "created_at": "2026-12-08T09:30:15+00:00", "edited_at": null, "author": null}
        """)
        #expect(row.id == 9007199254740991 && row.expenseID == 5_000_000_000)
    }

    @Test func emptyListDecodes() throws {
        #expect(try decode([ExpenseComment].self, "[]").isEmpty)
    }

    // MARK: Notification rendering

    private func item(kind: String? = "comment", _ params: NotificationsAPI.Item.Params?, message: String = "Server sentence") -> NotificationsAPI.Item {
        NotificationsAPI.Item(id: 1, type: "comment", message: message, createdAt: .now, isRead: false, kind: kind, params: params)
    }

    @Test func notificationSenderVariants() {
        let render = { (s: String?) in item(.init(sender: s, description: "R", preview: "p")).text }
        #expect(render("\n\t") == "Someone commented on \"R\": p")
        #expect(render("\u{3000}Ana Lopez") == "Ana commented on \"R\": p")
        #expect(render("山田 太郎") == "山田 commented on \"R\": p")
        #expect(render("Deleted user") == "Deleted user commented on \"R\": p")
        // Pins current behaviour: a zero-width-only sender is not whitespace to Swift, so it is shown as is.
        #expect(render("\u{200B}") == "\u{200B} commented on \"R\": p")
    }

    @Test func notificationDoesNotTrimOrAlterDescriptionAndPreview() {
        let n = item(.init(sender: "Ana", description: "", preview: ""))
        #expect(n.text == "Ana commented on \"\": ")
        let long = String(repeating: "x", count: 5000)
        #expect(item(.init(sender: "Ana", description: long, preview: long)).text == "Ana commented on \"\(long)\": \(long)")
        let nasty = item(.init(sender: "A\\(name)", description: "\u{202E}rtl", preview: "😀\n%d%n"))
        // Foundation may wrap bidi-sensitive arguments in isolates (U+2068...U+2069) so an RTL
        // override can't leak into the sentence; that's wanted, so compare without them.
        let isolates: Set<Unicode.Scalar> = ["\u{2068}", "\u{2069}"]
        let plain = String(String.UnicodeScalarView(nasty.text.unicodeScalars.filter { !isolates.contains($0) }))
        #expect(plain == "A\\(name) commented on \"\u{202E}rtl\": 😀\n%d%n")
    }

    @Test func notificationFallbackMatrix() {
        #expect(item(kind: "comment", .init(senderPresent: false, sender: "Ana", description: "R", preview: "p")).text == "Server sentence")
        #expect(item(kind: "Comment", .init(sender: "Ana", description: "R", preview: "p")).text == "Server sentence")
        #expect(item(kind: "comment", .init(sender: "Ana", description: "R", preview: "p"), message: "").text == "Ana commented on \"R\": p")
        #expect(item(kind: "Comment", .init(sender: "Ana", description: "R", preview: "p")).title == "Update")
        #expect(item(kind: "comment", .init(sender: "Ana", description: nil, preview: nil)).title == "New Comment")
        #expect(item(kind: "comment", nil).systemImage == "bubble.left")
    }

    @Test func notificationParamsDecodeFromRealJSON() throws {
        struct Row: Decodable { let kind: String?; let params: NotificationsAPI.Item.Params? }
        let row = try decode(Row.self, #"""
        {"kind": "comment", "params": {"sender": "Ana \"A\" Lopez", "sender_id": "5f3b7a8e-0000-4000-8000-000000000001",
         "expense_id": 345, "comment_id": 12, "description": "100% \\ ramen", "group_id": "g", "group_name": "Trip",
         "preview": "a b…"}}
        """#)
        #expect(row.params?.sender == "Ana \"A\" Lopez" && row.params?.description == "100% \\ ramen" && row.params?.preview == "a b…")
        // sender of the wrong type: key present, value unusable -> Someone, not a failed load.
        let wrong = try decode(Row.self, #"{"kind": "comment", "params": {"sender": 5, "description": "R", "preview": "p"}}"#)
        #expect(wrong.params?.sender == nil)
        #expect(item(wrong.params).text == "Someone commented on \"R\": p")
        // params a string / number / null / absent entirely.
        for json in [#"{"kind":"comment","params":"x"}"#, #"{"kind":"comment","params":7}"#, #"{"kind":"comment","params":null}"#, #"{"kind":"comment"}"#] {
            let r = try decode(Row.self, json)
            #expect(item(r.params).text == "Server sentence", "\(json)")
        }
    }
}
