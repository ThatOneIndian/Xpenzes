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

        /// The `params` fields the comment notification needs; anything else in the JSON is ignored.
        struct Params: Equatable, Sendable, Decodable {
            /// True when the JSON has a `sender` key at all (null counts); absent means a malformed row.
            var senderPresent: Bool
            var sender: String?
            var description: String?
            var preview: String?

            enum CodingKeys: String, CodingKey { case sender, description, preview }

            init(senderPresent: Bool = true, sender: String? = nil, description: String? = nil, preview: String? = nil) {
                self.senderPresent = senderPresent
                self.sender = sender
                self.description = description
                self.preview = preview
            }

            /// Lenient: a field of the wrong type is treated as missing, never a failed load.
            init(from decoder: Decoder) throws {
                let c = try? decoder.container(keyedBy: CodingKeys.self)
                senderPresent = c?.contains(.sender) ?? false
                sender = (try? c?.decodeIfPresent(String.self, forKey: .sender)) ?? nil
                description = (try? c?.decodeIfPresent(String.self, forKey: .description)) ?? nil
                preview = (try? c?.decodeIfPresent(String.self, forKey: .preview)) ?? nil
            }
        }

        private var isComment: Bool { kind == "comment" }

        /// A comment notification with everything it needs to render its sentence.
        private var comment: (sender: String?, description: String, preview: String)? {
            guard isComment, let params, params.senderPresent,
                  let description = params.description, let preview = params.preview else { return nil }
            return (params.sender, description, preview)
        }

        /// The text shown under the title. User text goes in as format arguments only.
        var text: String {
            guard let comment else { return message }
            let name: String
            if comment.sender == "Deleted user" {
                name = String(localized: "Deleted user", bundle: .ui)
            } else if let first = comment.sender?.split(whereSeparator: \.isWhitespace).first {
                name = String(first)
            } else {
                name = String(localized: "Someone", bundle: .ui)
            }
            return String(localized: "\(name) commented on \"\(comment.description)\": \(comment.preview)", bundle: .ui)
        }

        /// Legacy NOTIF_STYLES titles.
        var title: String {
            if isComment { return String(localized: "New Comment", bundle: .ui) }
            return switch type {
            case "expense": String(localized: "New Expense", bundle: .ui)
            case "settlement": String(localized: "Payment Received", bundle: .ui)
            case "reminder": String(localized: "Payment Reminder", bundle: .ui)
            default: String(localized: "Update", bundle: .ui)
            }
        }

        var systemImage: String {
            if isComment { return "bubble.left" }
            return switch type {
            case "expense": "receipt"
            case "settlement": "banknote"
            case "reminder": "bell"
            default: "info.circle"
            }
        }
    }

    struct Inbox: Equatable, Sendable {
        var friendRequests: [FriendRequest] = []
        var groupInvites: [GroupInvite] = []
        var items: [Item] = []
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
        let channel = Backend.client.channel("notifications-\(userID.uuidString.lowercased())")
        let changes = channel.postgresChange(AnyAction.self, table: "notifications",
                                             filter: .eq("user_id", value: userID.uuidString.lowercased()))
        self.channel = channel
        listener = Task { [weak self] in for await _ in changes { await self?.refresh() } }
        try? await channel.subscribeWithError()
    }

    func refresh() async {
        guard let userID else { return }
        if let count = try? await NotificationsAPI.unreadCount(userID: userID) { unread = count }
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

    var body: some View {
        NavigationStack {
            List {
                if let error { MessageText(text: error, kind: .error).listRowBackground(Color.clear) }
                Section("Friend requests") {
                    if inbox.friendRequests.isEmpty { empty("No pending friend requests.") }
                    ForEach(inbox.friendRequests) { r in
                        row(title: r.name, subtitle: "wants to be friends", systemImage: "person.crop.circle.badge.plus") {
                            actionButtons(accept: "friend_request_accept_\(r.id)", decline: "friend_request_decline_\(r.id)",
                                          onAccept: { try await NotificationsAPI.acceptFriend(r, me: session.userID!) },
                                          onDecline: { try await NotificationsAPI.declineFriend(r) })
                        }
                    }
                }
                Section("Group invites") {
                    if inbox.groupInvites.isEmpty { empty("No pending group invites.") }
                    ForEach(inbox.groupInvites) { i in
                        row(title: i.groupName, subtitle: "invited you to join", systemImage: "person.3") {
                            actionButtons(accept: "group_invite_accept_\(i.id)", decline: "group_invite_decline_\(i.id)",
                                          onAccept: { try await NotificationsAPI.acceptInvite(i) },
                                          onDecline: { try await NotificationsAPI.declineInvite(i) })
                        }
                    }
                }
                Section("Recent activity") {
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
                        // .contain keeps the Dismiss button's own ID (notification_dismiss_<id>) reachable.
                        .screenIdentifier("notification_row_\(item.id)")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .overlay { if !loaded && error == nil { ProgressView() } }
            .screenBackground()
            .navigationTitle("Notifications")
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
            inbox = try await NotificationsAPI.load(userID: me)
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
