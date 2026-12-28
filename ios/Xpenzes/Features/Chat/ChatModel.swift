import Foundation
import Observation
import Supabase

/// State of one group's chat screen (specs/group-chat.md).
@Observable @MainActor
final class ChatModel {
    enum Phase: Equatable { case loading, loaded, failed }
    enum OlderState: Equatable { case idle, loading, failed }
    /// Why the chat closed (rule 20): the group is known to be deleted, or it is that or I'm out of it.
    enum Closed: Equatable { case deleted, noAccess }

    let groupID: UUID
    let me: UUID

    private(set) var phase: Phase = .loading
    /// Set once the group is gone; nothing is sent after that.
    private(set) var closed: Closed?
    /// Server messages, oldest first.
    private(set) var messages: [ChatMessage] = []
    private(set) var pending: [PendingMessage] = []
    /// Older pages may exist (false once a page came back shorter than 50).
    private(set) var hasMore = false
    private(set) var olderState: OlderState = .idle
    var draft = ""
    /// The picked photo, sent with the draft text as its caption (specs/chat-photos.md).
    private(set) var draftPhoto: ChatPhotoDraft?
    private(set) var isPreparingPhoto = false
    /// The message whose text is in the composer (Send reads "Save").
    private(set) var editing: ChatMessage?
    private(set) var isSaving = false
    /// Shown in `chat_composer_error`: rate limit, couldn't update, couldn't delete.
    private(set) var actionError: String?
    private(set) var isOnline = true
    private(set) var muted = false
    /// Names by author id; `.some(nil)` = known to have no profile.
    private(set) var knownNames: [UUID: String?] = [:]

    /// Views scroll to the bottom when this changes.
    private(set) var bottomToken = 0
    /// After an older page is prepended: the row to put back at the top, and a change counter.
    private(set) var anchorRowID: String?
    private(set) var anchorToken = 0

    /// Set by the view: the list is scrolled to the bottom / the chat is on screen and active.
    var isAtBottom = true
    var isVisible = false
    /// Called after the server accepted `mark_group_chat_read` (the badges refresh).
    var onMarkedRead: (@MainActor () -> Void)?

    private let service: ChatService
    private let reactionService: ReactionService
    private let loadDirectory: @Sendable (UUID, UUID?) async throws -> MentionDirectory
    private var directoryLoaded = false
    /// Who can be mentioned (specs/reactions-mentions.md M2); empty until loaded and in direct chats.
    private(set) var directory: MentionDirectory = .empty
    /// Users picked from the suggestions for the current draft (M3).
    private(set) var picks: [MentionPick] = []
    /// Reactions by message id (R1-R2); kept apart from the rows so edits and merges can't drop them.
    private(set) var reactions: [Int: [Reaction]] = [:]
    private let presenceInterval: Duration
    private let clock: ChatClock
    /// Authors whose name lookup is running (one lookup per author, however many rows arrive).
    private var lookingUp: Set<UUID> = []
    private var tail: Task<Void, Never>?
    private var muteInFlight = false
    private var channel: RealtimeChannelV2?
    private var listeners: [Task<Void, Never>] = []

    init(groupID: UUID, me: UUID, service: ChatService = .live, presenceInterval: Duration = .seconds(30),
         clock: ChatClock = .live, reactionService: ReactionService = .messages,
         loadDirectory: (@Sendable (UUID, UUID?) async throws -> MentionDirectory)? = nil) {
        self.clock = clock
        self.groupID = groupID
        self.me = me
        self.service = service
        self.presenceInterval = presenceInterval
        self.reactionService = reactionService
        // Without a loader (tests) nobody can be mentioned; ChatView passes the live one.
        self.loadDirectory = loadDirectory ?? { _, _ in .empty }
    }

    // MARK: Mentions

    var suggestions: [MentionCandidate] {
        directory.isDirect ? [] : MentionText.suggestions(for: draft, candidates: directory.candidates)
    }

    func pickMention(_ candidate: MentionCandidate) {
        draft = MentionText.insert(draft, name: candidate.firstName)
        if picks.count < MentionText.maxMentions { picks.append(MentionPick(userID: candidate.userID, name: candidate.firstName)) }
    }

    func mentionNames(_ message: ChatMessage) -> [String] { directory.names(for: message.mentions) }

    func loadMentionDirectory() async {
        if let loaded = try? await loadDirectory(groupID, me) { directory = loaded } else { directoryLoaded = false }
    }

    // MARK: Reactions (R2, R4, R5)

