import Foundation
import Supabase
import Testing
@testable import Xpenzes

/// Adversarial state-machine tests for CommentsModel with an injected service
/// (specs/expense-comments.md rules 2, 3, 5, 6, 7, 13).
@MainActor
struct CommentsModelTests {
    // MARK: Fake service

    /// A hand-cranked backend: each call can be held open until the test releases it.
    final class Fake: @unchecked Sendable {
        struct Boom: Error {}
        private let lock = NSLock()
        var rows: [ExpenseComment] = []
        var failLoad = false, failInsert = false, failUpdate = false, failDelete = false
        var holdInsert = false, holdUpdate = false, holdLoad = false
        private(set) var insertCalls = 0, updateCalls = 0, loadCalls = 0, deleteCalls = 0
        private(set) var insertMentions: [[UUID]] = [], updateMentions: [[UUID]] = []
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var nextID = 100

        func release() { lock.lock(); let w = waiters; waiters = []; lock.unlock(); w.forEach { $0.resume() } }
        private func hold() async {
            await withCheckedContinuation { c in lock.lock(); waiters.append(c); lock.unlock() }
        }
        var heldCount: Int { lock.lock(); defer { lock.unlock() }; return waiters.count }

        var service: CommentsService {
            CommentsService(
                load: { [self] _ in
                    loadCalls += 1
                    let snapshot = rows
                    if holdLoad { await hold() }
                    if failLoad { throw Boom() }
                    return snapshot
                },
                insert: { [self] _, body, mentions in
                    insertMentions.append(mentions)
                    insertCalls += 1
                    if holdInsert { await hold() }
                    if failInsert { throw Boom() }
                    nextID += 1
                    let c = comment(nextID, body)
                    rows.append(c)
                    return c
                },
                update: { [self] id, body, mentions in
                    updateMentions.append(mentions)
                    updateCalls += 1
                    if holdUpdate { await hold() }
                    if failUpdate { throw Boom() }
                    guard let i = rows.firstIndex(where: { $0.id == id }) else { throw Boom() }
                    let c = comment(id, body, edited: true)
                    rows[i] = c
                    return c
                },
                delete: { [self] id in
                    deleteCalls += 1
                    if failDelete { throw Boom() }
                    rows.removeAll { $0.id == id }
                })
        }
    }

    nonisolated static func comment(_ id: Int, _ body: String) -> ExpenseComment { Fake.comment(id, body, edited: false) }

    private func loadedModel(_ fake: Fake, rows: [ExpenseComment] = []) async -> CommentsModel {
        fake.rows = rows
        let model = CommentsModel(expenseID: 1, service: fake.service)
        await model.load()
        return model
    }

    private func yield() async { for _ in 0..<20 { await Task.yield() } }

    // MARK: Loading

    @Test func loadFailureThenRetry() async {
        let fake = Fake(); fake.failLoad = true
        let model = CommentsModel(expenseID: 1, service: fake.service)
        await model.load()
        #expect(model.phase == .failed)
        fake.failLoad = false; fake.rows = [Self.comment(1, "a")]
        await model.load()
        #expect(model.phase == .loaded && model.comments.map(\.id) == [1])
    }

    @Test func refreshFailureKeepsTheList() async {
        let fake = Fake()
        let model = await loadedModel(fake, rows: [Self.comment(1, "a")])
        fake.failLoad = true
        await model.refresh()
        #expect(model.phase == .loaded && model.comments.count == 1)
        await model.load()   // a failed reload after success keeps the list too
        #expect(model.phase == .loaded && model.comments.count == 1)
    }

    @Test func refreshBeforeFirstLoadIsIgnored() async {
        let fake = Fake(); fake.rows = [Self.comment(1, "a")]
        let model = CommentsModel(expenseID: 1, service: fake.service)
        await model.refresh()
        #expect(model.comments.isEmpty && fake.loadCalls == 0)
    }

    // MARK: Send

