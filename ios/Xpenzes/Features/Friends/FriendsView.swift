import SwiftUI
import Supabase

enum FriendsAPI {
    struct Friend: Identifiable, Equatable, Sendable {
        let id: UUID
        let fullName: String
        let username: String?
    }

    enum RequestResult: Equatable { case sent, alreadyFriends, alreadyPending }

    /// Rule 1: my accepted rows, joined to profiles.
    static func friends(userID: UUID) async throws -> [Friend] {
        try await GroupsAPI.friends(userID: userID).map {
            Friend(id: $0.id, fullName: $0.full_name?.nilIfBlank ?? String(localized: "Unknown User", bundle: .ui), username: $0.username)
        }
    }

    /// Characters that would change the meaning of a PostgREST `or(...)` filter.
    static func sanitizedQuery(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).filter { !",()*%\\:\"".contains($0) })
    }

    /// Rule 2: search by username or name (case-insensitive), excluding me, 10 results.
    static func search(_ text: String, me: UUID) async throws -> [FriendProfile] {
        let q = sanitizedQuery(text)
        guard !q.isEmpty else { return [] }
        return try await Backend.client.from("profiles")
            .select("id, full_name, username")
            .or("username.ilike.*\(q)*,full_name.ilike.*\(q)*")
            .neq("id", value: me).limit(10)
            .execute().value
    }

    /// Rule 2: an existing row either way means "already friends" or "already pending".
    static func sendRequest(to other: UUID, me: UUID) async throws -> RequestResult {
        struct Row: Decodable { let status: String? }
        let existing: [Row] = try await Backend.client.from("friends").select("status")
            .or("and(user_id.eq.\(me),friend_id.eq.\(other)),and(user_id.eq.\(other),friend_id.eq.\(me))")
            .execute().value
        if !existing.isEmpty {
            return existing.contains { $0.status == "accepted" } ? .alreadyFriends : .alreadyPending
        }
        struct NewRow: Encodable { let user_id: UUID; let friend_id: UUID; let status: String }
        try await Backend.client.from("friends").insert(NewRow(user_id: me, friend_id: other, status: "pending")).execute()
        return .sent
    }

    /// Rule 5: delete both rows.
    static func remove(_ friend: UUID, me: UUID) async throws {
        // One request, so it can't stop halfway and leave one of us still a friend.
        try await Backend.client.from("friends").delete()
            .or("and(user_id.eq.\(me),friend_id.eq.\(friend)),and(user_id.eq.\(friend),friend_id.eq.\(me))").execute()
    }

    /// Rule 4: the hidden two-person group used for 1:1 expenses.
    static func directGroup(with friend: UUID) async throws -> UUID {
        try await Backend.client.rpc("get_or_create_direct_group", params: ["p_friend": friend]).execute().value
    }
}

struct DirectExpenseTarget: Identifiable, Hashable { let id: UUID }

struct FriendsView: View {
    @Environment(SessionStore.self) private var session
    @State private var friends: [FriendsAPI.Friend]?
    @State private var error: String?
    @State private var toRemove: FriendsAPI.Friend?
    @State private var opening: UUID?
    @State private var directGroup: DirectExpenseTarget?
    @State private var safety: SafetyRequest?