    func chips(_ message: ChatMessage) -> [ReactionChip] {
        message.isDeleted ? [] : ReactionLogic.chips(reactions[message.id] ?? [], me: me)
    }

    func toggleReaction(_ emoji: ReactionEmoji, on message: ChatMessage) async {
        guard !message.isDeleted else { return }
        let (after, added) = ReactionLogic.toggled(reactions[message.id] ?? [], emoji: emoji, me: me)
        reactions[message.id] = after
        do {
            if added { try await reactionService.add(message.id, emoji.rawValue) }
            else { try await reactionService.remove(message.id, me, emoji.rawValue) }
            if actionError == ReactionLogic.failureMessage() { actionError = nil }
        } catch {
            if added && ReactionLogic.isAlreadyDone(error) { return }
            applyReaction(Reaction(userID: me, emoji: emoji.rawValue), to: message.id, added: !added)
            actionError = ReactionLogic.failureMessage()
        }
    }

    /// A reaction added or removed (realtime, or a revert); only for loaded, live messages.
    func applyReaction(_ reaction: Reaction, to messageID: Int, added: Bool) {
        guard let message = messages.first(where: { $0.id == messageID }), !message.isDeleted else { return }
        let current = reactions[messageID] ?? []
        reactions[messageID] = added ? ReactionLogic.adding(reaction, to: current) : current.filter { $0 != reaction }
    }

    private func learnReactions(from page: [ChatMessage]) {
        for message in page { if let list = message.reactions { reactions[message.id] = list } }
    }

    // MARK: Derived

    /// `blocked`: people whose messages I don't want to see (specs/chat-safety.md rule 2).
    func rows(hiding blocked: Set<UUID> = [], now: Date = .now, calendar: Calendar = .current) -> [ChatRow] {
        ChatLogic.rows(messages: blocked.isEmpty ? messages : messages.filter { !blocked.contains($0.authorID) }, pending: pending, me: me, now: now, calendar: calendar)
    }

    var isEmpty: Bool { phase == .loaded && messages.isEmpty && pending.isEmpty }
    var isTooLong: Bool { ChatLogic.isTooLong(draft) }
    /// Text, or a photo with an optional caption; an edited photo's caption may become empty.
    var canSend: Bool {
        if closed != nil || isSaving || isTooLong || isPreparingPhoto { return false }
        return !ChatLogic.isEmpty(draft) || (editing == nil ? draftPhoto != nil : editing?.photo != nil)
    }
    var lengthError: String? {
        isTooLong ? String(localized: "Messages can be at most 2000 characters.", bundle: .ui) : nil
    }

    /// The first name to show above a message; nil until it is known (realtime rows are looked up).
    func authorLabel(_ message: ChatMessage) -> String? {
        if let known = knownNames[message.authorID] { return ChatLogic.displayName(known) }
        return nil
    }

    private func learnNames(from page: [ChatMessage]) {
        for message in page { knownNames.updateValue(message.authorName, forKey: message.authorID) }
    }

    // MARK: The group is gone (rule 20)

    /// My `group_members` row, once known. Its deletion means the group was deleted, or I left or was removed.
    private var membershipID: Int?

    func loadMembershipID() async {
        if membershipID == nil { membershipID = try? await service.membershipID(groupID, me) }
    }

    /// Deletes can't be filtered and carry only the row's id, so everybody's arrive here.
    func membershipEnded(_ id: Int) async {
        guard let membershipID, id == membershipID else { return }
        close(.noAccess)
        await askWhyClosed()
    }

    /// The server answers the same whether the group was deleted or I'm out of it; the list of deleted
    /// groups tells.
    private func askWhyClosed() async {
        guard closed == .noAccess, (try? await service.wasGroupDeleted(groupID)) == true else { return }
        close(.deleted)
    }

    private func close(_ reason: Closed) {
        // Both signs can arrive, in either order; knowing it was deleted wins.
        guard closed != .deleted else { return }
        closed = reason
        pending = []
        draft = ""
        draftPhoto = nil
        editing = nil
        picks = []
        actionError = nil
    }

    /// Closes the chat when the server says I'm not in this group (any more).
    @discardableResult private func closeIfNoAccess(_ error: Error) -> Bool {
        guard ChatLogic.isNoAccess(error) else { return false }
        if closed == nil {
            close(.noAccess)
            Task { await askWhyClosed() }
        }
        return true
    }

    // MARK: Loading