    @Test func sendTrimsClearsAndAppends() async {
        let fake = Fake()
        let model = await loadedModel(fake)
        model.draft = "\u{200B}  hi there \u{3000}\n"
        await model.send()
        #expect(model.comments.map(\.body) == ["hi there"])
        #expect(model.draft == "" && model.actionError == nil)
    }

    @Test func sendWithInvalidDraftDoesNothing() async {
        let fake = Fake()
        let model = await loadedModel(fake)
        for bad in ["", " \n\u{200B}\u{FEFF}", String(repeating: "a", count: 1001)] {
            model.draft = bad
            await model.send()
        }
        #expect(fake.insertCalls == 0 && model.comments.isEmpty)
    }

    @Test func failedSendKeepsTheDraftAndSetsError() async {
        let fake = Fake(); fake.failInsert = true
        let model = await loadedModel(fake)
        model.draft = "  keep me "
        await model.send()
        #expect(model.draft == "  keep me ")
        #expect(model.actionError == "Couldn't post your comment.")
        #expect(model.comments.isEmpty && !model.isSending)
        fake.failInsert = false
        await model.send()
        #expect(model.comments.map(\.body) == ["keep me"] && model.actionError == nil && model.draft == "")
    }

    @Test func doubleSendWhileInFlightPostsOnce() async {
        let fake = Fake(); fake.holdInsert = true
        let model = await loadedModel(fake)
        model.draft = "once"
        let first = Task { await model.send() }
        await yield()
        #expect(model.isSending && !model.canSend)
        // A second tap and a third (rapid repeat) while the first is open.
        await model.send()
        await model.send()
        #expect(fake.insertCalls == 1)
        fake.release()
        await first.value
        #expect(fake.insertCalls == 1 && model.comments.count == 1 && !model.isSending)
    }

    @Test func realtimeInsertBeatingTheInsertResponseDoesNotDuplicate() async {
        let fake = Fake()
        let model = await loadedModel(fake)
        model.draft = "dup?"
        fake.holdInsert = true
        let send = Task { await model.send() }
        await yield()
        fake.holdInsert = false
        fake.rows = [Self.comment(101, "dup?")]   // the row is committed; the event's refetch sees it
        await model.refresh()
        #expect(model.comments.map(\.id) == [101])
        fake.release()
        await send.value
        // The held insert then returns id 101 (nextID 100 + 1).
        #expect(model.comments.map(\.id) == [101])
    }

    @Test func textTypedWhileSendingSurvives() async {
        let fake = Fake(); fake.holdInsert = true
        let model = await loadedModel(fake)
        model.draft = "first"
        let send = Task { await model.send() }
        await yield()
        model.draft = "second, typed meanwhile"
        fake.release()
        await send.value
        #expect(model.draft == "second, typed meanwhile")
        #expect(model.comments.map(\.body) == ["first"])
    }

    @Test func postingBeforeFirstLoadFinishesStillShowsEveryComment() async {
        let fake = Fake(); fake.failLoad = true
        let model = CommentsModel(expenseID: 1, service: fake.service)
        await model.load()
        #expect(model.phase == .failed)
        fake.failLoad = false; fake.rows = [Self.comment(1, "old"), Self.comment(2, "older")]
        model.draft = "mine"
        await model.send()
        #expect(model.phase == .loaded)
        #expect(model.comments.map(\.body) == ["old", "older", "mine"])
    }

    @Test func staleRefreshCannotDropAJustPostedComment() async {
        let fake = Fake()
        let model = await loadedModel(fake)
        fake.holdLoad = true
        let refresh = Task { await model.refresh() }   // snapshot taken: empty
        await yield()
        fake.holdLoad = false
        model.draft = "fresh"
        await model.send()
        #expect(model.comments.map(\.body) == ["fresh"])
        fake.release()   // the stale (empty) response arrives
        await refresh.value
        #expect(model.comments.map(\.body) == ["fresh"])
    }

