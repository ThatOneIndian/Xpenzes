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

    init(expenseID: Int) {
        self.expenseID = expenseID
    }

    // MARK: Composer state

    var isTooLong: Bool { CommentsLogic.isTooLong(draft) }
    var canSend: Bool { !isSending && CommentsLogic.isValid(draft) }
    var lengthError: String? {
        isTooLong ? String(localized: "Comments can be at most 1000 characters.", bundle: .ui) : nil
    }

    // MARK: Loading

    func load() async {
        if phase != .loaded { phase = .loading }
        do {
            comments = try await CommentsAPI.load(expenseID: expenseID)
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            if phase != .loaded { phase = .failed }
        }
    }

    /// A realtime event: refetch quietly (keeps the list, and the embedded author names, correct).
    private func refresh() async {
        guard phase == .loaded else { return }
        if let fresh = try? await CommentsAPI.load(expenseID: expenseID) {
            comments = fresh
            if let editing, !fresh.contains(where: { $0.id == editing.id }) { cancelEdit() }
        }
    }

    // MARK: Actions

    func send() async {
        guard canSend else { return }
        let body = CommentsLogic.trimmed(draft)
        if let editing {
            // Rule 5: saving unchanged text does nothing.
            if body == editing.body { return }
            isSending = true
            defer { isSending = false }
            do {
                let updated = try await CommentsAPI.update(id: editing.id, body: body)
                if let index = comments.firstIndex(where: { $0.id == updated.id }) { comments[index] = updated }
                self.editing = nil
                draft = ""
                actionError = nil
            } catch {
                actionError = String(localized: "Couldn't update your comment.", bundle: .ui)
            }
        } else {
            isSending = true
            defer { isSending = false }
            do {
                let created = try await CommentsAPI.insert(expenseID: expenseID, body: body)
                if !comments.contains(where: { $0.id == created.id }) { comments.append(created) }
                phase = .loaded
                draft = ""
                actionError = nil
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
            try await CommentsAPI.delete(id: comment.id)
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
                    guard let self, let id = action.oldRecord["id"]?.intValue else { continue }
                    if self.comments.contains(where: { $0.id == id }) { self.remove(id) }
                }
            },
        ]
        try? await channel.subscribeWithError()
    }

    private func remove(_ id: Int) {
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
    var intValue: Int? {
        switch self {
        case .integer(let value): value
        case .double(let value): Int(exactly: value)
        case .string(let value): Int(value)
        default: nil
        }
    }
}
