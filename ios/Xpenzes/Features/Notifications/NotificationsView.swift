import SwiftUI
import Supabase

enum NotificationsAPI {
    struct FriendRequest: Identifiable, Equatable, Sendable {
        let id: Int          // friends row id
        let senderID: UUID
        let name: String
        let username: String?
    }

    struct GroupInvite: Identifiable, Equatable, Sendable {
        let id: Int          // group_members row id
        let groupName: String
    }

    struct Item: Identifiable, Equatable, Sendable {
        let id: Int
        let type: String
        let message: String
        let createdAt: Date
        let isRead: Bool
        /// Localization rules 10-11: render from `kind` + `params` when known, else `message`.
        var kind: String? = nil
        var params: Params? = nil

        typealias Params = NotificationParams

        private var rendered: NotificationRenderer.Output {
            NotificationRenderer.render(kind: kind, type: type, message: message, params: params)
        }

        /// The text shown under the title: rendered from kind + params, else `message`.
        var text: String { rendered.text }
        /// By known kind, else legacy NOTIF_STYLES by type.
        var title: String { rendered.title }
        var systemImage: String { rendered.systemImage }
        /// notifications.md P13: a comment row opens its expense when tapped.
        var commentTarget: CommentTarget? { CommentTarget.from(kind: kind, params: params) }
    }

    struct Inbox: Equatable, Sendable {
        var friendRequests: [FriendRequest] = []
        var groupInvites: [GroupInvite] = []
        var items: [Item] = []

        /// Rule 7: without the notification rows up to `id`. Requests, invites and newer rows stay.
        func clearing(upTo id: Int) -> Inbox {
            var copy = self
            copy.items.removeAll { $0.id <= id }
            return copy
        }

        /// Rule 7: a failed "Clear all" puts its rows back, keeping any that arrived meanwhile.
        func restoring(_ cleared: [Item]) -> Inbox {
            var copy = self
            let present = Set(items.map(\.id))
            copy.items = (items + cleared.filter { !present.contains($0.id) }).sorted { $0.createdAt > $1.createdAt }
            return copy
        }
    }

    /// Rule 1: incoming pending friend requests, my pending group invites, my notifications.
    static func load(userID: UUID) async throws -> Inbox {
        struct RequestRow: Decodable {
            struct Profile: Decodable { let full_name: String?; let username: String? }
            let id: Int
            let user_id: UUID
            let profiles: Profile?
        }
        struct InviteRow: Decodable {
            struct Group: Decodable { let name: String? }
            let id: Int
            let groups: Group?
        }
        struct ItemRow: Decodable {
            let id: Int; let type: String; let message: String; let created_at: Date; let is_read: Bool?
            let kind: String?; let params: Item.Params?
        }
        let client = Backend.client
        async let requests: [RequestRow] = client.from("friends")
            .select("id, user_id, profiles!friends_user_id_fkey(full_name, username)")
            .eq("friend_id", value: userID).eq("status", value: "pending").execute().value
        async let invites: [InviteRow] = client.from("group_members")
            .select("id, groups(name)").eq("user_id", value: userID).eq("status", value: "pending").execute().value
        async let items: [ItemRow] = client.from("notifications")
            .select("id, type, message, created_at, is_read, kind, params").eq("user_id", value: userID)
            .order("created_at", ascending: false).limit(100).execute().value
        return Inbox(
            friendRequests: try await requests.map {
                FriendRequest(id: $0.id, senderID: $0.user_id, name: $0.profiles?.full_name?.nilIfBlank ?? String(localized: "Unknown", bundle: .ui), username: $0.profiles?.username)
            },
            groupInvites: try await invites.map { GroupInvite(id: $0.id, groupName: $0.groups?.name?.nilIfBlank ?? String(localized: "Unknown Group", bundle: .ui)) },
            items: try await items.map { Item(id: $0.id, type: $0.type, message: $0.message, createdAt: $0.created_at, isRead: $0.is_read ?? false,
                                 kind: $0.kind, params: $0.params) })
    }