    func load() async {
        if phase != .loaded { phase = .loading }
        if !directoryLoaded {
            directoryLoaded = true
            Task { await loadMentionDirectory() }
        }
        let unread = Task { [service] in try? await service.unread() }
        do {
            let page = try await service.page(groupID, nil, ChatLogic.pageSize)
            learnNames(from: page)
            learnReactions(from: page)
            messages = ChatLogic.merge(messages, page)
            hasMore = ChatLogic.hasMore(afterPageOf: page.count)
            phase = .loaded
            bottomToken += 1
            if let rows = await unread.value, let mine = rows.first(where: { $0.groupID == groupID }), !muteInFlight {
                muted = mine.muted
            }
            await markRead()
        } catch {
            unread.cancel()
            if Task.isCancelled || closeIfNoAccess(error) { return }
            if phase != .loaded { phase = .failed }
        }
    }

    func loadOlder() async {
        guard phase == .loaded, hasMore, olderState != .loading, let first = messages.first else { return }
        olderState = .loading
        do {
            let page = try await service.page(groupID, first.id, ChatLogic.pageSize)
            learnNames(from: page)
            learnReactions(from: page)
            messages = ChatLogic.merge(messages, page)
            hasMore = ChatLogic.hasMore(afterPageOf: page.count)
            olderState = .idle
            anchorRowID = "chat_message_row_\(first.id)"
            anchorToken += 1
        } catch {
            olderState = Task.isCancelled || closeIfNoAccess(error) ? .idle : .failed
        }
    }

    func markRead() async {
        guard phase == .loaded, closed == nil else { return }
        do {
            try await service.markRead(groupID)
            onMarkedRead?()
        } catch { closeIfNoAccess(error) }
    }

    // MARK: Photo (specs/chat-photos.md)

    /// Takes the photo `prepare` returns; false when it couldn't be read.
    func attachPhoto(_ prepare: @Sendable () async -> ChatPhotoDraft?) async -> Bool {
        isPreparingPhoto = true
        defer { isPreparingPhoto = false }
        guard let photo = await prepare() else { return false }
        draftPhoto = photo
        return true
    }

    func removePhoto() { draftPhoto = nil }

    // MARK: Sending (rules 3, 4)

    func send() async {
        guard canSend else { return }
        let body = ChatLogic.trimmed(draft)
        let mentions = directory.isDirect ? [] : MentionText.resolve(body, picked: picks)
        if let editing {
            await save(editing, body: body, mentions: mentions)
            return
        }
        draft = ""
        picks = []
        actionError = nil
        let item = PendingMessage(localID: UUID(), body: body, mentions: mentions, photo: draftPhoto)
        draftPhoto = nil
        pending.append(item)
        bottomToken += 1
        await enqueue(item.localID)
    }

    func retry(_ localID: UUID) async {
        guard let index = pending.firstIndex(where: { $0.localID == localID }),
              case .failed = pending[index].status else { return }
        // Sending from the tap on: a second tap (or the network-return retry) can't queue it again.
        pending[index].status = .sending
        await enqueue(localID)
    }

    /// Messages go out one at a time, in the order they were typed.
    private func enqueue(_ localID: UUID) async {
        let previous = tail
        let task = Task { @MainActor [self] in
            await previous?.value
            await deliver(localID)
        }
        tail = task
        await task.value
    }

    private func deliver(_ localID: UUID) async {
        guard let index = pending.firstIndex(where: { $0.localID == localID }) else { return }
        pending[index].status = .sending
        let body = pending[index].body
        let mentions = pending[index].mentions
        do {
            let sent: ChatMessage
            if let photo = pending[index].photo {
                sent = try await deliverPhoto(photo, localID: localID, body: body, mentions: mentions)
            } else {
                sent = try await service.send(groupID, body, mentions)
            }
            pending.removeAll { $0.localID == localID }
            messages = ChatLogic.merge(messages, [sent])
            if actionError == ChatLogic.rateLimitMessage() { actionError = nil }
            bottomToken += 1
        } catch {
            if closeIfNoAccess(error) { return }
            guard let index = pending.firstIndex(where: { $0.localID == localID }) else { return }
            switch ChatLogic.sendFailure(from: error) {
            case .rateLimited:
                pending[index].status = .failed(rateLimited: true)
                actionError = ChatLogic.rateLimitMessage()
            case .refused(let reason):
                refused(at: index, reason)
            case .other:
                pending[index].status = .failed(rateLimited: false)
            }
        }
    }