    var body: some View {
        List {
            if let error { MessageText(text: error, kind: .error).listRowBackground(Color.clear) }
            if friends?.isEmpty == true {
                Text("No friends yet. Add someone by their username.")
                    .foregroundStyle(Theme.Colors.textMuted).listRowBackground(Color.clear)
            }
            ForEach(friends ?? []) { friend in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(friend.fullName).font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text)
                        if let u = friend.username { Text("@\(u)").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted) }
                    }
                    Spacer()
                    if opening == friend.id {
                        ProgressView()
                    } else {
                        Button { Task { await openDirectExpense(friend) } } label: { Image(systemName: "plus.circle.fill").font(.title2) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Add expense with \(friend.fullName)")
                            .accessibilityIdentifier("friend_add_expense_button_\(friend.id.uuidString.lowercased())")
                    }
                    PersonMenuButton(person: SafetyPerson(id: friend.id, name: friend.fullName), request: $safety)
                }
                .listRowBackground(Theme.Colors.surface)
                // A container, so the add-expense and remove buttons keep their own IDs.
                .screenIdentifier("friend_row_\(friend.id.uuidString.lowercased())")
                .swipeActions {
                    Button("Remove", role: .destructive) { toRemove = friend }
                        .tint(Theme.Colors.danger)
                        .accessibilityIdentifier("friend_remove_button_\(friend.id.uuidString.lowercased())")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .overlay { if friends == nil && error == nil { ProgressView() } }
        .accessibilityIdentifier("friends_list")
        .screenBackground()
        .navigationTitle("Friends")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { AddFriendView() } label: { Image(systemName: "person.badge.plus") }
                    .accessibilityLabel("Add friend")
                    .accessibilityIdentifier("add_friend_button")
            }
        }
        .safetyDialogs($safety) { Task { await load() } }
        .refreshable { await load() }
        .task { await load() }
        .navigationDestination(item: $directGroup) { AddExpenseView(groupID: $0.id, expenseID: nil) }
        .confirmationDialog("Remove friend?", isPresented: .constant(toRemove != nil), presenting: toRemove) { friend in
            Button("Remove \(friend.fullName)", role: .destructive) { Task { await remove(friend) } }
            Button("Cancel", role: .cancel) { toRemove = nil }
        } message: { _ in Text("Your shared expenses stay; you just won't be friends any more.") }
        // A one-child wrapper collapses into the List, so the screen ID can't sit on a container
        // around friends_list; a full-size marker behind the list carries it instead. It's a
        // container (not a leaf element) so VoiceOver doesn't stop on it.
        .background { Color.clear.accessibilityElement(children: .contain).accessibilityIdentifier("friends_screen") }
    }

    private func load() async {
        guard let me = session.userID else { friends = []; return }
        do { friends = try await FriendsAPI.friends(userID: me); error = nil }
        catch { self.error = AuthAPIError.from(error).userMessage }
    }

    private func remove(_ friend: FriendsAPI.Friend) async {
        toRemove = nil
        guard let me = session.userID else { return }
        do { try await FriendsAPI.remove(friend.id, me: me); await load() }
        catch { self.error = AuthAPIError.from(error).userMessage }
    }

    private func openDirectExpense(_ friend: FriendsAPI.Friend) async {
        opening = friend.id
        defer { opening = nil }
        do { directGroup = DirectExpenseTarget(id: try await FriendsAPI.directGroup(with: friend.id)) }
        catch { self.error = AuthAPIError.from(error).userMessage }
    }
}

struct AddFriendView: View {
    @Environment(SessionStore.self) private var session
    @State private var query = ""
    @State private var results: [FriendProfile] = []
    @State private var searching = false
    @State private var safety: SafetyRequest?
    @State private var notice: (title: String, message: String)?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    XTextField(placeholder: "Search by username or name", text: $query, id: "friend_search_field")
                        .onSubmit { Task { await search() } }
                    Button { Task { await search() } } label: { Image(systemName: "magnifyingglass").font(.title3) }
                        .accessibilityLabel("Search")
                        .accessibilityIdentifier("friend_search_button")
                }
                if searching { ProgressView() }
                ForEach(results) { profile in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(profile.displayName).foregroundStyle(Theme.Colors.text)
                            if let u = profile.username { Text("@\(u)").font(.caption).foregroundStyle(Theme.Colors.textMuted) }
                        }
                        Spacer()
                        Button("Add") { Task { await request(profile) } }
                            .buttonStyle(.borderedProminent).tint(Theme.Colors.accent)
                            .accessibilityIdentifier("send_friend_request_button")
                        PersonMenuButton(person: SafetyPerson(id: profile.id, name: profile.displayName), request: $safety)
                    }
                    .padding(14)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                }
            }
            .font(Theme.body())
            .padding(20)
        }
        .screenBackground()
        .navigationTitle("Add friend")
        .safetyDialogs($safety)
        .alert(notice?.title ?? "", isPresented: .constant(notice != nil)) {
            Button("OK") { notice = nil }
        } message: { Text(notice?.message ?? "") }
        .screenIdentifier("add_friend_screen")
    }

    private func search() async {
        guard let me = session.userID else { return }
        searching = true
        defer { searching = false }
        do { results = try await FriendsAPI.search(query, me: me) }
        catch { notice = (String(localized: "Error", bundle: .ui), AuthAPIError.from(error).userMessage) }
    }

    private func request(_ profile: FriendProfile) async {
        guard let me = session.userID else { return }
        do {
            switch try await FriendsAPI.sendRequest(to: profile.id, me: me) {
            case .sent: notice = (String(localized: "Success", bundle: .ui), String(localized: "Friend request sent!", bundle: .ui))
            case .alreadyFriends: notice = (String(localized: "Notice", bundle: .ui), String(localized: "You are already friends with this user.", bundle: .ui))
            case .alreadyPending: notice = (String(localized: "Notice", bundle: .ui), String(localized: "A friend request is already pending.", bundle: .ui))
            }
        } catch {
            notice = (String(localized: "Error", bundle: .ui), AuthAPIError.from(error).userMessage)
        }
    }
}