    /// P13: the expense a tapped comment push points at, read from my own notification row.
    /// Nil when the row is gone (comment or expense deleted, row dismissed) or has no usable target.
    static func commentTarget(notificationID: Int) async throws -> CommentTarget? {
        struct Row: Decodable { let kind: String?; let params: NotificationParams? }
        let rows: [Row] = try await Backend.client.from("notifications").select("kind, params")
            .eq("id", value: notificationID).limit(1).execute().value
        return rows.first.flatMap { CommentTarget.from(kind: $0.kind, params: $0.params) }
    }

    /// Rule 4: opening the tab marks everything read.
    static func markAllRead(userID: UUID) async throws {
        try await Backend.client.from("notifications").update(["is_read": true])
            .eq("user_id", value: userID).eq("is_read", value: false).execute()
    }

    /// friends.md rule 3: accept the incoming row, then make sure mine exists as accepted.
    static func acceptFriend(_ request: FriendRequest, me: UUID) async throws {
        try await Backend.client.from("friends").update(["status": "accepted"]).eq("id", value: request.id).execute()
        struct Row: Decodable { let id: Int }
        let mine: [Row] = try await Backend.client.from("friends").select("id")
            .eq("user_id", value: me).eq("friend_id", value: request.senderID).execute().value
        if let row = mine.first {
            try await Backend.client.from("friends").update(["status": "accepted"]).eq("id", value: row.id).execute()
        } else {
            struct New: Encodable { let user_id: UUID; let friend_id: UUID; let status: String }
            try await Backend.client.from("friends").insert(New(user_id: me, friend_id: request.senderID, status: "accepted")).execute()
        }
    }

    static func declineFriend(_ request: FriendRequest) async throws {
        try await Backend.client.from("friends").delete().eq("id", value: request.id).execute()
    }

    static func acceptInvite(_ invite: GroupInvite) async throws {
        try await Backend.client.from("group_members").update(["status": "accepted"]).eq("id", value: invite.id).execute()
    }

    static func declineInvite(_ invite: GroupInvite) async throws {
        try await Backend.client.from("group_members").delete().eq("id", value: invite.id).execute()
    }

    static func dismiss(_ item: Item) async throws {
        try await Backend.client.from("notifications").delete().eq("id", value: item.id).execute()
    }

    /// Rule 7: every row of mine up to `id`, also those beyond the 100 the list loads.
    static func clearAll(userID: UUID, upTo id: Int) async throws {
        try await Backend.client.from("notifications").delete()
            .eq("user_id", value: userID).lte("id", value: id).execute()
    }

    static func unreadCount(userID: UUID) async throws -> Int {
        let response = try await Backend.client.from("notifications")
            .select("id", head: true, count: .exact).eq("user_id", value: userID).eq("is_read", value: false)
            .execute()
        return response.count ?? 0
    }
}

/// Unread badge for the Notifications tab, kept live over Realtime (rule 5).
@Observable @MainActor
final class NotificationBadge {
    private(set) var unread = 0
    private var channel: RealtimeChannelV2?
    private var listener: Task<Void, Never>?
    private var userID: UUID?

    func start(userID: UUID) async {
        guard self.userID != userID else { return }
        await stop()
        self.userID = userID
        await refresh()
        let channel = Backend.client.channel("notifications-\(userID.uuidString.lowercased())-\(UUID().uuidString.lowercased())")
        let changes = channel.postgresChange(AnyAction.self, table: "notifications",
                                             filter: .eq("user_id", value: userID.uuidString.lowercased()))
        self.channel = channel
        listener = Task { [weak self] in for await _ in changes { await self?.refresh() } }
        try? await channel.subscribeWithError()
    }

    func refresh() async {
        guard let userID else { return }
        if let count = try? await NotificationsAPI.unreadCount(userID: userID) {
            if self.userID == userID { unread = count } // not after signing out or switching accounts meanwhile
        }
    }

