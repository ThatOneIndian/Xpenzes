import Foundation
import Supabase
import Testing
@testable import Xpenzes

/// specs/group-chat.md: body validation (rule 2), paging merge (7), day separators, name runs,
/// badge text (9), GC429 mapping (4), offline retry decisions (3), author names (16).
@Suite("Group chat logic")
struct ChatTests {
    static let group = UUID()
    static let ana = UUID(), ben = UUID()
    static var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    static func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    static func msg(_ id: Int, by author: UUID = ana, at date: Date = date(2026, 12, 8), body: String = "hi",
                    name: String? = nil, edited: Bool = false, deleted: Bool = false) -> ChatMessage {
        ChatMessage(id: id, groupID: group, authorID: author, authorName: name, body: deleted ? "" : body, createdAt: date,
                    editedAt: edited ? date : nil, deletedAt: deleted ? date : nil)
    }

    // MARK: Validation

    @Test func emptyAndWhitespaceOnlyAreInvalid() {
        #expect(!ChatLogic.isValid(""))
        #expect(!ChatLogic.isValid("  \n\t "))
        #expect(!ChatLogic.isValid("\u{3000}\u{200B}\u{FEFF}\u{2060}"))
    }

    @Test func boundaries() {
        #expect(ChatLogic.isValid("a"))
        #expect(ChatLogic.isValid(String(repeating: "a", count: 2000)))
        #expect(!ChatLogic.isValid(String(repeating: "a", count: 2001)))
        #expect(ChatLogic.isTooLong(String(repeating: "a", count: 2001)))
        #expect(!ChatLogic.isTooLong(String(repeating: "a", count: 2000)))
    }

    @Test func trimmingHappensBeforeCounting() {
        #expect(ChatLogic.isValid("\u{3000}" + String(repeating: "a", count: 2000) + "\u{200B}"))
        #expect(ChatLogic.length("\u{3000}ab\u{200B}") == 2)
    }

    @Test func innerNewlinesAndSpacesAreKept() {
        #expect(ChatLogic.trimmed("\n a\n\n b \n") == "a\n\n b")
    }

    @Test func emojiCountAsCodePoints() {
        // Family emoji = 5 scalars (3 people + 2 joiners) but one Character.
        let family = "👨‍👩‍👧"
        #expect(family.count == 1 && family.unicodeScalars.count == 5)
        #expect(ChatLogic.length(family) == 5)
        #expect(ChatLogic.isValid(String(repeating: "😀", count: 2000)))
        #expect(!ChatLogic.isValid(String(repeating: "😀", count: 2001)))
        #expect(ChatLogic.isValid(String(repeating: family, count: 400)))
        #expect(!ChatLogic.isValid(String(repeating: family, count: 401)))
    }

    @Test func usesTheCommentsTrimSet() {
        #expect(ChatLogic.trimmed("\u{85}x\u{A0}") == CommentsLogic.trimmed("\u{85}x\u{A0}"))
    }

    // MARK: Merge

    @Test func pageIsReversedForDisplay() {
        let page = [Self.msg(3, at: Self.date(2026, 12, 8, 12, 3)), Self.msg(2, at: Self.date(2026, 12, 8, 12, 2)), Self.msg(1, at: Self.date(2026, 12, 8, 12, 1))]
        #expect(ChatLogic.displayOrder(page: page).map(\.id) == [1, 2, 3])
    }

    @Test func prependsOlderPage() {
        let shown = [Self.msg(3, at: Self.date(2026, 12, 8, 12, 3)), Self.msg(4, at: Self.date(2026, 12, 8, 12, 4))]
        let older = [Self.msg(2, at: Self.date(2026, 12, 8, 12, 2)), Self.msg(1, at: Self.date(2026, 12, 8, 12, 1))]
        #expect(ChatLogic.merge(shown, older).map(\.id) == [1, 2, 3, 4])
    }

    @Test func dedupesByIdIncomingWins() {
        let a = Self.msg(1, body: "old")
        let b = Self.msg(1, body: "new", edited: true)
        let merged = ChatLogic.merge([a], [b])
        #expect(merged.count == 1 && merged[0].body == "new" && merged[0].editedAt != nil)
    }

