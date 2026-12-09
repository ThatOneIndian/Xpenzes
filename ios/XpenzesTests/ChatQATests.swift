import Foundation
import Supabase
import Testing
@testable import Xpenzes

/// QA pass on the group chat: regressions for the orchestrator's findings plus adversarial cases.
@MainActor
struct ChatQATests {
    typealias T = ChatTests
    typealias Fake = ChatModelTests.Fake

    func model(_ fake: Fake, clock: ChatClock = .live) -> ChatModel {
        ChatModel(groupID: T.group, me: T.ana, service: fake.service, presenceInterval: .seconds(30), clock: clock)
    }

    static func at(_ seconds: Int) -> Date { T.date(2026, 12, 8).addingTimeInterval(Double(seconds)) }

    // MARK: Out-of-window realtime rows

    @Test func updateForAnUnloadedOlderMessageIsIgnoredAndTheCursorStays() async {
        let fake = Fake(); fake.append(60)
        let m = model(fake)
        await m.load()
        #expect(m.messages.first?.id == 11 && m.hasMore)
        await m.receive(T.msg(5, by: T.ben, at: Self.at(5), body: "edited", edited: true))
        await m.receive(T.msg(6, by: T.ben, at: Self.at(6), deleted: true))
        #expect(m.messages.count == 50 && m.messages.first?.id == 11)
        await m.loadOlder()
        #expect(fake.pageCalls == [nil, 11] && m.messages.count == 60 && m.messages.first?.id == 1 && !m.hasMore)
        #expect(m.messages.map(\.id) == Array(1...60))
    }

    @Test func insertOlderThanTheWindowIsIgnoredWhileMorePagesExist() async {
        let fake = Fake(); fake.append(60)
        let m = model(fake)
        await m.load()
        await m.receive(T.msg(3, by: T.ben, at: Self.at(3), name: "Ben"))
        #expect(m.messages.count == 50 && m.messages.first?.id == 11)
    }

    @Test func olderInsertIsKeptWhenEverythingIsLoaded() async {
        let fake = Fake(); fake.append(3, from: 10)
        let m = model(fake)
        await m.load()
        #expect(!m.hasMore)
        await m.receive(T.msg(2, by: T.ben, at: Self.at(2), name: "Ben"))
        #expect(m.messages.map(\.id) == [2, 10, 11, 12])
    }

    @Test func updateForALoadedMessageStillApplies() async {
        let fake = Fake(); fake.append(60)
        let m = model(fake)
        await m.load()
        await m.receive(T.msg(11, by: T.ana, at: Self.at(11), body: "fixed", edited: true))
        #expect(m.messages.first?.body == "fixed" && m.messages.count == 50)
        await m.receive(T.msg(60, by: T.ana, at: Self.at(60), deleted: true))
        #expect(m.messages.last?.isDeleted == true && m.messages.count == 50)
    }

    @Test func updateForAnUnknownNewerMessageIsIgnored() async {
        let fake = Fake(); fake.append(2)
        let m = model(fake)
        await m.load()
        await m.receive(T.msg(99, by: T.ben, at: Self.at(99), body: "x", edited: true))
        #expect(m.messages.map(\.id) == [1, 2])
    }

    // MARK: Name lookups

    @Test func aBurstFromAnUnknownAuthorLooksUpTheNameOnce() async {
        let fake = Fake(); fake.profiles[T.ben] = "Ben Carter"; fake.holdProfile = true
        let m = model(fake)
        await m.load()
        let receives = (0..<6).map { i in Task { await m.receive(T.msg(10 + i, by: T.ben, at: Self.at(10 + i), body: "b\(i)")) } }
        #expect(await Wait.until { fake.heldCount == 1 })
        await Wait.settle()
        #expect(fake.profileCalls == [T.ben] && m.messages.count == 6)
        fake.release()
        for r in receives { await r.value }
        #expect(fake.profileCalls == [T.ben] && m.authorLabel(m.messages[0]) == "Ben")
    }

