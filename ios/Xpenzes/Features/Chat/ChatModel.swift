import Foundation
import Observation
import Supabase

/// State of one group's chat screen (specs/group-chat.md).
@Observable @MainActor
final class ChatModel {
    enum Phase: Equatable { case loading, loaded, failed }
    enum OlderState: Equatable { case idle, loading, failed }

    let groupID: UUID
    let me: UUID

    private(set) var phase: Phase = .loading
    /// Server messages, oldest first.
    private(set) var messages: [ChatMessage] = []
    private(set) var pending: [PendingMessage] = []
    /// Older pages may exist (false once a page came back shorter than 50).
    private(set) var hasMore = false
    private(set) var olderState: OlderState = .idle
    var draft = ""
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
    private let presenceInterval: Duration
    private let clock: ChatClock
    /// Authors whose name lookup is running (one lookup per author, however many rows arrive).
    private var lookingUp: Set<UUID> = []
    private var tail: Task<Void, Never>?
    private var muteInFlight = false
    private var channel: RealtimeChannelV2?
    private var listeners: [Task<Void, Never>] = []

    init(groupID: UUID, me: UUID, service: ChatService = .live, presenceInterval: Duration = .seconds(30),
         clock: ChatClock = .live) {
        self.clock = clock
        self.groupID = groupID
        self.me = me
        self.service = service
        self.presenceInterval = presenceInterval
    }

    // MARK: Derived

    func rows(now: Date = .now, calendar: Calendar = .current) -> [ChatRow] {
        ChatLogic.rows(messages: messages, pending: pending, me: me, now: now, calendar: calendar)
    }

    var isEmpty: Bool { phase == .loaded && messages.isEmpty && pending.isEmpty }
    var isTooLong: Bool { ChatLogic.isTooLong(draft) }
    var canSend: Bool { !isSaving && ChatLogic.isValid(draft) }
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

    // MARK: Loading

    func load() async {
        if phase != .loaded { phase = .loading }
        let unread = Task { [service] in try? await service.unread() }
        do {
            let page = try await service.page(groupID, nil, ChatLogic.pageSize)
            learnNames(from: page)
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
            if Task.isCancelled { return }
            if phase != .loaded { phase = .failed }
        }
    }

    func loadOlder() async {
        guard phase == .loaded, hasMore, olderState != .loading, let first = messages.first else { return }
        olderState = .loading
        do {
            let page = try await service.page(groupID, first.id, ChatLogic.pageSize)
            learnNames(from: page)
            messages = ChatLogic.merge(messages, page)
            hasMore = ChatLogic.hasMore(afterPageOf: page.count)
            olderState = .idle
            anchorRowID = "chat_message_row_\(first.id)"
            anchorToken += 1
        } catch {
            olderState = Task.isCancelled ? .idle : .failed
        }
    }

    func markRead() async {
        guard phase == .loaded else { return }
        if (try? await service.markRead(groupID)) != nil { onMarkedRead?() }
    }

    // MARK: Sending (rules 3, 4)

    func send() async {
        guard canSend else { return }
        let body = ChatLogic.trimmed(draft)
        if let editing {
            await save(editing, body: body)
            return
        }
        draft = ""
        actionError = nil
        let item = PendingMessage(localID: UUID(), body: body)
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
        do {
            let sent = try await service.send(groupID, body)
            pending.removeAll { $0.localID == localID }
            messages = ChatLogic.merge(messages, [sent])
            if actionError == ChatLogic.rateLimitMessage() { actionError = nil }
            bottomToken += 1
        } catch {
            guard let index = pending.firstIndex(where: { $0.localID == localID }) else { return }
            switch ChatLogic.sendFailure(from: error) {
            case .rateLimited:
                pending[index].status = .failed(rateLimited: true)
                actionError = ChatLogic.rateLimitMessage()
            case .other:
                pending[index].status = .failed(rateLimited: false)
            }
        }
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
        actionError = nil
    }

    func cancelEdit() {
        editing = nil
        draft = ""
        actionError = nil
    }

    private func save(_ target: ChatMessage, body: String) async {
        // Saving unchanged text does nothing. Compare scalars: String == treats canonically
        // equivalent text as equal, but the server doesn't.
        if body.unicodeScalars.elementsEqual(target.body.unicodeScalars) { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let updated = try await service.edit(target.id, body)
            messages = ChatLogic.merge(messages, [updated])
            if editing?.id == target.id {
                editing = nil
                draft = ""
            }
            actionError = nil
        } catch {
            actionError = String(localized: "Couldn't update your message.", bundle: .ui)
        }
    }

    func delete(_ message: ChatMessage) async {
        do {
            let deleted = try await service.delete(message.id)
            messages = ChatLogic.merge(messages, [deleted])
            if editing?.id == message.id { cancelEdit() }
            actionError = nil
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
           let echo = pending.firstIndex(where: { $0.status == .sending && $0.body == message.body }) {
            pending.remove(at: echo)
        }
        messages = ChatLogic.merge(messages, [message])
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
        self.channel = channel
        listeners = [
            Task { [weak self] in
                for await action in inserts { if let m = ChatModel.decode(action.record) { await self?.receive(m) } }
            },
            Task { [weak self] in
                for await action in updates { if let m = ChatModel.decode(action.record) { await self?.receive(m) } }
            },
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
        while !Task.isCancelled {
            try? await service.setOpen(groupID, true)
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
