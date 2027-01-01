import Foundation
import Supabase
import Testing
@testable import Xpenzes

/// The real ChatModel driven through a fake service (specs/group-chat.md rules 3, 4, 5, 6, 7, 8, 10, 12, 13).
@MainActor
struct ChatModelTests {
    typealias T = ChatTests

    final class Fake: @unchecked Sendable {
        struct Boom: Error {}
        private let lock = NSLock()
        /// Server rows (any order).
        var server: [ChatMessage] = []
        var nextID = 1000
        var failPage = false, failSend: Error?, failEdit = false, refuseEdit = false, failDelete = false, failMute = false
        var holdOlderPage = false, holdSend = false, holdProfile = false, holdEdit = false, holdMute = false
        var failProfile = false
        /// The group is gone: every chat call answers like the server does.
        var gone = false
        /// ... because it was deleted, not because I left.
        var inDeletedList = false
        private func check() throws { if gone { throw ChatModelTests.noAccess } }
        var mutedOnServer = false
        private(set) var pageCalls: [Int?] = []
        private(set) var sendBodies: [String] = []
        private(set) var sendMentions: [[UUID]] = []
        private(set) var markReadCalls = 0
        private var _openCalls: [Bool] = [], _profileCalls: [UUID] = [], _muteCalls = 0, _editCalls = 0
        var openCalls: [Bool] { lock.lock(); defer { lock.unlock() }; return _openCalls }
        var profileCalls: [UUID] { lock.lock(); defer { lock.unlock() }; return _profileCalls }
        var muteCalls: Int { lock.lock(); defer { lock.unlock() }; return _muteCalls }
        var editCalls: Int { lock.lock(); defer { lock.unlock() }; return _editCalls }
        private func note(_ change: () -> Void) { lock.lock(); change(); lock.unlock() }
        var profiles: [UUID: String] = [:]
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func release() { lock.lock(); let w = waiters; waiters = []; lock.unlock(); w.forEach { $0.resume() } }
        private func hold() async { await withCheckedContinuation { c in lock.lock(); waiters.append(c); lock.unlock() } }
        var heldCount: Int { lock.lock(); defer { lock.unlock() }; return waiters.count }

        func append(_ count: Int, by author: UUID = T.ana, from start: Int = 1) {
            for i in start..<(start + count) {
                server.append(T.msg(i, by: author, at: T.date(2026, 12, 8).addingTimeInterval(Double(i)), body: "m\(i)", name: "Ana Lee"))
            }
        }

        var service: ChatService {
            ChatService(
                page: { [self] _, before, limit in
                    pageCalls.append(before)
                    if before != nil && holdOlderPage { await hold() }
                    if failPage { throw Boom() }
                    try check()
                    var rows = server.sorted { ChatLogic.areInOrder($1, $0) }
                    if let before, let anchor = server.first(where: { $0.id == before }) {
                        rows = rows.filter { ChatLogic.areInOrder($0, anchor) }
                    }
                    return Array(rows.prefix(limit))
                },
                send: { [self] _, body, mentions in
                    sendMentions.append(mentions)
                    sendBodies.append(body)
                    if holdSend { await hold() }
                    if let failSend { throw failSend }
                    try check()
                    nextID += 1
                    let m = T.msg(nextID, by: T.ana, at: .now, body: body)
                    server.append(m)
                    return m
                },
                edit: { [self] id, body, _ in
                    note { _editCalls += 1 }
                    if holdEdit { await hold() }
                    if failEdit { throw Boom() }
                    if refuseEdit { throw PostgrestError(code: "OC422", message: "offensive") }
                    let old = server.first { $0.id == id }!
                    return ChatMessage(id: id, groupID: T.group, authorID: old.authorID, body: body, createdAt: old.createdAt, editedAt: .now, deletedAt: nil)
                },
                delete: { [self] id in
                    if failDelete { throw Boom() }
                    let old = server.first { $0.id == id }!
                    return ChatMessage(id: id, groupID: T.group, authorID: old.authorID, body: "", createdAt: old.createdAt, editedAt: nil, deletedAt: .now)
                },
                unread: { [self] in [ChatUnreadRow(groupID: T.group, unreadCount: 3, muted: mutedOnServer, lastMessageAt: nil)] },
                markRead: { [self] _ in markReadCalls += 1; try check() },
                setMuted: { [self] _, muted in
                    note { _muteCalls += 1 }
                    if holdMute { await hold() }
                    if failMute { throw Boom() }
                    mutedOnServer = muted
                    return muted
                },
                setOpen: { [self] _, open in note { _openCalls.append(open) }; try check() },
                profileName: { [self] id in
                    note { _profileCalls.append(id) }
                    if holdProfile { await hold() }
                    if failProfile { throw Boom() }
                    return profiles[id]
                },
                wasGroupDeleted: { [self] _ in inDeletedList },
                membershipID: { _, _ in 7 })
        }
    }

