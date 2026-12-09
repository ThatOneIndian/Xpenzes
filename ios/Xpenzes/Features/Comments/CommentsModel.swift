import Foundation
import Observation
import Supabase

/// State of the Comments section in the expense sheet (specs/expense-comments.md).
@Observable @MainActor
final class CommentsModel {
    enum Phase: Equatable { case loading, loaded, failed }

    let expenseID: Int
    private(set) var phase: Phase = .loading
    private(set) var comments: [ExpenseComment] = []
    var draft = ""
    /// The comment whose text is in the composer (Send reads "Save").
    private(set) var editing: ExpenseComment?
    private(set) var isSending = false
    /// Shown under the composer: send/edit failure or delete failure.
    private(set) var actionError: String?

    private var channel: RealtimeChannelV2?
    private var listeners: [Task<Void, Never>] = []

    private let service: CommentsService

    init(expenseID: Int, service: CommentsService = .live) {
        self.expenseID = expenseID
        self.service = service
    }

    // MARK: Composer state

    var isTooLong: Bool { CommentsLogic.isTooLong(draft) }
    var canSend: Bool { !isSending && CommentsLogic.isValid(draft) }
    var lengthError: String? {
        isTooLong ? String(localized: "Comments can be at most 1000 characters.", bundle: .ui) : nil
    }

    // MARK: Loading

    /// Bumped by every local change to `comments`; a fetch that straddles one is stale and is redone.
    private var mutations = 0

    /// Loads the list, redoing the fetch (up to 3 times) if a local insert/edit/delete landed meanwhile,
    /// so an older response can't drop a comment the user just posted or bring back a deleted one.
    private func fetchFresh() async throws -> [ExpenseComment] {
        var result: [ExpenseComment] = []
        for _ in 0..<3 {
            let version = mutations
            result = try await service.load(expenseID)
            if version == mutations { break }
        }
        return result
    }

    func load() async {
        if phase != .loaded { phase = .loading }
        do {
            comments = try await fetchFresh()
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            if phase != .loaded { phase = .failed }
        }
    }

    /// A realtime event: refetch quietly (keeps the list, and the embedded author names, correct).
    func refresh() async {
        guard phase == .loaded else { return }
        if let fresh = try? await fetchFresh() {
            comments = fresh
            if let editing, !fresh.contains(where: { $0.id == editing.id }) { cancelEdit() }
        }
    }

    // MARK: Actions

    func send() async {
        guard canSend else { return }
        let sent = draft
        let body = CommentsLogic.trimmed(sent)
        if let editing {
            // Rule 5: saving unchanged text does nothing. Compare scalars: String == treats
            // canonically equivalent text ("e\u{301}" and "\u{E9}") as equal, but the server doesn't.
            if body.unicodeScalars.elementsEqual(editing.body.unicodeScalars) { return }
            isSending = true
            defer { isSending = false }
            do {
                let updated = try await service.update(editing.id, body)
                mutations += 1
                if let index = comments.firstIndex(where: { $0.id == updated.id }) { comments[index] = updated }
                // Only leave edit mode if the user is still editing this comment (not another, not cancelled).
                if self.editing?.id == editing.id {
                    self.editing = nil
                    draft = ""
                }
                actionError = nil
            } catch {
                actionError = String(localized: "Couldn't update your comment.", bundle: .ui)
            }
        } else {
            isSending = true
            defer { isSending = false }
            do {
                let created = try await service.insert(expenseID, body)
                mutations += 1
                if !comments.contains(where: { $0.id == created.id }) { comments.append(created) }
                // Keep whatever the user typed (or an edit they started) while the send was in flight.
                if draft == sent && editing == nil { draft = "" }
                actionError = nil
                // Posted before the first load finished (or after it failed): get the whole list.
                if phase != .loaded { await load() }
            } catch {
                actionError = String(localized: "Couldn't post your comment.", bundle: .ui)
            }
        }
    }

    func beginEdit(_ comment: ExpenseComment) {
        editing = comment
        draft = comment.body
        actionError = nil
    }

    func cancelEdit() {
        editing = nil
        draft = ""
        actionError = nil
    }

    func delete(_ comment: ExpenseComment) async {
        do {
            try await service.delete(comment.id)
            mutations += 1
            comments.removeAll { $0.id == comment.id }
            if editing?.id == comment.id { cancelEdit() }
            actionError = nil
        } catch {
            actionError = String(localized: "Couldn't delete your comment.", bundle: .ui)
        }
    }

    // MARK: Live updates (rule 7)

    func startLive() async {
        guard channel == nil else { return }
        let channel = Backend.client.channel("expense-comments-\(expenseID)")
        let filter = "expense_id=eq.\(expenseID)"
        let inserts = channel.postgresChange(InsertAction.self, table: "expense_comments", filter: filter)
        let updates = channel.postgresChange(UpdateAction.self, table: "expense_comments", filter: filter)
        // Under RLS a delete's old record carries only the id and can't be filtered.
        let deletes = channel.postgresChange(DeleteAction.self, table: "expense_comments")
        self.channel = channel
        listeners = [
            Task { [weak self] in for await _ in inserts { await self?.refresh() } },
            Task { [weak self] in for await _ in updates { await self?.refresh() } },
            Task { [weak self] in
                for await action in deletes {
                    guard let self, let id = action.oldRecord["id"]?.recordID else { continue }
                    if self.comments.contains(where: { $0.id == id }) { self.remove(id) }
                }
            },
        ]
        try? await channel.subscribeWithError()
    }

    func remove(_ id: Int) {
        mutations += 1
        comments.removeAll { $0.id == id }
        if editing?.id == id { cancelEdit() }
    }

    func stopLive() async {
        listeners.forEach { $0.cancel() }
        listeners = []
        if let channel { await Backend.client.removeChannel(channel) }
        channel = nil
    }
}

extension AnyJSON {
    /// A realtime record id (arrives as a number or a string).
    var recordID: Int? {
        switch self {
        case .integer(let value): value
        case .double(let value): Int(exactly: value)
        case .string(let value): Int(value)
        default: nil
        }
    }
}