    // MARK: Edit

    private let mine = comment(5, "original")

    @Test func editHappyPath() async {
        let fake = Fake()
        let model = await loadedModel(fake, rows: [mine])
        model.beginEdit(mine)
        #expect(model.draft == "original" && model.editing?.id == 5)
        model.draft = "changed"
        await model.send()
        #expect(model.comments.first?.body == "changed" && model.comments.first?.editedAt != nil)
        #expect(model.editing == nil && model.draft == "")
    }

    @Test func unchangedSaveDoesNothing() async {
        let fake = Fake()
        let model = await loadedModel(fake, rows: [mine])
        model.beginEdit(mine)
        await model.send()
        #expect(fake.updateCalls == 0 && model.editing?.id == 5 && model.draft == "original")
        model.draft = "  original \u{200B}"   // trims to the same text
        await model.send()
        #expect(fake.updateCalls == 0)
    }

    @Test func canonicallyEquivalentButDifferentScalarsIsAChange() async {
        let precomposed = Self.comment(6, "caf\u{E9}")
        let fake = Fake()
        let model = await loadedModel(fake, rows: [precomposed])
        model.beginEdit(precomposed)
        model.draft = "cafe\u{301}"   // == in Swift, but different code points on the server
        await model.send()
        #expect(fake.updateCalls == 1)
    }

    @Test func failedEditKeepsDraftAndEditMode() async {
        let fake = Fake(); fake.failUpdate = true
        let model = await loadedModel(fake, rows: [mine])
        model.beginEdit(mine)
        model.draft = "changed"
        await model.send()
        #expect(model.editing?.id == 5 && model.draft == "changed")
        #expect(model.actionError == "Couldn't update your comment.")
        #expect(model.comments.first?.body == "original" && !model.isSending)
    }

    @Test func realtimeDeleteWhileEditingCancelsTheEdit() async {
        let fake = Fake()
        let model = await loadedModel(fake, rows: [mine, Self.comment(6, "other")])
        model.beginEdit(mine)
        model.remove(5)
        #expect(model.editing == nil && model.draft == "" && model.comments.map(\.id) == [6])
    }

    @Test func refreshThatLacksTheEditedCommentCancelsTheEdit() async {
        let fake = Fake()
        let model = await loadedModel(fake, rows: [mine])
        model.beginEdit(mine)
        fake.rows = []
        await model.refresh()
        #expect(model.editing == nil && model.draft == "" && model.comments.isEmpty)
    }

    @Test func refreshDuringEditKeepsTheDraft() async {
        let fake = Fake()
        let model = await loadedModel(fake, rows: [mine])
        model.beginEdit(mine)
        model.draft = "half-typed"
        fake.rows.append(Self.comment(7, "someone else's"))
        await model.refresh()
        #expect(model.draft == "half-typed" && model.editing?.id == 5 && model.comments.count == 2)
    }

    @Test func updateInFlightWhenTheCommentIsDeletedRemotely() async {
        let fake = Fake(); fake.holdUpdate = true
        let model = await loadedModel(fake, rows: [mine])
        model.beginEdit(mine)
        model.draft = "changed"
        let save = Task { await model.send() }
        await yield()
        model.remove(5)             // realtime delete arrives
        fake.rows = []              // and the server really lost it
        fake.release()
        await save.value
        #expect(model.comments.isEmpty && model.editing == nil && !model.isSending)
        #expect(model.actionError == "Couldn't update your comment.")
    }

    @Test func startingAnotherEditDuringASaveIsNotClobbered() async {
        let other = Self.comment(6, "other")
        let fake = Fake(); fake.holdUpdate = true
        let model = await loadedModel(fake, rows: [mine, other])
        model.beginEdit(mine)
        model.draft = "changed"
        let save = Task { await model.send() }
        await yield()
        model.beginEdit(other)
        fake.release()
        await save.value
        #expect(model.editing?.id == 6 && model.draft == "other")
    }