    func model(_ fake: Fake, clock: ChatClock = .live) -> ChatModel {
        ChatModel(groupID: T.group, me: T.ana, service: fake.service, presenceInterval: .seconds(30), clock: clock)
    }

    nonisolated static let noAccess = PostgrestError(code: "42501", message: "You can only use chats of your groups")

    // MARK: The group is gone (rule 20)

    @Test func deletingTheGroupClosesItsChatOnly() async {
        let fake = Fake(); fake.append(1); let m = model(fake)
        await m.load()
        m.draft = "half typed"
        fake.inDeletedList = true
        await m.loadMembershipID()
        await m.membershipEnded(8)           // someone else's row, maybe in another group
        #expect(m.closed == nil && m.draft == "half typed")
        await m.membershipEnded(7)
        #expect(m.closed == .deleted && m.draft.isEmpty)
        m.draft = "more"
        #expect(!m.canSend)
        await m.send()
        #expect(fake.sendBodies.isEmpty)
    }

    @Test func aSendIntoAGoneGroupClosesTheChat() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        fake.gone = true
        m.draft = "hello?"
        await m.send()
        #expect(m.closed == .noAccess && m.pending.isEmpty && m.actionError == nil)
    }

    @Test func aMissedDeletionIsNamedToo() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        fake.gone = true; fake.inDeletedList = true
        m.draft = "hello?"
        await m.send()
        #expect(await Wait.until { m.closed == .deleted })
    }

    @Test func beingRemovedIsNotCalledADeletion() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        await m.loadMembershipID()
        await m.membershipEnded(7)
        #expect(m.closed == .noAccess)
    }

    @Test func theHeartbeatNoticesAMissedDeletionAndStops() async {
        let fake = Fake(); let time = ManualClock()
        let m = model(fake, clock: time.clock)
        await m.load()
        let beat = Task { await m.runPresence() }
        #expect(await Wait.until { time.waiterCount == 1 })
        fake.gone = true
        time.advance(by: .seconds(30))
        await beat.value                     // returns by itself
        #expect(m.closed == .noAccess && fake.openCalls.count == 2)
    }

    @Test func openingTheChatOfAGoneGroupSaysSoInsteadOfOfferingRetry() async {
        let fake = Fake(); fake.gone = true; let m = model(fake)
        await m.load()
        #expect(m.closed == .noAccess && m.phase != .failed)
    }

    @Test func otherErrorsDoNotCloseTheChat() async {
        #expect(!ChatLogic.isNoAccess(Fake.Boom()))
        #expect(!ChatLogic.isNoAccess(PostgrestError(code: "42501", message: "permission denied for function get_group_messages")))
        #expect(!ChatLogic.isNoAccess(PostgrestError(code: "GC429", message: "You're sending messages too fast")))
        #expect(ChatLogic.isNoAccess(Self.noAccess))
    }

    // MARK: First page and paging

    @Test func firstPageShowsOldestFirstAndMarksRead() async {
        let fake = Fake(); fake.append(3); fake.mutedOnServer = true
        let m = model(fake)
        await m.load()
        #expect(m.phase == .loaded)
        #expect(m.messages.map(\.id) == [1, 2, 3])
        #expect(!m.hasMore)
        #expect(m.muted)                       // initial value from get_group_chat_unread
        #expect(fake.markReadCalls == 1)
        #expect(fake.pageCalls == [nil])
    }

    @Test func emptyChatIsEmptyStateAndStillMarksRead() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        #expect(m.isEmpty && fake.markReadCalls == 1)
    }

    @Test func firstPageFailureShowsErrorAndRetryRecovers() async {
        let fake = Fake(); fake.append(2); fake.failPage = true
        let m = model(fake)
        await m.load()
        #expect(m.phase == .failed && fake.markReadCalls == 0)
        fake.failPage = false
        await m.load()
        #expect(m.phase == .loaded && m.messages.count == 2)
    }

    @Test func pagesOfFiftyWithKeysetCursor() async {
        let fake = Fake(); fake.append(120)
        let m = model(fake)
        await m.load()
        #expect(m.messages.count == 50 && m.messages.first?.id == 71 && m.hasMore)
        await m.loadOlder()
        #expect(m.messages.count == 100 && m.messages.first?.id == 21 && m.hasMore)
        #expect(m.anchorRowID == "chat_message_row_71")
        await m.loadOlder()
        #expect(m.messages.count == 120 && m.messages.first?.id == 1 && !m.hasMore)
        #expect(fake.pageCalls == [nil, 71, 21])
        await m.loadOlder()                     // nothing more: no call
        #expect(fake.pageCalls.count == 3)
        #expect(m.messages.map(\.id) == Array(1...120))
    }

    @Test func exactlyFiftyMessagesAskForOneMorePageThatComesBackEmpty() async {
        let fake = Fake(); fake.append(50)
        let m = model(fake)
        await m.load()
        #expect(m.hasMore)
        await m.loadOlder()
        #expect(!m.hasMore && m.messages.count == 50)
    }

    @Test func olderPageFailureThenRetry() async {
        let fake = Fake(); fake.append(60)
        let m = model(fake)
        await m.load()
        fake.failPage = true
        await m.loadOlder()
        #expect(m.olderState == .failed && m.hasMore && m.messages.count == 50)
        fake.failPage = false
        await m.loadOlder()
        #expect(m.olderState == .idle && m.messages.count == 60 && !m.hasMore)
    }

    @Test func realtimeInsertWhileOlderPageLoadsIsKept() async {
        let fake = Fake(); fake.append(60)
        let m = model(fake)
        await m.load()
        fake.holdOlderPage = true
        let paging = Task { await m.loadOlder() }
        while fake.heldCount == 0 { await Task.yield() }
        #expect(m.olderState == .loading)
        let live = T.msg(500, by: T.ben, at: T.date(2026, 12, 8, 13), body: "live", name: "Ben Carter")
        await m.receive(live)
        fake.release()
        await paging.value
        #expect(m.messages.count == 61 && m.messages.last?.id == 500 && m.messages.first?.id == 1)
        #expect(Set(m.messages.map(\.id)).count == 61)
    }

    @Test func secondLoadOlderWhileLoadingIsIgnored() async {
        let fake = Fake(); fake.append(60)
        let m = model(fake)
        await m.load()
        fake.holdOlderPage = true
        let first = Task { await m.loadOlder() }
        while fake.heldCount == 0 { await Task.yield() }
        await m.loadOlder()
        #expect(fake.pageCalls.count == 2)
        fake.release(); await first.value
    }

    // MARK: Sending

    @Test func sendShowsPendingThenReplacesItWithTheServerRow() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        fake.holdSend = true
        m.draft = "  Hi all \n"
        let sending = Task { await m.send() }
        while fake.heldCount == 0 { await Task.yield() }
        #expect(m.draft == "" && m.pending.count == 1 && m.pending[0].status == .sending && m.pending[0].body == "Hi all")
        fake.release(); await sending.value
        #expect(m.pending.isEmpty && m.messages.count == 1 && m.messages[0].body == "Hi all")
        #expect(fake.sendBodies == ["Hi all"])
    }

    @Test func realtimeEchoBeforeTheResponseNeverShowsTwice() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        fake.holdSend = true
        m.draft = "echo"
        let sending = Task { await m.send() }
        while fake.heldCount == 0 { await Task.yield() }
        await m.receive(T.msg(2000, by: T.ana, body: "echo"))      // the echo wins the race
        #expect(m.pending.isEmpty && m.messages.count == 1)
        fake.nextID = 1999
        fake.release(); await sending.value
        #expect(m.messages.map(\.id) == [2000] && m.pending.isEmpty)
    }

    @Test func invalidDraftIsNotSent() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        m.draft = " \u{3000}\u{200B}"
        #expect(!m.canSend)
        await m.send()
        m.draft = String(repeating: "a", count: 2001)
        #expect(!m.canSend && m.lengthError == "Messages can be at most 2000 characters.")
        m.draft = String(repeating: "a", count: 2000)
        #expect(m.canSend && m.lengthError == nil)
        #expect(fake.sendBodies.isEmpty)
    }

    @Test func failedSendKeepsTheTextAndTapRetries() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        fake.failSend = Fake.Boom()
        m.draft = "hello"
        await m.send()
        #expect(m.pending.count == 1 && m.pending[0].status == .failed(rateLimited: false) && m.pending[0].body == "hello")
        #expect(m.actionError == nil)
        fake.failSend = nil
        await m.retry(m.pending[0].localID)
        #expect(m.pending.isEmpty && m.messages.map(\.body) == ["hello"])
    }

    @Test func rateLimitMarksNotSentShowsMessageAndNeverAutoRetries() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        fake.failSend = PostgrestError(code: "GC429", message: "You're sending messages too fast")
        m.draft = "21st"
        await m.send()
        #expect(m.pending[0].status == .failed(rateLimited: true))
        #expect(m.actionError == "You're sending messages too fast. Wait a moment and try again.")
        await m.setOnline(false)
        fake.failSend = nil
        await m.setOnline(true)
        #expect(fake.sendBodies == ["21st"])      // not retried automatically
        await m.retry(m.pending[0].localID)       // manual retry works and clears the message
        #expect(m.pending.isEmpty && m.actionError == nil)
    }

    // MARK: Refused for good (specs/chat-safety.md rules 2 and 14)

    @Test func offensiveTextGoesBackIntoTheComposer() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        fake.failSend = PostgrestError(code: "OC422", message: "offensive")
        m.draft = "bad words"
        await m.send()
        #expect(m.pending.isEmpty && m.draft == "bad words")
        #expect(m.actionError == SafetyError.offensive.message)
    }

    @Test func aRefusedMessageNeverReplacesANewDraftOrRetriesByItself() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        fake.failSend = PostgrestError(code: "BL403", message: "no contact")
        fake.holdSend = true
        m.draft = "first"
        let sending = Task { await m.send() }
        #expect(await Wait.until { fake.heldCount == 1 })
        m.draft = "second"
        fake.release()
        await sending.value
        #expect(m.draft == "second" && m.pending.map(\.body) == ["first"])
        #expect(m.pending.first?.status == .failed(rateLimited: false))
        #expect(m.actionError == SafetyError.noContact.message)
        await m.setOnline(false)
        await m.setOnline(true)
        #expect(fake.sendBodies == ["first"])
    }

    @Test func anOffensiveEditKeepsTheTextAndSaysWhy() async {
        let fake = Fake(); fake.append(1); let m = model(fake)
        await m.load()
        fake.refuseEdit = true
        m.beginEdit(m.messages[0])
        m.draft = "bad words"
        await m.send()
        #expect(m.editing != nil && m.draft == "bad words")
        #expect(m.actionError == SafetyError.offensive.message)
    }

    @Test func blockedPeoplesMessagesAreHidden() async {
        let other = UUID()
        let fake = Fake(); fake.append(1, by: other); fake.append(1, from: 2)
        let m = model(fake)
        await m.load()
        let shown = m.rows(hiding: [other]).compactMap { if case .message(let message, _, _) = $0.kind { message.id } else { nil } }
        #expect(shown == [2])
        #expect(m.messages.count == 2) // back after unblocking
    }

    @Test func offlineFailuresRetryOnceInOrderWhenBackOnline() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        await m.setOnline(false)
        #expect(!m.isOnline)
        fake.failSend = URLError(.notConnectedToInternet)
        for text in ["one", "two", "three"] { m.draft = text; await m.send() }
        #expect(m.pending.count == 3 && m.pending.allSatisfy { $0.status == .failed(rateLimited: false) })
        fake.failSend = nil
        await m.setOnline(true)
        #expect(m.pending.isEmpty)
        #expect(fake.sendBodies == ["one", "two", "three", "one", "two", "three"])
        #expect(m.messages.map(\.body) == ["one", "two", "three"])
    }

    @Test func aMessageThatFailsAgainAfterTheAutoRetryStaysFailed() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        await m.setOnline(false)
        fake.failSend = URLError(.notConnectedToInternet)
        m.draft = "stuck"; await m.send()
        await m.setOnline(true)                  // retried once, fails again (server still unreachable)
        #expect(m.pending.count == 1 && m.pending[0].autoRetried)
        await m.setOnline(false); await m.setOnline(true)   // no second automatic retry
        #expect(fake.sendBodies == ["stuck", "stuck"])
    }

    // MARK: Edit and delete

    @Test func editSaveSetsEditedAndUnchangedTextIsANoOp() async {
        let fake = Fake(); fake.append(1)
        let m = model(fake)
        await m.load()
        m.beginEdit(m.messages[0])
        #expect(m.editing?.id == 1 && m.draft == "m1")
        await m.send()                           // unchanged
        #expect(m.editing != nil && m.messages[0].editedAt == nil)
        m.draft = "changed"
        await m.send()
        #expect(m.editing == nil && m.draft == "" && m.messages[0].body == "changed" && m.messages[0].editedAt != nil)
    }

    @Test func editFailureShowsTheMessage() async {
        let fake = Fake(); fake.append(1); fake.failEdit = true
        let m = model(fake)
        await m.load()
        m.beginEdit(m.messages[0]); m.draft = "x"
        await m.send()
        #expect(m.actionError == "Couldn't update your message." && m.editing != nil)
    }

    @Test func cannotEditOthersOrDeletedMessages() async {
        let fake = Fake(); fake.append(1, by: T.ben); fake.append(1, by: T.ana, from: 2)
        let m = model(fake)
        await m.load()
        m.beginEdit(m.messages[0])
        #expect(m.editing == nil)
        await m.delete(m.messages[1])
        m.beginEdit(m.messages[1])
        #expect(m.editing == nil)
    }

    @Test func deleteTurnsTheRowIntoADeletedOne() async {
        let fake = Fake(); fake.append(1)
        let m = model(fake)
        await m.load()
        await m.delete(m.messages[0])
        #expect(m.messages[0].isDeleted && m.messages[0].body == "" && m.actionError == nil)
    }

    @Test func deleteFailureShowsTheMessage() async {
        let fake = Fake(); fake.append(1); fake.failDelete = true
        let m = model(fake)
        await m.load()
        await m.delete(m.messages[0])
        #expect(m.actionError == "Couldn't delete your message." && !m.messages[0].isDeleted)
    }

    @Test func realtimeDeleteOfTheMessageBeingEditedLeavesEditMode() async {
        let fake = Fake(); fake.append(1)
        let m = model(fake)
        await m.load()
        m.beginEdit(m.messages[0])
        await m.receive(T.msg(1, deleted: true))
        #expect(m.editing == nil && m.draft == "")
    }

    // MARK: Live

    @Test func liveInsertFromOthersMarksReadWhenVisibleAndScrollsOnlyAtBottom() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        m.isVisible = true
        let base = m.bottomToken, reads = fake.markReadCalls
        m.isAtBottom = false
        await m.receive(T.msg(10, by: T.ben, body: "scrolled up", name: "Ben"))
        #expect(m.bottomToken == base && fake.markReadCalls == reads + 1)
        m.isAtBottom = true
        await m.receive(T.msg(11, by: T.ben, body: "at bottom", name: "Ben"))
        #expect(m.bottomToken == base + 1 && fake.markReadCalls == reads + 2)
    }

    @Test func liveInsertOfMyOwnFromAnotherDeviceFollowsBottomWithoutMarkingRead() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        m.isVisible = true
        m.isAtBottom = true
        let base = m.bottomToken, reads = fake.markReadCalls
        await m.receive(T.msg(12, by: T.ana, body: "from my other phone"))
        #expect(m.bottomToken == base + 1 && fake.markReadCalls == reads)
        m.isAtBottom = false
        await m.receive(T.msg(13, by: T.ana, body: "again"))
        #expect(m.bottomToken == base + 1)
    }

    @Test func liveInsertWhileHiddenDoesNotMarkRead() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        m.isVisible = false
        let reads = fake.markReadCalls
        await m.receive(T.msg(10, by: T.ben))
        #expect(fake.markReadCalls == reads)
    }

    @Test func liveUpdateAppliesEditsWithoutDuplicating() async {
        let fake = Fake(); fake.append(2, by: T.ben)
        let m = model(fake)
        await m.load()
        await m.receive(T.msg(1, by: T.ben, body: "edited", edited: true))
        #expect(m.messages.count == 2 && m.messages[0].body == "edited" && m.messages[0].editedAt != nil)
    }

    @Test func unknownRealtimeAuthorIsLookedUpOnce() async {
        let fake = Fake(); fake.profiles[T.ben] = "Ben Carter"
        let m = model(fake)
        await m.load()
        let m1 = T.msg(10, by: T.ben, body: "a"), m2 = T.msg(11, by: T.ben, body: "b")
        #expect(m.authorLabel(m1) == nil)
        await m.receive(m1); await m.receive(m2)
        #expect(m.authorLabel(m1) == "Ben" && fake.profileCalls == [T.ben])
    }

    @Test func authorFromThePageNeedsNoLookupAndMissingProfileReadsDeletedUser() async {
        let fake = Fake()
        fake.server = [T.msg(1, by: T.ben, name: nil), T.msg(2, by: T.ana, at: T.date(2026, 12, 8, 13), name: "Ana Lee")]
        let m = model(fake)
        await m.load()
        #expect(m.authorLabel(m.messages[0]) == "Deleted user")
        await m.receive(T.msg(3, by: T.ben, at: T.date(2026, 12, 8, 14)))
        #expect(fake.profileCalls.isEmpty)
    }

    @Test func otherGroupsEventsAreIgnored() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        await m.receive(ChatMessage(id: 5, groupID: UUID(), authorID: T.ben, body: "x", createdAt: .now, editedAt: nil, deletedAt: nil))
        #expect(m.messages.isEmpty)
    }

    @Test func realtimeRecordDecodes() {
        let record: [String: AnyJSON] = [
            "id": .integer(7), "group_id": .string(T.group.uuidString), "author_id": .string(T.ben.uuidString),
            "body": .string("hey"), "created_at": .string("2026-12-08T10:00:00.123456+00:00"),
            "edited_at": .null, "deleted_at": .null,
        ]
        let decoded = ChatModel.decode(record)
        #expect(decoded?.id == 7 && decoded?.body == "hey" && decoded?.authorName == nil && decoded?.createdAt != nil)
    }

    // MARK: Mute and presence

    @Test func muteIsOptimisticAndStoredOnTheServer() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        await m.toggleMute()
        #expect(m.muted && fake.mutedOnServer)
        await m.toggleMute()
        #expect(!m.muted && !fake.mutedOnServer)
    }

    @Test func muteRevertsSilentlyOnFailure() async {
        let fake = Fake(); let m = model(fake)
        await m.load()
        fake.failMute = true
        await m.toggleMute()
        #expect(!m.muted && m.actionError == nil)
    }

    @Test func presenceHeartbeatsThenClosesQuietly() async {
        let fake = Fake(); let time = ManualClock()
        let m = model(fake, clock: time.clock)
        await m.load()
        let beat = Task { await m.runPresence() }
        #expect(await Wait.until { fake.openCalls.count == 1 && time.waiterCount == 1 })   // beat at once, then sleeping
        time.advance(by: .seconds(29))
        await Wait.settle()
        #expect(fake.openCalls.count == 1)                                                  // not yet
        time.advance(by: .seconds(1))
        #expect(await Wait.until { fake.openCalls.count == 2 && time.waiterCount == 1 })
        time.advance(by: .seconds(30))
        #expect(await Wait.until { fake.openCalls.count == 3 && time.waiterCount == 1 })
        beat.cancel(); await beat.value
        #expect(fake.openCalls == [true, true, true] && time.waiterCount == 0)
        m.deactivate()
        #expect(await Wait.until { fake.openCalls.last == false })
        #expect(!m.isVisible)
    }

    @Test func markedReadCallbackFires() async {
        let fake = Fake(); fake.append(1); let m = model(fake)
        var fired = 0
        m.onMarkedRead = { fired += 1 }
        await m.load()
        #expect(fired == 1)
    }
}
