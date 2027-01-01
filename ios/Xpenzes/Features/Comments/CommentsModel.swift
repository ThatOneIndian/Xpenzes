import Foundation
import Observation
import Supabase

/// State of the Comments section in the expense sheet (specs/expense-comments.md).
@Observable @MainActor
final class CommentsModel {
    enum Phase: Equatable { case loading, loaded, failed }

    let expenseID: Int
    /// The expense's group (mention candidates) and the signed-in user (reactions); nil in old call sites.
    let groupID: UUID?
    let me: UUID?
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
    private let reactionService: ReactionService
    private let loadDirectory: @Sendable (UUID, UUID?) async throws -> MentionDirectory

    /// Who can be mentioned (specs/reactions-mentions.md M2); empty until loaded and in direct groups.
    private(set) var directory: MentionDirectory = .empty
    /// Users picked from the suggestions for the current draft (M3).
    private(set) var picks: [MentionPick] = []
    private var directoryLoaded = false

    init(expenseID: Int, groupID: UUID? = nil, me: UUID? = nil, service: CommentsService = .live,
         reactionService: ReactionService = .comments,
         loadDirectory: @escaping @Sendable (UUID, UUID?) async throws -> MentionDirectory = { try await MentionsAPI.directory(groupID: $0, me: $1) }) {
        self.expenseID = expenseID
        self.groupID = groupID
        self.me = me
        self.service = service
        self.reactionService = reactionService
        self.loadDirectory = loadDirectory
    }

    // MARK: Mentions

    var suggestions: [MentionCandidate] {
        directory.isDirect ? [] : MentionText.suggestions(for: draft, candidates: directory.candidates)
    }

    func pickMention(_ candidate: MentionCandidate) {
        draft = MentionText.insert(draft, name: candidate.firstName)
        if picks.count < MentionText.maxMentions { picks.append(MentionPick(userID: candidate.userID, name: candidate.firstName)) }
    }

    /// First names to highlight in a comment's body.
    func mentionNames(_ comment: ExpenseComment) -> [String] { directory.names(for: comment.mentions) }

    func loadMentionDirectory() async {
        guard let groupID else { return }
        if let loaded = try? await loadDirectory(groupID, me) { directory = loaded } else { directoryLoaded = false }
    }

    // MARK: Reactions (R2, R4)

    func chips(_ comment: ExpenseComment) -> [ReactionChip] { ReactionLogic.chips(comment.reactions, me: me) }

    func toggleReaction(_ emoji: ReactionEmoji, on comment: ExpenseComment) async {
        guard let me, let index = comments.firstIndex(where: { $0.id == comment.id }) else { return }
        let before = comments[index].reactions
        let (after, added) = ReactionLogic.toggled(before, emoji: emoji, me: me)
        mutations += 1
        comments[index].reactions = after
        do {
            if added { try await reactionService.add(comment.id, emoji.rawValue) }
            else { try await reactionService.remove(comment.id, me, emoji.rawValue) }
            actionError = nil
        } catch {
            if added && ReactionLogic.isAlreadyDone(error) { return }
            if let i = comments.firstIndex(where: { $0.id == comment.id }) {
                let mine = Reaction(userID: me, emoji: emoji.rawValue)
                comments[i].reactions = added ? comments[i].reactions.filter { $0 != mine }
                                              : ReactionLogic.adding(mine, to: comments[i].reactions)
            }
            actionError = ReactionLogic.failureMessage()
        }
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
        if !directoryLoaded, groupID != nil {
            directoryLoaded = true
            Task { await loadMentionDirectory() }
        }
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
        let mentions = directory.isDirect ? [] : MentionText.resolve(body, picked: picks)
        if let editing {
            // Rule 5: saving unchanged text does nothing. Compare scalars: String == treats
            // canonically equivalent text ("e\u{301}" and "\u{E9}") as equal, but the server doesn't.
            if body.unicodeScalars.elementsEqual(editing.body.unicodeScalars) && mentions == editing.mentions { return }
            isSending = true
            defer { isSending = false }
            do {
                let updated = try await service.update(editing.id, body, mentions)
                mutations += 1
                if let index = comments.firstIndex(where: { $0.id == updated.id }) { comments[index] = updated }
                // Only leave edit mode if the user is still editing this comment (not another, not cancelled).
                if self.editing?.id == editing.id {
                    self.editing = nil
                    draft = ""
                    picks = []
                }
                actionError = nil
            } catch {
                actionError = SafetyError(error)?.message ?? String(localized: "Couldn't update your comment.", bundle: .ui)
            }
        } else {
            isSending = true
            defer { isSending = false }
            do {
                let created = try await service.insert(expenseID, body, mentions)
                mutations += 1
                if !comments.contains(where: { $0.id == created.id }) { comments.append(created) }
                // Keep whatever the user typed (or an edit they started) while the send was in flight.
                if draft == sent && editing == nil { draft = ""; picks = [] }
                actionError = nil
                // Posted before the first load finished (or after it failed): get the whole list.
                if phase != .loaded { await load() }
            } catch {
                actionError = SafetyError(error)?.message ?? String(localized: "Couldn't post your comment.", bundle: .ui)
            }
        }
    }

    func beginEdit(_ comment: ExpenseComment) {
        editing = comment
        draft = comment.body
        picks = directory.picks(for: comment.mentions)
        actionError = nil
    }

    func cancelEdit() {
        editing = nil
        draft = ""
        picks = []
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
        let channel = Backend.client.channel("expense-comments-\(expenseID)-\(UUID().uuidString.lowercased())")
        let filter = "expense_id=eq.\(expenseID)"
        let inserts = channel.postgresChange(InsertAction.self, table: "expense_comments", filter: filter)
        let updates = channel.postgresChange(UpdateAction.self, table: "expense_comments", filter: filter)
        // Under RLS a delete's old record carries only the id and can't be filtered.
        let deletes = channel.postgresChange(DeleteAction.self, table: "expense_comments")
        // Reactions (R5): inserts of this group (other comments are ignored by the refetch), and
        // deletes, whose old record is the whole primary key (comment_id, user_id, emoji).
        let reactionInserts = groupID.map {
            channel.postgresChange(InsertAction.self, table: "expense_comment_reactions",
                                   filter: "group_id=eq.\($0.uuidString.lowercased())")
        }
        let reactionDeletes = channel.postgresChange(DeleteAction.self, table: "expense_comment_reactions")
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
            Task { [weak self] in
                guard let reactionInserts else { return }
                for await action in reactionInserts {
                    guard let self, let decoded = ReactionLogic.decode(action.record, itemKey: "comment_id") else { continue }
                    self.applyReaction(decoded.reaction, to: decoded.itemID, added: true)
                }
            },
            Task { [weak self] in
                for await action in reactionDeletes {
                    guard let self, let decoded = ReactionLogic.decode(action.oldRecord, itemKey: "comment_id") else { continue }
                    self.applyReaction(decoded.reaction, to: decoded.itemID, added: false)
                }
            },
        ]
        try? await channel.subscribeWithError()
    }

    /// A reaction someone added or removed (realtime); ignored for comments not in the list.
    func applyReaction(_ reaction: Reaction, to commentID: Int, added: Bool) {
        guard let i = comments.firstIndex(where: { $0.id == commentID }) else { return }
        mutations += 1
        comments[i].reactions = added ? ReactionLogic.adding(reaction, to: comments[i].reactions)
                                      : comments[i].reactions.filter { $0 != reaction }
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