    func clear() { unread = 0 }

    func stop() async {
        listener?.cancel()
        listener = nil
        if let channel { await Backend.client.removeChannel(channel) }
        channel = nil
        userID = nil
        unread = 0
    }
}

struct NotificationsView: View {
    @Environment(SessionStore.self) private var session
    @Environment(NotificationBadge.self) private var badge
    @Environment(AppRouter.self) private var router
    @State private var inbox = NotificationsAPI.Inbox()
    @State private var loaded = false
    @State private var error: String?
    @State private var safety: SafetyRequest?
    /// Newest row when "Clear all" was tapped; non-nil while the confirmation shows.
    @State private var confirmClearUpTo: Int?
    /// Rows up to this id are cleared, so a load that was already running can't bring them back.
    @State private var clearedUpTo: Int?

    var body: some View {
        NavigationStack {
            List {
                if let error { MessageText(text: error, kind: .error).listRowBackground(Color.clear) }
                Section(header: Text("Friend requests").foregroundStyle(Theme.Colors.textMuted)) {
                    if inbox.friendRequests.isEmpty { empty("No pending friend requests.") }
                    ForEach(inbox.friendRequests) { r in
                        row(title: r.name, subtitle: "wants to be friends", systemImage: "person.crop.circle.badge.plus") {
                            actionButtons(accept: "friend_request_accept_\(r.id)", decline: "friend_request_decline_\(r.id)",
                                          onAccept: { try await NotificationsAPI.acceptFriend(r, me: session.userID!) },
                                          onDecline: { try await NotificationsAPI.declineFriend(r) })
                            PersonMenuButton(person: SafetyPerson(id: r.senderID, name: r.name), request: $safety)
                        }
                    }
                }
                Section(header: Text("Group invites").foregroundStyle(Theme.Colors.textMuted)) {
                    if inbox.groupInvites.isEmpty { empty("No pending group invites.") }
                    ForEach(inbox.groupInvites) { i in
                        row(title: i.groupName, subtitle: "invited you to join", systemImage: "person.3") {
                            actionButtons(accept: "group_invite_accept_\(i.id)", decline: "group_invite_decline_\(i.id)",
                                          onAccept: { try await NotificationsAPI.acceptInvite(i) },
                                          onDecline: { try await NotificationsAPI.declineInvite(i) })
                        }
                    }
                }
                Section(header: activityHeader) {
                    if inbox.items.isEmpty { empty("No recent activity.") }
                    ForEach(inbox.items) { item in
                        row(title: item.title, subtitle: item.text, systemImage: item.systemImage,
                            date: item.createdAt, unread: !item.isRead) {
                            Button {
                                inbox.items.removeAll { $0.id == item.id } // optimistic, like legacy
                                Task { try? await NotificationsAPI.dismiss(item) }
                            } label: { Image(systemName: "xmark").foregroundStyle(Theme.Colors.textMuted) }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Dismiss")
                                .accessibilityIdentifier("notification_dismiss_\(item.id)")
                        }
                        // P13: a comment row opens its expense. The dismiss button keeps its own tap.
                        .contentShape(Rectangle())
                        .onTapGesture { if let target = item.commentTarget { router.open(.expense(groupID: target.groupID, expenseID: target.expenseID)) } }
                        .accessibilityAddTraits(item.commentTarget != nil ? .isButton : [])
                        // .contain keeps the Dismiss button's own ID (notification_dismiss_<id>) reachable.
                        .screenIdentifier("notification_row_\(item.id)")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .overlay { if !loaded && error == nil { ProgressView() } }
            .screenBackground()
            .navigationTitle("Notifications")
            .safetyDialogs($safety) { Task { await load() } }
            .refreshable { await load() }
            .accessibilityIdentifier("notifications_list")
        }
        .onAppear { Task { await load() } }
        // A new notification while this tab is showing: reload so the row appears (and is marked read).
        // Only while selected: the tab stays alive behind the others, and loading marks rows read.
        .onChange(of: badge.unread) { _, unread in
            if unread > 0 && router.selectedTab == .notifications { Task { await load() } }
        }
        .screenIdentifier("notifications_screen")
    }

    private func load() async {
        guard let me = session.userID else { loaded = true; return }
        do {
            let fresh = try await NotificationsAPI.load(userID: me)
            inbox = clearedUpTo.map { fresh.clearing(upTo: $0) } ?? fresh
            error = nil
            loaded = true
            // Rule 4: viewing the list marks it read; the badge clears.
            if inbox.items.contains(where: { !$0.isRead }) {
                try? await NotificationsAPI.markAllRead(userID: me)
            }
            badge.clear()
        } catch {
            self.error = AuthAPIError.from(error).userMessage
            loaded = true
        }
    }

    /// Rule 7: optimistic; the rows come back with the error if the delete fails.
    private func clearAll(upTo id: Int) async {
        guard let me = session.userID else { return }
        let cleared = inbox.items.filter { $0.id <= id }
        let previous = clearedUpTo
        clearedUpTo = id
        inbox = inbox.clearing(upTo: id)
        error = nil
        do {
            try await NotificationsAPI.clearAll(userID: me, upTo: id)
            await badge.refresh()
        } catch {
            clearedUpTo = previous
            inbox = inbox.restoring(cleared)
            self.error = AuthAPIError.from(error).userMessage
        }
    }

    private var activityHeader: some View {
        HStack {
            Text("Recent activity").foregroundStyle(Theme.Colors.textMuted)
            Spacer()
            if let newest = inbox.items.map(\.id).max() {
                Button("Clear all") { confirmClearUpTo = newest }
                    .font(Theme.body(Theme.FontSize.small, .semibold))
                    .foregroundStyle(Theme.Colors.accent)
                    .buttonStyle(.borderless)
                    .textCase(nil)
                    .accessibilityIdentifier("notifications_clear_all_button")
                    .confirmationDialog("Clear all notifications?",
                                        isPresented: Binding(get: { confirmClearUpTo != nil }, set: { if !$0 { confirmClearUpTo = nil } }),
                                        titleVisibility: .visible, presenting: confirmClearUpTo) { id in
                        Button("Clear all", role: .destructive) { Task { await clearAll(upTo: id) } }
                            .accessibilityIdentifier("notifications_clear_all_confirm")
                        Button("Cancel", role: .cancel) {}
                    } message: { _ in
                        Text("This can't be undone. Friend requests and group invites stay.")
                    }
            }
        }
    }

    private func empty(_ text: LocalizedStringKey) -> some View {
        Text(text).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
            .listRowBackground(Theme.Colors.surface)
    }

    private func row<Trailing: View>(title: String, subtitle: String, systemImage: String, date: Date? = nil, unread: Bool = false,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage).foregroundStyle(Theme.Colors.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title).font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.text)
                    if unread { Circle().fill(Theme.Colors.accent).frame(width: 7, height: 7) }
                }
                Text(subtitle).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                if let date {
                    Text(date.formatted(.relative(presentation: .named).locale(L10n.locale)))
                        .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                }
            }
            Spacer()
            trailing()
        }
        .listRowBackground(Theme.Colors.surface)
    }

    private func actionButtons(accept: String, decline: String,
                               onAccept: @escaping () async throws -> Void,
                               onDecline: @escaping () async throws -> Void) -> some View {
        HStack(spacing: 14) {
            Button { Task { await run(onAccept) } } label: { Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(Theme.Colors.success) }
                .buttonStyle(.borderless).accessibilityLabel("Accept").accessibilityIdentifier(accept)
            Button { Task { await run(onDecline) } } label: { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Theme.Colors.danger) }
                .buttonStyle(.borderless).accessibilityLabel("Decline").accessibilityIdentifier(decline)
        }
    }

    private func run(_ action: () async throws -> Void) async {
        do { try await action(); await load() }
        catch { self.error = AuthAPIError.from(error).userMessage }
    }
}