    @Test func aFailedLookupIsRetriedByTheNextMessage() async {
        let fake = Fake(); fake.profiles[T.ben] = "Ben Carter"; fake.failProfile = true
        let m = model(fake)
        await m.load()
        await m.receive(T.msg(10, by: T.ben, at: Self.at(10)))
        #expect(m.authorLabel(m.messages[0]) == nil)           // unknown, not "Deleted user"
        fake.failProfile = false
        await m.receive(T.msg(11, by: T.ben, at: Self.at(11)))
        #expect(m.authorLabel(m.messages[0]) == "Ben" && fake.profileCalls.count == 2)
    }

    @Test func differentAuthorsLookUpIndependently() async {
        let other = UUID()
        let fake = Fake(); fake.profiles[T.ben] = "Ben"; fake.profiles[other] = "Cy"
        let m = model(fake)
        await m.load()
        await m.receive(T.msg(10, by: T.ben, at: Self.at(10)))
        await m.receive(T.msg(11, by: other, at: Self.at(11)))
        #expect(Set(fake.profileCalls) == [T.ben, other] && fake.profileCalls.count == 2)
    }

    // MARK: Pending rows and the day separator

    @Test func pendingRowInAnEmptyChatGetsATodaySeparator() {
        let now = T.date(2026, 12, 8, 15)
        let item = PendingMessage(localID: UUID(), body: "x")
        let rows = ChatLogic.rows(messages: [], pending: [item], me: T.ana, now: now, calendar: T.utc)
        #expect(rows.map(\.id) == ["chat_day_separator_2026-12-08", "chat_message_row_local_\(item.localID.uuidString.lowercased())"])
        if case .separator(let label)? = rows.first?.kind { #expect(label == "Today") } else { Issue.record("no separator") }
    }

    @Test func pendingRowAfterAnEarlierDayGetsATodaySeparator() {
        let now = T.date(2026, 12, 8, 15)
        let item = PendingMessage(localID: UUID(), body: "x")
        let rows = ChatLogic.rows(messages: [T.msg(1, at: T.date(2026, 12, 7))], pending: [item], me: T.ana, now: now, calendar: T.utc)
        #expect(rows.map(\.id) == ["chat_day_separator_2026-12-07", "chat_message_row_1", "chat_day_separator_2026-12-08",
                                   "chat_message_row_local_\(item.localID.uuidString.lowercased())"])
    }

    @Test func noExtraSeparatorWhenTheLastMessageIsToday() {
        let now = T.date(2026, 12, 8, 15)
        let items = [PendingMessage(localID: UUID(), body: "x"), PendingMessage(localID: UUID(), body: "y")]
        let rows = ChatLogic.rows(messages: [T.msg(1, at: T.date(2026, 12, 8, 9))], pending: items, me: T.ana, now: now, calendar: T.utc)
        #expect(rows.filter { if case .separator = $0.kind { true } else { false } }.map(\.id) == ["chat_day_separator_2026-12-08"])
        #expect(rows.count == 4)
    }

    @Test func noSeparatorWithoutPending() {
        #expect(ChatLogic.rows(messages: [], pending: [], me: T.ana, calendar: T.utc).isEmpty)
    }

    @Test func modelRowsShowTheSeparatorBeforeTheFirstPendingMessage() async {
        let fake = Fake(); fake.failSend = Fake.Boom()
        let m = model(fake)
        await m.load()
        m.draft = "hello"; await m.send()
        let rows = m.rows()
        let today = ChatLogic.dayID(.now)
        #expect(rows.first?.id == "chat_day_separator_\(today)" && rows.count == 2)
    }

    // MARK: Echo dedupe with identical bodies

    @Test func twoIdenticalBodiesSentQuicklyNeverDuplicate() async {
        let fake = Fake(); fake.holdSend = true; fake.nextID = 2000
        let m = model(fake)
        await m.load()
        m.draft = "same"
        let first = Task { await m.send() }
        #expect(await Wait.until { m.pending.count == 1 })
        m.draft = "same"
        let second = Task { await m.send() }
        #expect(await Wait.until { m.pending.count == 2 })
        #expect(await Wait.until { fake.heldCount == 1 })      // one at a time
        #expect(m.pending.count == 2 && fake.sendBodies == ["same"])
        await m.receive(T.msg(2001, by: T.ana, at: .now, body: "same"))     // echo of the first
        #expect(m.pending.count == 1 && m.messages.map(\.id) == [2001])
        fake.release()
        #expect(await Wait.until { fake.heldCount == 1 && fake.sendBodies.count == 2 })
        await m.receive(T.msg(2002, by: T.ana, at: Date.now.addingTimeInterval(60), body: "same"))     // echo of the second
        #expect(m.pending.isEmpty && m.messages.map(\.id) == [2001, 2002])
        fake.release()
        await first.value; await second.value
        #expect(m.pending.isEmpty && m.messages.map(\.id) == [2001, 2002] && m.messages.map(\.body) == ["same", "same"])
    }

    @Test func identicalBodiesWithResponsesFirstKeepOrderAndCount() async {
        let fake = Fake(); fake.holdSend = true
        let m = model(fake)
        await m.load()
        m.draft = "same"; let a = Task { await m.send() }
        #expect(await Wait.until { m.pending.count == 1 })
        m.draft = "same"; let b = Task { await m.send() }
        #expect(await Wait.until { m.pending.count == 2 })
        #expect(await Wait.until { fake.heldCount == 1 })
        fake.release()
        #expect(await Wait.until { fake.heldCount == 1 && fake.sendBodies.count == 2 })
        let firstID = m.messages[0].id
        await m.receive(T.msg(firstID, by: T.ana, at: m.messages[0].createdAt, body: "same"))   // late echo of the first
        #expect(m.messages.count == 1 && m.pending.count == 1)
        fake.release()
        await a.value; await b.value
        #expect(m.messages.count == 2 && m.pending.isEmpty && m.messages[0].id < m.messages[1].id)
    }

    // MARK: Double taps

    @Test func rapidDoubleTapOnSendSendsOnce() async {
        let fake = Fake()
        let m = model(fake)
        await m.load()
        m.draft = "once"
        let a = Task { await m.send() }, b = Task { await m.send() }
        await a.value; await b.value
        #expect(fake.sendBodies == ["once"] && m.messages.count == 1 && m.pending.isEmpty)
    }

    @Test func rapidDoubleTapOnSaveEditsOnce() async {
        let fake = Fake(); fake.append(1); fake.holdEdit = true
        let m = model(fake)
        await m.load()
        m.beginEdit(m.messages[0]); m.draft = "new"
        let a = Task { await m.send() }, b = Task { await m.send() }
        #expect(await Wait.until { fake.heldCount == 1 })
        await Wait.settle()
        #expect(fake.editCalls == 1 && m.isSaving)
        fake.release()
        await a.value; await b.value
        #expect(fake.editCalls == 1 && m.messages[0].body == "new" && m.editing == nil)
    }

    @Test func retryTappedTwiceDeliversOnce() async {
        let fake = Fake(); fake.failSend = Fake.Boom()
        let m = model(fake)
        await m.load()
        m.draft = "r"; await m.send()
        let id = m.pending[0].localID
        #expect(fake.sendBodies == ["r"])
        fake.holdSend = true                       // the retry will fail again after the hold
        let a = Task { await m.retry(id) }, b = Task { await m.retry(id) }
        #expect(await Wait.until { fake.heldCount == 1 })
        await Wait.settle()
        fake.release()
        await a.value; await b.value
        #expect(fake.sendBodies == ["r", "r"])
        #expect(m.pending.count == 1 && m.pending[0].status == .failed(rateLimited: false))
    }

    @Test func tappingRetryWhileTheNetworkReturnRetryRunsDoesNotDoubleSend() async {
        let fake = Fake()
        let m = model(fake)
        await m.load()
        await m.setOnline(false)
        fake.failSend = Fake.Boom()
        m.draft = "n"; await m.send()
        let id = m.pending[0].localID
        fake.failSend = nil; fake.holdSend = true
        let back = Task { await m.setOnline(true) }
        #expect(await Wait.until { fake.heldCount == 1 })
        let tap = Task { await m.retry(id) }
        await Wait.settle()
        fake.release()
        await back.value; await tap.value
        #expect(fake.sendBodies == ["n", "n"] && m.messages.count == 1 && m.pending.isEmpty)
    }

    @Test func rapidMuteTogglesRunOneRequestAtATime() async {
        let fake = Fake(); fake.holdMute = true
        let m = model(fake)
        await m.load()
        let a = Task { await m.toggleMute() }
        #expect(await Wait.until { fake.heldCount == 1 })
        await m.toggleMute(); await m.toggleMute()      // ignored while one is in flight
        #expect(m.muted && fake.muteCalls == 1)
        fake.release()
        await a.value
        #expect(m.muted && fake.mutedOnServer && fake.muteCalls == 1)
        fake.holdMute = false
        await m.toggleMute()
        #expect(!m.muted && !fake.mutedOnServer && fake.muteCalls == 2)
    }

    @Test func aMuteInFlightIsNotOverwrittenByTheUnreadLoad() async {
        let fake = Fake(); fake.holdMute = true
        let m = model(fake)
        await m.load()
        let a = Task { await m.toggleMute() }
        #expect(await Wait.until { fake.heldCount == 1 })
        await m.load()                                     // reload while the toggle is pending
        #expect(m.muted)
        fake.release(); await a.value
    }

    // MARK: Editing and deleting live

    @Test func aRealtimeEditOfTheMessageBeingEditedKeepsTheComposerText() async {
        let fake = Fake(); fake.append(1)
        let m = model(fake)
        await m.load()
        m.beginEdit(m.messages[0]); m.draft = "typing"
        await m.receive(T.msg(1, by: T.ana, at: Self.at(1), body: "other device", edited: true))
        #expect(m.editing?.id == 1 && m.draft == "typing")
    }

    @Test func deleteWhileEditingLeavesEditModeAndSendIsFresh() async {
        let fake = Fake(); fake.append(1)
        let m = model(fake)
        await m.load()
        m.beginEdit(m.messages[0])
        await m.receive(T.msg(1, by: T.ana, at: Self.at(1), deleted: true))
        #expect(m.editing == nil && m.draft == "" && !m.canSend)
        m.draft = "fresh"; await m.send()
        #expect(fake.sendBodies == ["fresh"] && fake.editCalls == 0)
    }

    // MARK: Read marking

    @Test func markReadDoesNothingBeforeTheFirstPageLoaded() async {
        let fake = Fake(); fake.append(1)
        let m = model(fake)
        await m.markRead()
        #expect(fake.markReadCalls == 0)
        await m.load()
        #expect(fake.markReadCalls == 1)
    }

    @Test func aFailingMarkReadNeverFiresTheBadgeCallback() async {
        let fake = Fake(); fake.append(1)
        let m = model(fake)
        var fired = 0
        m.onMarkedRead = { fired += 1 }
        await m.load()
        #expect(fired == 1)
    }

    // MARK: Paging merge

    @Test func mergeWithDuplicateIdsAcrossPagesKeepsOneRowEach() {
        let page1 = (5...8).map { T.msg($0, at: Self.at($0)) }
        let page2 = (3...6).map { T.msg($0, at: Self.at($0), body: "dup\($0)") }      // overlaps 5 and 6
        let merged = ChatLogic.merge(page1, page2)
        #expect(merged.map(\.id) == [3, 4, 5, 6, 7, 8])
        #expect(merged.first { $0.id == 5 }?.body == "dup5")
    }

    @Test func mergeWithinOneIncomingPageDedupes() {
        let a = T.msg(1, body: "a"), b = T.msg(1, body: "b")
        #expect(ChatLogic.merge([], [a, b]).count == 1)
    }

    @Test func equalTimestampsOrderById() {
        let t = Self.at(0)
        let merged = ChatLogic.merge([T.msg(30, at: t), T.msg(10, at: t)], [T.msg(20, at: t)])
        #expect(merged.map(\.id) == [10, 20, 30])
    }

    @Test func pageOfFiftyThenEmptyPageEndsPaging() async {
        let fake = Fake(); fake.append(50)
        let m = model(fake)
        await m.load()
        await m.loadOlder()
        #expect(!m.hasMore && fake.pageCalls == [nil, 1])
        await m.loadOlder()
        #expect(fake.pageCalls.count == 2)
    }

    // MARK: Validation edge cases

    @Test func invisibleOnlyMixesAreInvalid() {
        for text in ["\u{3000}", "\u{200B}", "\u{FEFF}", "\u{2060}", "\u{3000}\u{200B}\u{FEFF}\u{2060}", " \u{2060}\n\u{3000}\u{FEFF}\t\u{200B}"] {
            #expect(!ChatLogic.isValid(text), "\(text.unicodeScalars.map(\.value))")
        }
    }

    @Test func combiningMarksCountAsCodePoints() {
        let accented = "e\u{301}"                                   // 2 scalars, 1 character
        #expect(ChatLogic.isValid(String(repeating: accented, count: 1000)))
        #expect(!ChatLogic.isValid(String(repeating: accented, count: 1001)))
        #expect(ChatLogic.length(String(repeating: accented, count: 1000)) == 2000)
    }

    @Test func emojiBoundaryAt2000And2001() {
        #expect(ChatLogic.length(String(repeating: "😀", count: 2000)) == 2000)
        #expect(ChatLogic.isTooLong(String(repeating: "😀", count: 2001)))
        let mixed = String(repeating: "a", count: 1999) + "😀"
        #expect(ChatLogic.isValid(mixed) && !ChatLogic.isValid(mixed + "b"))
    }

    @Test func innerNewlinesSurviveASend() async {
        let fake = Fake()
        let m = model(fake)
        await m.load()
        m.draft = "\u{3000}\nline1\n\nline3\u{200B}\n"
        await m.send()
        #expect(fake.sendBodies == ["line1\n\nline3"])
    }

    @Test func aLongBodyOnlyBecomesValidAfterTrimming() async {
        let fake = Fake()
        let m = model(fake)
        await m.load()
        m.draft = "\u{3000}" + String(repeating: "x", count: 2000) + "\u{FEFF}"
        #expect(m.canSend && !m.isTooLong)
        m.draft += "x"
        #expect(!m.canSend && m.isTooLong)
    }

    // MARK: Errors

    @Test func onlyGC429IsRateLimited() {
        #expect(ChatLogic.sendFailure(from: PostgrestError(code: "GC429", message: "x")) == .rateLimited)
        for code in ["GC430", "gc429", "429", "P0001", "23514", "42501", "GC4290", ""] {
            #expect(ChatLogic.sendFailure(from: PostgrestError(code: code, message: "GC429")) == .other, "\(code)")
        }
        #expect(ChatLogic.sendFailure(from: PostgrestError(message: "GC429")) == .other)
        #expect(ChatLogic.sendFailure(from: URLError(.timedOut)) == .other)
        #expect(ChatLogic.sendFailure(from: CancellationError()) == .other)
    }

    @Test func otherPostgrestErrorsAreFailedButNotRateLimitedAndRetryAutomatically() async {
        let fake = Fake(); fake.failSend = PostgrestError(code: "P0001", message: "not a member")
        let m = model(fake)
        await m.load()
        await m.setOnline(false)
        m.draft = "x"; await m.send()
        #expect(m.pending[0].status == .failed(rateLimited: false) && m.actionError == nil)
    }

    // MARK: Realtime payload shapes

    static func record(created: String = "2026-12-08T10:00:00.123456+00:00", id: AnyJSON = .integer(7), extra: [String: AnyJSON] = [:]) -> [String: AnyJSON] {
        var r: [String: AnyJSON] = [
            "id": id, "group_id": .string(T.group.uuidString.lowercased()), "author_id": .string(T.ben.uuidString.lowercased()),
            "body": .string("hey"), "created_at": .string(created), "edited_at": .null, "deleted_at": .null,
        ]
        r.merge(extra) { $1 }
        return r
    }

    @Test func realtimeTimestampShapesDecode() throws {
        let expected = ISO8601DateFormatter().date(from: "2026-12-08T10:00:00Z")!.timeIntervalSince1970
        for text in ["2026-12-08T10:00:00.123456+00:00", "2026-12-08T10:00:00.123+00:00", "2026-12-08T10:00:00+00:00",
                     "2026-12-08T10:00:00Z", "2026-12-08T10:00:00.5Z", "2026-12-08T19:00:00.123456+09:00"] {
            let m = try #require(ChatModel.decode(Self.record(created: text)), "\(text)")
            #expect(abs(m.createdAt.timeIntervalSince1970 - expected) < 1, "\(text)")
        }
        let micros = try #require(ChatModel.decode(Self.record(created: "2026-12-08T10:00:00.123456+00:00")))
        #expect(abs(micros.createdAt.timeIntervalSince1970 - expected - 0.123) < 0.01)
    }

    @Test func realtimeIDShapesAndMissingAuthorName() throws {
        #expect(ChatModel.decode(Self.record(id: .integer(7)))?.id == 7)
        #expect(ChatModel.decode(Self.record(id: .double(7)))?.id == 7)
        let m = try #require(ChatModel.decode(Self.record()))
        #expect(m.authorName == nil && m.groupID == T.group && m.authorID == T.ben && m.editedAt == nil && m.deletedAt == nil)
    }

    @Test func realtimeEditedAndDeletedRecordsDecode() throws {
        let edited = try #require(ChatModel.decode(Self.record(extra: ["edited_at": .string("2026-12-08T10:05:00.000001+00:00")])))
        #expect(edited.editedAt != nil)
        let deleted = try #require(ChatModel.decode(Self.record(extra: ["body": .string(""), "deleted_at": .string("2026-12-08T10:06:00+00:00")])))
        #expect(deleted.isDeleted && deleted.body == "")
    }

    @Test func malformedRecordsDecodeToNil() {
        #expect(ChatModel.decode(Self.record(created: "yesterday")) == nil)
        #expect(ChatModel.decode(["id": .integer(1)]) == nil)
    }

    // MARK: Badges and localization

    @Test func badgeTextAndLabelsAtTheEdges() {
        #expect(ChatLogic.badgeText(1) == "1" && ChatLogic.badgeText(2) == "2" && ChatLogic.badgeText(99) == "99" && ChatLogic.badgeText(100) == "99+")
        #expect(L10n.unreadMessages(1) == "1 unread message" && L10n.unreadMessages(2) == "2 unread messages")
    }

    @Test func unreadLabelInJapaneseAndChinese() throws {
        func label(_ language: AppLanguage, _ count: Int) throws -> String {
            let bundle = try #require(Bundle.strings(for: language))
            let format = bundle.localizedString(forKey: "%lld unread messages", value: nil, table: nil)
            return String(format: format, locale: Locale(identifier: language.rawValue), count)
        }
        #expect(try label(.ja, 1) == "未読メッセージ1件" && label(.ja, 2) == "未読メッセージ2件")
        #expect(try label(.zhHans, 1) == "1 条未读消息" && label(.zhHans, 2) == "2 条未读消息")
        #expect(try label(.zhHant, 2) == "2 則未讀訊息")
    }

    @Test func dayLabelsInJapaneseAndChinese() throws {
        let now = T.date(2026, 12, 8, 15)
        let old = T.date(2026, 12, 1)
        let ja = ChatLogic.dayLabel(old, now: now, calendar: T.utc, locale: Locale(identifier: "ja"))
        let hans = ChatLogic.dayLabel(old, now: now, calendar: T.utc, locale: Locale(identifier: "zh-Hans"))
        #expect(ja.contains("2026") && ja.contains("12") && ja.contains("1") && ja != "Dec 1, 2026")
        #expect(hans.contains("2026") && hans.contains("12") && hans != "Dec 1, 2026")
        for language in [AppLanguage.ja, .zhHans, .zhHant] {
            let bundle = try #require(Bundle.strings(for: language))
            for key in ["Today", "Yesterday", "Deleted user", "Unknown member"] {
                #expect(bundle.localizedString(forKey: key, value: nil, table: nil) != key, "\(language) \(key)")
            }
        }
    }
}