    @Test func ordersByCreatedAtThenId() {
        let t = Self.date(2026, 12, 8)
        #expect(ChatLogic.merge([Self.msg(9, at: t)], [Self.msg(5, at: t), Self.msg(7, at: t.addingTimeInterval(-1))]).map(\.id) == [7, 5, 9])
    }

    @Test func keepsKnownAuthorNameWhenUpdateHasNone() {
        let merged = ChatLogic.merge([Self.msg(1, name: "Ana Lee")], [Self.msg(1, body: "edited", edited: true)])
        #expect(merged[0].authorName == "Ana Lee")
    }

    @Test func softDeleteAppliesAndKeepsAuthor() {
        let merged = ChatLogic.merge([Self.msg(1, body: "secret")], [Self.msg(1, deleted: true)])
        #expect(merged[0].isDeleted && merged[0].body == "" && merged[0].authorID == Self.ana)
    }

    @Test func hasMoreOnlyForFullPages() {
        #expect(ChatLogic.hasMore(afterPageOf: 50))
        #expect(!ChatLogic.hasMore(afterPageOf: 49))
        #expect(!ChatLogic.hasMore(afterPageOf: 0))
    }

    // MARK: Days

    @Test func dayIDs() {
        #expect(ChatLogic.dayID(Self.date(2026, 12, 8, 23, 59), calendar: Self.utc) == "2026-12-08")
        #expect(ChatLogic.dayID(Self.date(2026, 1, 2, 0, 0), calendar: Self.utc) == "2026-01-02")
    }

    @Test func dayIDUsesTheLocalCalendar() {
        var tokyo = Calendar(identifier: .gregorian); tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // 20:00 UTC on Dec 8 is already Dec 9 in Tokyo.
        #expect(ChatLogic.dayID(Self.date(2026, 12, 8, 20), calendar: tokyo) == "2026-12-09")
    }

    @Test func labelsTodayYesterdayAndOlder() {
        let now = Self.date(2026, 12, 8, 15)
        let en = Locale(identifier: "en")
        #expect(ChatLogic.dayLabel(Self.date(2026, 12, 8, 1), now: now, calendar: Self.utc, locale: en) == "Today")
        #expect(ChatLogic.dayLabel(Self.date(2026, 12, 7, 23), now: now, calendar: Self.utc, locale: en) == "Yesterday")
        #expect(ChatLogic.dayLabel(Self.date(2026, 12, 1), now: now, calendar: Self.utc, locale: en) == "Dec 1, 2026")
    }

    @Test func olderLabelFollowsTheAppLocale() {
        let now = Self.date(2026, 12, 8, 15)
        let ja = ChatLogic.dayLabel(Self.date(2026, 12, 1), now: now, calendar: Self.utc, locale: Locale(identifier: "ja"))
        #expect(ja == "2026年12月1日")
        let jaSpec = ChatLogic.dayLabel(Self.date(2026, 12, 8, 1), now: Self.date(2026, 12, 20), calendar: Self.utc,
                                        locale: Locale(identifier: "ja"))
        #expect(jaSpec == "2026年12月8日")
        let enSpec = ChatLogic.dayLabel(Self.date(2026, 12, 8, 1), now: Self.date(2026, 12, 20), calendar: Self.utc,
                                        locale: Locale(identifier: "en"))
        #expect(enSpec == "Dec 8, 2026")
    }

    @Test func timeFollowsTheAppLocale() {
        let d = Self.date(2026, 12, 8, 14, 5)
        #expect(ChatLogic.timeText(d, calendar: Self.utc, locale: Locale(identifier: "en_US")).contains("2:05"))
        #expect(ChatLogic.timeText(d, calendar: Self.utc, locale: Locale(identifier: "ja")) == "14:05")
    }

    // MARK: Rows