    /// Back into an empty composer to change it; otherwise it stays as "Not sent". Never retried by itself.
    private func refused(at index: Int, _ reason: SafetyError) {
        if ChatLogic.isEmpty(draft), draftPhoto == nil, !isPreparingPhoto, editing == nil {
            let item = pending.remove(at: index)
            draft = item.body
            draftPhoto = item.photo
            picks = directory.picks(for: item.mentions)
        } else {
            pending[index].status = .failed(rateLimited: false)
            pending[index].autoRetried = true
        }
        actionError = reason.message
    }

    /// Uploads the file unless an earlier try did, then posts the message (chat-photos rule 5).
    private func deliverPhoto(_ photo: ChatPhotoDraft, localID: UUID, body: String, mentions: [UUID]) async throws -> ChatMessage {
        let path: String
        if let uploaded = pending.first(where: { $0.localID == localID })?.uploadedPath {
            path = uploaded
        } else {
            path = ChatPhoto.newPath(groupID: groupID, authorID: me)
            try await service.uploadPhoto(path, photo.jpeg)
            ChatPhotoStore.shared.seed(path, jpeg: photo.jpeg)
            if let index = pending.firstIndex(where: { $0.localID == localID }) { pending[index].uploadedPath = path }
        }
        return try await service.sendPhoto(groupID, body, mentions, ChatPhotoRef(path: path, width: photo.width, height: photo.height))
    }

    /// Rule 3: when the network comes back, failed messages are retried once, in order.
    func setOnline(_ online: Bool) async {
        let wasOnline = isOnline
        isOnline = online
        guard online, !wasOnline else { return }
        let ids = ChatLogic.autoRetryIDs(pending)
        for id in ids {
            if let i = pending.firstIndex(where: { $0.localID == id }) { pending[i].autoRetried = true; pending[i].status = .sending }
        }
        for id in ids { await enqueue(id) }
    }

    // MARK: Edit and delete (rules 5, 6)

    func beginEdit(_ message: ChatMessage) {
        guard message.authorID == me, !message.isDeleted else { return }
        editing = message
        draft = message.body
        picks = directory.picks(for: message.mentions)
        actionError = nil
    }

    func cancelEdit() {
        editing = nil
        draft = ""
        picks = []
        actionError = nil
    }

    private func save(_ target: ChatMessage, body: String, mentions: [UUID]) async {
        // Saving unchanged text does nothing. Compare scalars: String == treats canonically
        // equivalent text as equal, but the server doesn't.
        if body.unicodeScalars.elementsEqual(target.body.unicodeScalars) && mentions == target.mentions { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let updated = try await service.edit(target.id, body, mentions)
            messages = ChatLogic.merge(messages, [updated])
            if editing?.id == target.id {
                editing = nil
                draft = ""
                picks = []
            }
            actionError = nil
        } catch {
            actionError = ChatLogic.refusal(from: error)?.message ?? String(localized: "Couldn't update your message.", bundle: .ui)
        }
    }

    func delete(_ message: ChatMessage) async {
        do {
            let deleted = try await service.delete(message.id)
            messages = ChatLogic.merge(messages, [deleted])
            reactions[message.id] = nil
            if editing?.id == message.id { cancelEdit() }
            actionError = nil
            if message.photo != nil { Task { [service] in await service.cleanUpPhotos() } }
        } catch {
            actionError = String(localized: "Couldn't delete your message.", bundle: .ui)
        }
    }

    // MARK: Mute (rule 12)

    /// Optimistic; reverts silently on failure.
    func toggleMute() async {
        guard !muteInFlight else { return }
        muteInFlight = true
        defer { muteInFlight = false }
        let target = !muted
        muted = target
        do {
            muted = try await service.setMuted(groupID, target)
        } catch {
            muted = !target
        }
    }

    // MARK: Live (rule 8)

    /// A realtime insert or update (or a row from the server): merged by id, so the echo of my own
    /// send never shows twice.
    func receive(_ message: ChatMessage) async {
        guard message.groupID == groupID else { return }
        let isNew = !messages.contains { $0.id == message.id }
        if isNew {
            // Updates (edits, soft deletes) only apply to rows already shown. A row older than the
            // oldest loaded one belongs to a page that isn't loaded yet: merging it would put it at
            // the top and move the paging cursor past the messages in between.
            if message.editedAt != nil || message.deletedAt != nil { return }
            if hasMore, let first = messages.first, ChatLogic.areInOrder(message, first) { return }
        }
        if isNew, message.authorID == me,
           let echo = pending.firstIndex(where: { ChatLogic.isEcho(message, of: $0) }) {
            pending.remove(at: echo)
        }
        messages = ChatLogic.merge(messages, [message])
        if message.isDeleted { reactions[message.id] = nil }
        if message.isDeleted, editing?.id == message.id { cancelEdit() }
        // Any new row follows the bottom while the user is there, my own included (sent from
        // another device): only the markRead is limited to other people's messages.
        if isNew, isAtBottom { bottomToken += 1 }
        if isNew, message.authorID != me, isVisible { await markRead() }
        await lookUpName(of: message.authorID)
    }

