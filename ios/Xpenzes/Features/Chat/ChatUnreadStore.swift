import Foundation
import Observation
import Supabase

/// Runs `action` at most once per `interval`: the first trigger runs at once, triggers during the
/// wait collapse into one trailing run (specs/group-chat.md rule 11).
@MainActor
final class Throttle {
    private let interval: Duration
    private let action: @MainActor () async -> Void
    private var lastRun: ContinuousClock.Instant?
    private var scheduled: Task<Void, Never>?

    init(interval: Duration = .seconds(1), action: @escaping @MainActor () async -> Void) {
        self.interval = interval
        self.action = action
    }

    func trigger() {
        guard scheduled == nil else { return }
        let wait = lastRun.map { max(.zero, interval - ($0.duration(to: .now))) } ?? .zero
        scheduled = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard let self, !Task.isCancelled else { return }
            self.lastRun = .now
            self.scheduled = nil
            await self.action()
        }
    }

    func cancel() {
        scheduled?.cancel()
        scheduled = nil
    }
}

/// Unread counts and mute flags for all my groups: one `get_group_chat_unread()` call, refreshed on
/// appear and on realtime events, at most once a second (rule 11). Shared by the Groups tab and
/// group detail.
@Observable @MainActor
final class ChatUnreadStore {
    private(set) var rows: [UUID: ChatUnreadRow] = [:]

    private var fetch: @Sendable () async throws -> [ChatUnreadRow]
    private var throttle: Throttle?
    private var channel: RealtimeChannelV2?
    private var listener: Task<Void, Never>?
    private var userID: UUID?

    init(interval: Duration = .seconds(1), fetch: @escaping @Sendable () async throws -> [ChatUnreadRow] = { try await ChatAPI.unread() }) {
        self.fetch = fetch
        self.throttle = Throttle(interval: interval) { [weak self] in await self?.reload() }
    }

    func count(for groupID: UUID) -> Int { rows[groupID]?.unreadCount ?? 0 }

    /// Ask for fresh counts (throttled).
    func refresh() { throttle?.trigger() }

    /// The chat just marked the group read: show 0 now, the next refresh confirms it.
    func markReadLocally(_ groupID: UUID) {
        guard let row = rows[groupID] else { return }
        rows[groupID] = ChatUnreadRow(groupID: groupID, unreadCount: 0, muted: row.muted, lastMessageAt: row.lastMessageAt)
    }

    func reload() async {
        if let fresh = try? await fetch() {
            rows = Dictionary(fresh.map { ($0.groupID, $0) }, uniquingKeysWith: { _, last in last })
        }
    }

    /// Subscribes to `group-chat-unread-<userId>`; safe to call again for the same user.
    func start(userID: UUID) async {
        guard self.userID != userID else { return }
        await stop()
        self.userID = userID
        refresh()
        let channel = Backend.client.channel("group-chat-unread-\(userID.uuidString.lowercased())")
        // RLS limits the events to my groups, so no filter.
        let inserts = channel.postgresChange(InsertAction.self, table: "group_messages")
        let updates = channel.postgresChange(UpdateAction.self, table: "group_messages")
        self.channel = channel
        listener = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { for await _ in inserts { await self?.refresh() } }
                group.addTask { for await _ in updates { await self?.refresh() } }
            }
        }
        try? await channel.subscribeWithError()
    }

    func stop() async {
        listener?.cancel()
        listener = nil
        throttle?.cancel()
        if let channel { await Backend.client.removeChannel(channel) }
        channel = nil
        userID = nil
        rows = [:]
    }
}