    @Test func cancelEditClearsTheComposer() async {
        let fake = Fake()
        let model = await loadedModel(fake, rows: [mine])
        model.beginEdit(mine)
        model.draft = "x"
        model.cancelEdit()
        #expect(model.editing == nil && model.draft == "" && fake.updateCalls == 0)
    }

    @Test func doubleSaveWhileInFlightUpdatesOnce() async {
        let fake = Fake(); fake.holdUpdate = true
        let model = await loadedModel(fake, rows: [mine])
        model.beginEdit(mine)
        model.draft = "changed"
        let first = Task { await model.send() }
        await yield()
        await model.send()
        #expect(fake.updateCalls == 1)
        fake.release()
        await first.value
    }

    // MARK: Delete

    @Test func deleteFailureKeepsTheCommentAndEdit() async {
        let fake = Fake(); fake.failDelete = true
        let model = await loadedModel(fake, rows: [mine])
        model.beginEdit(mine)
        await model.delete(mine)
        #expect(model.comments.count == 1 && model.editing?.id == 5)
        #expect(model.actionError == "Couldn't delete your comment.")
    }

    @Test func deletingTheCommentBeingEditedLeavesEditMode() async {
        let fake = Fake()
        let model = await loadedModel(fake, rows: [mine])
        model.beginEdit(mine)
        await model.delete(mine)
        #expect(model.comments.isEmpty && model.editing == nil && model.draft == "")
    }

    @Test func manyCommentsKeepServerOrder() async {
        let fake = Fake()
        let rows = (1...500).map { Self.comment($0, "c\($0)") }
        let model = await loadedModel(fake, rows: rows)
        #expect(model.comments.map(\.id) == Array(1...500))
    }

    // MARK: Composer above the keyboard

    @Test func composerIsRevealedWhenItsSpaceShrinksOrTheContentMoves() {
        let open = CommentsLayout(contentHeight: 900, visibleHeight: 700)
        #expect(CommentsLayout(contentHeight: 900, visibleHeight: 350).needsReveal(after: open))   // keyboard, smaller sheet
        #expect(CommentsLayout(contentHeight: 1200, visibleHeight: 700).needsReveal(after: open))  // comments loaded
        #expect(CommentsLayout(contentHeight: 800, visibleHeight: 700).needsReveal(after: open))   // comment deleted
        #expect(!CommentsLayout(contentHeight: 900, visibleHeight: 750).needsReveal(after: open))  // keyboard dragged away
        #expect(!open.needsReveal(after: open))
    }

    // MARK: Realtime record ids

    @Test func realtimeIdsArriveAsNumbersOrStrings() {
        #expect(AnyJSON.integer(7).recordID == 7)
        #expect(AnyJSON.double(7).recordID == 7)
        #expect(AnyJSON.double(7.5).recordID == nil)
        #expect(AnyJSON.string("12").recordID == 12)
        #expect(AnyJSON.string("x").recordID == nil)
        #expect(AnyJSON.null.recordID == nil)
    }
}

extension CommentsModelTests.Fake {
    nonisolated static func comment(_ id: Int, _ body: String, edited: Bool) -> ExpenseComment {
        let json = """
        {"id": \(id), "expense_id": 1, "author_id": "5f3b7a8e-0000-4000-8000-000000000001", "body": \(String(data: try! JSONEncoder().encode(body), encoding: .utf8)!),
         "created_at": "2026-12-08T09:30:15.123+00:00", "edited_at": \(edited ? "\"2026-12-08T09:40:00+00:00\"" : "null"), "author": {"full_name": "Ana Lopez", "username": "ana"}}
        """
        return try! PostgrestClient.Configuration.jsonDecoder.decode(ExpenseComment.self, from: Data(json.utf8))
    }
    func comment(_ id: Int, _ body: String, edited: Bool = false) -> ExpenseComment { Self.comment(id, body, edited: edited) }
}
