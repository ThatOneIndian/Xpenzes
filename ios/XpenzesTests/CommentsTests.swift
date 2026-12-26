import Foundation
import Supabase
import Testing
@testable import Xpenzes

/// specs/expense-comments.md: trim + length (rule 2), author names (rule 8), notification
/// rendering (rule 11), and the PostgREST shapes.
@Suite("Expense comments")
struct CommentsTests {
    // MARK: Trim and length

    @Test func trimsEveryCharacterInTheSpecSet() {
        let all: [UInt32] = Array(0x09...0x0D) + [0x20, 0x85, 0xA0, 0x1680] + Array(0x2000...0x200A)
            + [0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF]
        for value in all {
            let ch = String(Unicode.Scalar(value)!)
            #expect(CommentsLogic.trimmed("\(ch)hi\(ch)") == "hi", "U+\(String(value, radix: 16, uppercase: true))")
            #expect(CommentsLogic.isEmpty(ch))
        }
    }

    @Test func emptyAndWhitespaceOnlyAreInvalid() {
        #expect(!CommentsLogic.isValid(""))
        #expect(!CommentsLogic.isValid("   \n\t "))
        #expect(!CommentsLogic.isValid("\u{3000}\u{200B}\u{FEFF}\u{2060}"))
        #expect(!CommentsLogic.isValid("\u{85}\u{A0}"))
    }

    @Test func zeroWidthAreTrimmedWhateverTheDefaultDoes() {
        #expect(CommentsLogic.trimmed("\u{200B}a\u{FEFF}") == "a")
        #expect(CommentsLogic.trimmed("\u{2060}\u{200C}a\u{200D}") == "a")
        // Not in the set: stays (a zero-width joiner inside an emoji sequence, a soft hyphen).
        #expect(CommentsLogic.trimmed("a\u{200D}b") == "a\u{200D}b")
        #expect(CommentsLogic.trimmed("\u{AD}a") == "\u{AD}a")
    }

    @Test func innerWhitespaceIsKept() {
        #expect(CommentsLogic.trimmed("  one\n\ntwo  three \u{3000}") == "one\n\ntwo  three")
    }

    @Test func lengthBounds() {
        #expect(CommentsLogic.isValid("a"))
        #expect(CommentsLogic.isValid(String(repeating: "a", count: 1000)))
        #expect(!CommentsLogic.isValid(String(repeating: "a", count: 1001)))
        #expect(CommentsLogic.isTooLong(String(repeating: "a", count: 1001)))
        #expect(!CommentsLogic.isTooLong(String(repeating: "a", count: 1000)))
        // Padding does not count; 1000 + trailing spaces is fine.
        #expect(CommentsLogic.isValid(String(repeating: "a", count: 1000) + "   "))
    }

    @Test func lengthCountsCodePointsNotUTF16Units() {
        let thousandEmoji = String(repeating: "😀", count: 1000)   // 2000 UTF-16 units
        #expect(thousandEmoji.utf16.count == 2000)
        #expect(CommentsLogic.length(thousandEmoji) == 1000)
        #expect(CommentsLogic.isValid(thousandEmoji))
        #expect(!CommentsLogic.isValid(thousandEmoji + "😀"))
        // A flag is one Character but two code points.
        #expect(CommentsLogic.length("🇯🇵") == 2)
    }

    // MARK: Author names

    @Test func authorNames() {
        #expect(CommentsLogic.authorName(.init(fullName: "Ana Lopez", username: "ana")) == "Ana")
        #expect(CommentsLogic.authorName(.init(fullName: "  Ana   Lopez", username: nil)) == "Ana")
        #expect(CommentsLogic.authorName(nil) == "Deleted user")
        #expect(CommentsLogic.authorName(.init(fullName: "Deleted user", username: nil)) == "Deleted user")
        #expect(CommentsLogic.authorName(.init(fullName: "", username: nil)) == "Unknown member")
        #expect(CommentsLogic.authorName(.init(fullName: "   ", username: nil)) == "Unknown member")
        #expect(CommentsLogic.authorName(.init(fullName: nil, username: "x")) == "Unknown member")
        // Only the exact string maps; "Deleted User" is a real name.
        #expect(CommentsLogic.authorName(.init(fullName: "Deleted User", username: nil)) == "Deleted")
    }

    // MARK: Relative time