    /// One in-flight lookup per unknown author; a failed lookup leaves the author unknown (retried
    /// by the next row), a missing profile is remembered as "no profile".
    private func lookUpName(of author: UUID) async {
        guard author != me, !knownNames.keys.contains(author), lookingUp.insert(author).inserted else { return }
        defer { lookingUp.remove(author) }
        do {
            let name = try await service.profileName(author)
            if !knownNames.keys.contains(author) { knownNames.updateValue(name, forKey: author) }
        } catch {}
    }

    func startLive() async {
        guard channel == nil else { return }
        // A topic per screen instance: leaving and quickly reopening the chat runs the old screen's
        // stopLive after the new one subscribed, and removing a shared topic would end both.
        let channel = Backend.client.channel("group-chat-\(groupID.uuidString.lowercased())-\(UUID().uuidString.lowercased())")
        let filter = RealtimePostgresFilter.eq("group_id", value: groupID.uuidString.lowercased())
        let inserts = channel.postgresChange(InsertAction.self, table: "group_messages", filter: filter)
        let updates = channel.postgresChange(UpdateAction.self, table: "group_messages", filter: filter)
        // Reactions (R5): this group's inserts; deletes can't be filtered (the old record is the primary key).
        let reactionInserts = channel.postgresChange(InsertAction.self, table: "group_message_reactions", filter: filter)
        let reactionDeletes = channel.postgresChange(DeleteAction.self, table: "group_message_reactions")
        // Rule 20. Only the deleted row's id arrives, and it can't be filtered either.
        let memberDeletes = channel.postgresChange(DeleteAction.self, table: "group_members")
        self.channel = channel
        listeners = [
            Task { [weak self] in
                for await action in inserts { if let m = ChatModel.decode(action.record) { await self?.receive(m) } }
            },
            Task { [weak self] in
                for await action in updates { if let m = ChatModel.decode(action.record) { await self?.receive(m) } }
            },
            Task { [weak self] in
                for await action in reactionInserts {
                    guard let decoded = ReactionLogic.decode(action.record, itemKey: "message_id") else { continue }
                    self?.applyReaction(decoded.reaction, to: decoded.itemID, added: true)
                }
            },
            Task { [weak self] in
                for await action in reactionDeletes {
                    guard let decoded = ReactionLogic.decode(action.oldRecord, itemKey: "message_id") else { continue }
                    self?.applyReaction(decoded.reaction, to: decoded.itemID, added: false)
                }
            },
            Task { [weak self] in
                for await action in memberDeletes {
                    if let id = action.oldRecord["id"]?.intValue { await self?.membershipEnded(id) }
                }
            },
            Task { [weak self] in await self?.loadMembershipID() },
        ]
        try? await channel.subscribeWithError()
    }

    func stopLive() async {
        listeners.forEach { $0.cancel() }
        listeners = []
        if let channel { await Backend.client.removeChannel(channel) }
        channel = nil
    }

    /// A realtime record (no `author_name`). Timestamps look like `2026-12-08T10:00:00.123456+00:00`.
    nonisolated static func decode(_ record: [String: AnyJSON]) -> ChatMessage? {
        guard let data = try? JSONEncoder().encode(record) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: text) { return date }
            if let date = ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(text)"))
        }
        return try? decoder.decode(ChatMessage.self, from: data)
    }

    // MARK: Presence (rule 13)

    /// While the chat is visible and the app is active: tell the server every 30 s. Cancel to stop.
    func runPresence() async {
        while !Task.isCancelled, closed == nil {
            // Also how a deletion that realtime missed is noticed (rule 20).
            do { try await service.setOpen(groupID, true) } catch { if closeIfNoAccess(error) { return } }
            try? await clock.sleep(presenceInterval)
        }
    }

    /// Disappearing or going to the background: best effort, errors ignored.
    func deactivate() {
        isVisible = false
        let service = service, groupID = groupID
        Task { try? await service.setOpen(groupID, false) }
    }
}