    @Test func separatorsAndNameRuns() {
        let day1 = Self.date(2026, 12, 7, 10), day2 = Self.date(2026, 12, 8, 10)
        let messages = [
            Self.msg(1, by: Self.ana, at: day1),
            Self.msg(2, by: Self.ana, at: day1.addingTimeInterval(60)),
            Self.msg(3, by: Self.ben, at: day1.addingTimeInterval(120)),
            Self.msg(4, by: Self.ben, at: day2),          // same author, new day: name again
            Self.msg(5, by: Self.ben, at: day2.addingTimeInterval(60)),
            Self.msg(6, by: Self.ana, at: day2.addingTimeInterval(120)),
        ]
        let rows = ChatLogic.rows(messages: messages, pending: [], me: Self.ana, now: Self.date(2026, 12, 8, 15), calendar: Self.utc)
        #expect(rows.map(\.id) == ["chat_day_separator_2026-12-07", "chat_message_row_1", "chat_message_row_2", "chat_message_row_3",
                                   "chat_day_separator_2026-12-08", "chat_message_row_4", "chat_message_row_5", "chat_message_row_6"])
        func showName(_ id: String) -> Bool? {
            if case .message(_, _, let show)? = rows.first(where: { $0.id == id })?.kind { return show }
            return nil
        }
        #expect(showName("chat_message_row_1") == false)   // own
        #expect(showName("chat_message_row_3") == true)
        #expect(showName("chat_message_row_4") == true)
        #expect(showName("chat_message_row_5") == false)
        if case .separator(let label)? = rows.first?.kind { #expect(label == "Yesterday") }
    }

    @Test func nameRepeatsAfterAnotherAuthorInBetween() {
        let t = Self.date(2026, 12, 8)
        let rows = ChatLogic.rows(messages: [Self.msg(1, by: Self.ben, at: t), Self.msg(2, by: Self.ana, at: t.addingTimeInterval(1)),
                                             Self.msg(3, by: Self.ben, at: t.addingTimeInterval(2))], pending: [], me: Self.ana, calendar: Self.utc)
        let shows = rows.compactMap { row -> Bool? in if case .message(_, _, let s) = row.kind { s } else { nil } }
        #expect(shows == [true, false, true])
    }

    @Test func pendingRowsComeLastWithLocalIDs() {
        let item = PendingMessage(localID: UUID(), body: "x")
        let rows = ChatLogic.rows(messages: [Self.msg(1)], pending: [item], me: Self.ana, calendar: Self.utc)
        #expect(rows.last?.id == "chat_message_row_local_\(item.localID.uuidString.lowercased())")
    }

    // MARK: Names

    @Test func authorNames() {
        #expect(ChatLogic.displayName("Ben Carter") == "Ben")
        #expect(ChatLogic.displayName(nil) == "Deleted user")
        #expect(ChatLogic.displayName("Deleted user") == "Deleted user")
        #expect(ChatLogic.displayName("") == "Unknown member")
        #expect(ChatLogic.displayName("   ") == "Unknown member")
        #expect(ChatLogic.displayName("Deleted User") == "Deleted")   // only the exact text is special
    }

    // MARK: Badges

    @Test func badgeText() {
        #expect(ChatLogic.badgeText(0) == nil)
        #expect(ChatLogic.badgeText(-1) == nil)
        #expect(ChatLogic.badgeText(1) == "1")
        #expect(ChatLogic.badgeText(99) == "99")
        #expect(ChatLogic.badgeText(100) == "99+")
    }

    @Test func badgeAccessibilityLabelUsesTheRealCount() {
        #expect(L10n.unreadMessages(1) == "1 unread message")
        #expect(L10n.unreadMessages(5) == "5 unread messages")
        #expect(L10n.unreadMessages(100) == "100 unread messages")
    }

    // MARK: Errors and retry queue

    @Test func mapsGC429() {
        #expect(ChatLogic.sendFailure(from: PostgrestError(code: "GC429", message: "You're sending messages too fast")) == .rateLimited)
        #expect(ChatLogic.sendFailure(from: PostgrestError(code: "42501", message: "nope")) == .other)
        #expect(ChatLogic.sendFailure(from: URLError(.notConnectedToInternet)) == .other)
    }

    @Test func autoRetryPicksFailedInOrderOnceAndNeverRateLimited() {
        let a = PendingMessage(localID: UUID(), body: "a", status: .failed(rateLimited: false))
        let b = PendingMessage(localID: UUID(), body: "b", status: .failed(rateLimited: true))
        let c = PendingMessage(localID: UUID(), body: "c", status: .sending)
        let d = PendingMessage(localID: UUID(), body: "d", status: .failed(rateLimited: false))
        var e = PendingMessage(localID: UUID(), body: "e", status: .failed(rateLimited: false)); e.autoRetried = true
        #expect(ChatLogic.autoRetryIDs([a, b, c, d, e]) == [a.localID, d.localID])
    }
}