    @Test func relativeTimes() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ago = { (seconds: TimeInterval) in CommentsLogic.relativeTime(from: now.addingTimeInterval(-seconds), now: now) }
        #expect(ago(0) == "just now")
        #expect(ago(-30) == "just now")   // a slightly fast phone clock
        #expect(ago(59) == "just now")
        #expect(ago(60) == "1 min ago")
        #expect(ago(59 * 60) == "59 min ago")
        #expect(ago(3600) == "1 h ago")
        #expect(ago(23 * 3600) == "23 h ago")
        #expect(ago(86400) == "1 d ago")
        #expect(ago(6 * 86400) == "6 d ago")
        #expect(ago(30 * 86400) != "30 d ago")
        #expect(ago(30 * 86400).contains("2026"))
        // Medium date: abbreviated month, no time.
        #expect(!ago(30 * 86400).contains(":"))
    }

    @Test func olderDateMatchesAndroidPattern() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let d = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 12))!
        #expect(d.formatted(Date.FormatStyle().year().month(.abbreviated).day().locale(Locale(identifier: "ja"))) == "2026年12月8日")
        #expect(d.formatted(Date.FormatStyle().year().month(.abbreviated).day().locale(Locale(identifier: "en_US"))) == "Dec 8, 2026")
    }

    @Test func commentCountPlural() {
        #expect(L10n.comments(1) == "1 comment")
        #expect(L10n.comments(3) == "3 comments")
    }

    // MARK: Notification rendering

    private func item(kind: String?, params: NotificationsAPI.Item.Params?, message: String = "Server sentence") -> NotificationsAPI.Item {
        NotificationsAPI.Item(id: 1, type: "comment", message: message, createdAt: .now, isRead: false, kind: kind, params: params)
    }

    @Test func commentNotificationRendersFromParams() {
        let n = item(kind: "comment", params: .init(sender: "Ana Lopez", description: "Ramen", preview: "I only had the salad"))
        #expect(n.title == "New Comment")
        #expect(n.text == "Ana commented on \"Ramen\": I only had the salad")
    }

    @Test func nullSenderIsSomeone() {
        let n = item(kind: "comment", params: .init(sender: nil, description: "Ramen", preview: "hi"))
        #expect(n.text == "Someone commented on \"Ramen\": hi")
    }

    @Test func blankAndDeletedSenders() {
        let render = { (sender: String?) in
            item(kind: "comment", params: .init(sender: sender, description: "Ramen", preview: "hi")).text
        }
        #expect(render("") == "Someone commented on \"Ramen\": hi")
        #expect(render("   ") == "Someone commented on \"Ramen\": hi")
        #expect(render("Deleted user") == "Deleted user commented on \"Ramen\": hi")
        #expect(render("Deleted User") == "Deleted commented on \"Ramen\": hi")
    }

    @Test func unknownKindOrMissingParamsFallBackToMessage() {
        let full = NotificationsAPI.Item.Params(sender: "Ana", description: "Ramen", preview: "hi")
        #expect(item(kind: "future_kind", params: full).text == "Server sentence")
        #expect(item(kind: "future_kind", params: full).title == "Update")
        #expect(item(kind: nil, params: nil).text == "Server sentence")
        #expect(item(kind: "comment", params: nil).text == "Server sentence")
        #expect(item(kind: "comment", params: .init(sender: "Ana", description: nil, preview: "hi")).text == "Server sentence")
        let noPreview = item(kind: "comment", params: .init(sender: "Ana", description: "Ramen", preview: nil))
        #expect(noPreview.text == "Server sentence")
        #expect(noPreview.title == "New Comment")
        let noSenderKey = item(kind: "comment", params: .init(senderPresent: false, description: "Ramen", preview: "hi"))
        #expect(noSenderKey.text == "Server sentence")
        #expect(noSenderKey.title == "New Comment")
        #expect(noSenderKey.systemImage == "bubble.left")
        // A comment keeps its title and icon even when the sentence falls back to the message.
        #expect(item(kind: "comment", params: nil).title == "New Comment")
    }

    @Test func userTextIsNeverAFormat() {
        let n = item(kind: "comment", params: .init(sender: "%@ %lld", description: "100% \\(x) %@", preview: "%1$@ %s \"q\" {1}"))
        #expect(n.text == "%@ commented on \"100% \\(x) %@\": %1$@ %s \"q\" {1}")
    }

    // MARK: Decoding the real PostgREST shapes

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PostgrestClient.Configuration.jsonDecoder.decode(type, from: Data(json.utf8))
    }

    @Test func decodesCommentRowWithAuthor() throws {
        let json = """
        [{"id": 12, "expense_id": 345, "author_id": "5f3b7a8e-0000-4000-8000-000000000001", "body": "I only had the salad",
          "created_at": "2026-12-08T09:30:15.123456+00:00", "edited_at": null,
          "author": {"full_name": "Ana Lopez", "username": "ana"}},
         {"id": 13, "expense_id": 345, "author_id": "5f3b7a8e-0000-4000-8000-000000000002", "body": "ok",
          "created_at": "2026-12-08T09:31:00+00:00", "edited_at": "2026-12-08T09:32:00.5+00:00", "author": null},
         {"id": 14, "expense_id": 345, "author_id": "5f3b7a8e-0000-4000-8000-000000000003", "body": "x",
          "created_at": "2026-12-08T09:31:00Z", "edited_at": null, "author": {"full_name": null, "username": null}}]
        """
        let rows = try decode([ExpenseComment].self, json)
        #expect(rows.map(\.id) == [12, 13, 14])
        #expect(rows[0].expenseID == 345)
        #expect(rows[0].editedAt == nil)
        #expect(CommentsLogic.authorName(rows[0].author) == "Ana")
        #expect(rows[1].editedAt != nil)
        #expect(rows[1].author == nil)
        #expect(CommentsLogic.authorName(rows[1].author) == "Deleted user")
        #expect(CommentsLogic.authorName(rows[2].author) == "Unknown member")
    }

    @Test func decodesExpenseCommentCounts() throws {
        func row(_ extra: String) -> String {
            """
            {"id": 7, "paid_by": null, "created_by": null, "description": "Ramen", "amount": "12.50", "currency": "USD",
             "category": "food", "receipt_path": null, "created_at": "2026-12-08T09:30:15+00:00",
             "exchange_rate_to_usd": "1" \(extra)}
            """
        }
        #expect(try decode(GroupDetailAPI.ExpenseRow.self, row(", \"expense_comments\": [{\"count\": 2}]")).commentCount == 2)
        #expect(try decode(GroupDetailAPI.ExpenseRow.self, row(", \"expense_comments\": []")).commentCount == 0)
        #expect(try decode(GroupDetailAPI.ExpenseRow.self, row("")).commentCount == 0)
    }

    @Test("an expense brings its splits, with exact amounts")
    func decodesExpenseSplits() throws {
        func shares(_ splits: String) throws -> [ExpenseShare] {
            try decode(GroupDetailAPI.ExpenseRow.self, """
                {"id": 7, "paid_by": null, "description": "Ramen", "amount": "0.30", "currency": "USD",
                 "created_at": "2026-12-08T09:30:15+00:00" \(splits)}
                """).shares
        }
        let user = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        #expect(try shares(", \"expense_splits\": [{\"user_id\": \"\(user)\", \"amount_owed\": \"0.10\"}, {\"user_id\": null, \"amount_owed\": \"0.20\"}]")
            == [ExpenseShare(expenseID: 7, userID: user, amount: Decimal(string: "0.10")!)])
        #expect(try shares(", \"expense_splits\": []").isEmpty)
        #expect(try shares("").isEmpty)
    }

    @Test func decodesNotificationRowsLeniently() throws {
        struct Row: Decodable { let kind: String?; let params: NotificationsAPI.Item.Params? }
        let comment = try decode(Row.self, """
            {"kind": "comment", "params": {"sender": "Ana Lopez", "sender_id": "x", "expense_id": 345, "comment_id": 12,
             "description": "Ramen", "group_id": "g", "group_name": "Trip", "preview": "hi…"}}
            """)
        #expect(comment.kind == "comment")
        #expect(comment.params == .init(senderPresent: true, sender: "Ana Lopez", description: "Ramen", preview: "hi…", groupName: "Trip", expenseID: 345, groupID: "g"))
        let nullSender = try decode(Row.self, #"{"kind": "comment", "params": {"sender": null, "description": "R", "preview": "p"}}"#)
        #expect(nullSender.params?.sender == nil && nullSender.params?.senderPresent == true)
        let noSender = try decode(Row.self, #"{"kind": "comment", "params": {"description": "R", "preview": "p"}}"#)
        #expect(noSender.params?.sender == nil && noSender.params?.senderPresent == false)
        let old = try decode(Row.self, #"{"kind": null, "params": null}"#)
        #expect(old.kind == nil && old.params == nil)
        let weird = try decode(Row.self, #"{"kind": "comment", "params": {"description": 5, "preview": ["a"]}}"#)
        #expect(weird.params?.description == nil && weird.params?.preview == nil)
        let notObject = try decode(Row.self, #"{"kind": "comment", "params": [1, 2]}"#)
        #expect(notObject.params?.description == nil)
    }
}
