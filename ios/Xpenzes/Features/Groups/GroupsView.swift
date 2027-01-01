import SwiftUI

@Observable @MainActor
final class GroupsModel {
    enum Phase: Equatable { case loading, loaded, failed(String) }

    private(set) var phase: Phase = .loading
    private(set) var groups: [GroupSummary] = []
    private(set) var debts: [PairDebt] = []
    private(set) var pins: [UUID] = []
    /// archive-group.md
    private(set) var archivedIDs: Set<UUID> = []
    /// deleted-groups.md
    private(set) var deleted: [DeletedGroup] = []
    private(set) var restoringID: UUID?
    var restoreError: String?
    /// Set while this is what an earlier run saved; nil once fresh data arrived.
    private(set) var saved: SavedState?
    @ObservationIgnored private let fetch: @Sendable (UUID) async throws -> GroupsData
    @ObservationIgnored private let savedScreens: SavedScreens

    private static let screen = "groups"

    init(fetch: @escaping @Sendable (UUID) async throws -> GroupsData = { try await GroupsAPI.load(userID: $0) },
         savedScreens: SavedScreens = .shared) {
        self.fetch = fetch
        self.savedScreens = savedScreens
    }

    /// Shows this account's saved list at once, if there is one and nothing is loaded yet.
    func open(userID: UUID) {
        guard phase == .loading,
              let stored = savedScreens.read(GroupsData.self, screen: Self.screen, userID: userID) else { return }
        pins = GroupPins(userID: userID).ids
        (groups, debts, archivedIDs) = (stored.data.groups, stored.data.debts, stored.data.archivedIDs ?? [])
        saved = SavedState(savedAt: stored.savedAt)
        phase = .loaded
    }

    func load(userID: UUID) async {
        pins = GroupPins(userID: userID).ids
        if saved?.failed == true { saved?.failed = false } // only then: any write redraws the screen
        let ticket = savedScreens.ticket
        do {
            var fresh = try await fetch(userID)
            // archive-group.md rule 9, deleted-groups.md rule 8: if it can't be read, keep what we last knew.
            archivedIDs = fresh.archivedIDs ?? archivedIDs
            fresh.archivedIDs = archivedIDs
            deleted = fresh.deleted ?? deleted
            (groups, debts) = (fresh.groups, fresh.debts)
            saved = nil
            phase = .loaded
            savedScreens.save(fresh, screen: Self.screen, userID: userID, ticket: ticket)
        } catch is CancellationError {
            return
        } catch {
            if phase == .loaded { saved?.failed = true } else { phase = .failed(AuthAPIError.from(error).userMessage) }
        }
    }

    /// deleted-groups.md rule 4: the reload moves it from the deleted list back among the groups.
    func restore(_ id: UUID, userID: UUID) async {
        guard restoringID == nil else { return }
        restoringID = id
        do {
            if try await !DeletedGroupsAPI.restore(groupID: id) {
                restoreError = String(localized: "This group can't be restored anymore.", bundle: .ui)
            }
        } catch {
            restoreError = AuthAPIError.from(error).userMessage
        }
        await load(userID: userID)
        restoringID = nil
    }

    func togglePin(_ id: UUID, userID: UUID) {
        let pins = GroupPins(userID: userID)
        pins.toggle(id)
        self.pins = pins.ids
    }

    var sections: GroupArchive.Sections { GroupArchive.sections(groups, pins: pins, archived: archivedIDs) }
}

struct GroupsView: View {
    @Environment(SessionStore.self) private var session
    @Environment(PrefsStore.self) private var prefs
    @Environment(AppRouter.self) private var router
    @Environment(ChatUnreadStore.self) private var chatUnread
    @State private var model = GroupsModel()
    @State private var showArchived = false
    @State private var showDeleted = false

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.groupsPath) {
            list
                .navigationTitle("Groups")
                .toolbar {
                    SavedDataSpinner(saved: model.saved)
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink { AddFriendView() } label: { Label("Add friend", systemImage: "person.badge.plus") }
                            .accessibilityIdentifier("add_friend_button")
                    }
                }
                .navigationDestination(for: GroupsRoute.self) { route in
                    switch route {
                    case .group(let id, let name): GroupDetailView(groupID: id, name: name)
                    case .createGroup: CreateGroupView()
                    case .join(let code): JoinGroupView(code: code)
                    case .addExpense(let groupID, let expenseID): AddExpenseView(groupID: groupID, expenseID: expenseID)
                    case .copyExpense(let groupID, let expenseID): AddExpenseView(groupID: groupID, expenseID: nil, copyFrom: expenseID)
                    case .chat(let groupID, let title):
                        if let me = session.userID { ChatView(groupID: groupID, title: title, me: me) }
                    }
                }
        }
        .screenIdentifier("groups_screen")
    }

    @ViewBuilder private var list: some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollView {
                LazyVStack(spacing: 12) {
                    switch model.phase {
                    case .loading:
                        ProgressView().tint(Theme.Colors.accent).padding(.top, 40)
                    case .failed(let message):
                        MessageText(text: message, kind: .error).padding(.top, 40)
                        PrimaryButton(title: "Try again", id: "retry_button") { Task { await reload() } }
                    case .loaded:
                        SavedDataNotice(saved: model.saved)
                        if model.groups.isEmpty {
                            Text("You aren't in any groups yet. Create one!")
                                .font(Theme.body()).foregroundStyle(Theme.Colors.textMuted)
                                .padding(.top, 40)
                                .accessibilityIdentifier("groups_empty")
                        }
                        let summary = session.userID.map { BalanceSummary.summarize(model.debts, for: $0, home: prefs.homeCurrency, value: prefs.converter.value) }
                        let sections = model.sections
                        ForEach(sections.active) { group in
                            GroupRow(group: group,
                                     net: summary?.netByGroup[group.id] ?? 0,
                                     currency: prefs.homeCurrency,
                                     isPinned: model.pins.contains(group.id),
                                     unread: chatUnread.count(for: group.id),
                                     onPin: { if let id = session.userID { model.togglePin(group.id, userID: id) } })
                        }
                        if !sections.archived.isEmpty {
                            sectionToggle("Archived (\(sections.archived.count))", icon: "archivebox", id: "archived_groups_toggle", isOpen: $showArchived)
                            if showArchived {
                                ForEach(sections.archived, id: \.archivedRowID) { group in
                                    GroupRow(group: group,
                                             net: summary?.netByGroup[group.id] ?? 0,
                                             currency: prefs.homeCurrency,
                                             isPinned: false,
                                             unread: chatUnread.count(for: group.id),
                                             onPin: nil)
                                }
                            }
                        }
                        if !model.deleted.isEmpty {
                            sectionToggle("Recently deleted (\(model.deleted.count))", icon: "trash", id: "deleted_groups_toggle", isOpen: $showDeleted)
                            if showDeleted {
                                ForEach(model.deleted, id: \.rowID) { group in
                                    DeletedGroupRow(group: group, isRestoring: model.restoringID == group.id,
                                                    isEnabled: model.restoringID == nil) {
                                        guard let id = session.userID else { return }
                                        Task { await model.restore(group.id, userID: id) }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 96)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("groups_list")
            }
            // Its own task: SwiftUI cancels the pull's task when the screen redraws, which cancelled the requests.
            .refreshable { await Task { await reload() }.value }

            NavigationLink(value: GroupsRoute.createGroup) {
                Label("New Group", systemImage: "plus")
                    .font(Theme.body(Theme.FontSize.body, .semibold))
                    .foregroundStyle(Theme.Colors.background)
                    .padding(.horizontal, 20).padding(.vertical, 14)
                    .background(Theme.Colors.accent, in: Capsule())
            }
            .accessibilityIdentifier("create_group_button")
            .padding(20)
        }
        .screenBackground()
        .onAppear { showSaved(); Task { await reload() }; chatUnread.refresh() }
        .alert("Something went wrong", isPresented: Binding(get: { model.restoreError != nil }, set: { if !$0 { model.restoreError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.restoreError ?? "") }
    }

    /// Shows or hides the groups under it (archive-group.md, deleted-groups.md).
    private func sectionToggle(_ title: LocalizedStringKey, icon: String, id: String, isOpen: Binding<Bool>) -> some View {
        Button { withAnimation { isOpen.wrappedValue.toggle() } } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                Text(title)
                Spacer()
                Image(systemName: isOpen.wrappedValue ? "chevron.up" : "chevron.down")
            }
            .font(Theme.body(Theme.FontSize.body, .medium))
            .foregroundStyle(Theme.Colors.textMuted)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier(id)
    }

    /// specs/saved-data.md rules 2 and 3.
    private func showSaved() {
        guard let id = session.userID else { return }
        if prefs.loadedFor != id { prefs.restore(userID: id) }
        model.open(userID: id)
    }

    private func reload() async {
        guard let id = session.userID else { return }
        await ExpenseDeleteQueue.shared.flush() // undo-delete.md rule 5: balances without it
        await model.load(userID: id)
    }
}

private struct GroupRow: View {
    let group: GroupSummary
    let net: Decimal
    let currency: Currency
    let isPinned: Bool
    let unread: Int
    /// nil hides the pin button (archived groups).
    let onPin: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink(value: GroupsRoute.group(id: group.id, name: group.name)) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if group.isDirect { Image(systemName: "person.fill").font(.caption).foregroundStyle(Theme.Colors.accent) }
                        Text(group.name).font(Theme.body(Theme.FontSize.title, .semibold))
                            .foregroundStyle(Theme.Colors.text).lineLimit(1)
                        ChatUnreadBadge(count: unread, id: "group_row_unread_badge_\(group.id.uuidString.lowercased())")
                    }
                    Text("Owed: \(Money.format(net > 0 ? net : 0, currency))")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                    Text("To pay: \(Money.format(net < 0 ? -net : 0, currency))")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("group_row_\(group.id.uuidString.lowercased())")

            if let onPin {
                Button(action: onPin) {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .foregroundStyle(isPinned ? Theme.Colors.accent : Theme.Colors.textMuted)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(isPinned ? "Unpin" : "Pin")
                .accessibilityIdentifier("group_pin_button_\(group.id.uuidString.lowercased())")
            }
        }
        .padding(16)
        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg)
            .stroke(isPinned ? Theme.Colors.accent.opacity(0.5) : Theme.Colors.border, lineWidth: 1))
    }
}

/// deleted-groups.md rule 3: doesn't open, only comes back.
private struct DeletedGroupRow: View {
    let group: DeletedGroup
    let isRestoring: Bool
    let isEnabled: Bool
    let onRestore: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(group.name).font(Theme.body(Theme.FontSize.title, .semibold)).lineLimit(1)
                Text("\(group.daysLeft) days left").font(Theme.body(Theme.FontSize.small))
                if let name = group.deletedBy {
                    Text("Deleted by \(name)").font(Theme.body(Theme.FontSize.small)).lineLimit(1)
                }
            }
            .foregroundStyle(Theme.Colors.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)

            if isRestoring {
                ProgressView().tint(Theme.Colors.accent).frame(minWidth: 44, minHeight: 44)
            } else {
                Button(action: onRestore) {
                    Text("Restore").font(Theme.body(Theme.FontSize.body, .semibold))
                        .foregroundStyle(Theme.Colors.accent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!isEnabled)
                .accessibilityLabel("Restore \(group.name)")
                .accessibilityIdentifier("restore_group_button_\(group.id.uuidString.lowercased())")
            }
        }
        .padding(16)
        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.lg))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg).stroke(Theme.Colors.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deleted_group_row_\(group.id.uuidString.lowercased())")
    }
}

// MARK: - Create group

@Observable @MainActor
final class CreateGroupModel {
    var name = ""
    var description = ""
    var selected: Set<UUID> = []
    private(set) var friends: [FriendProfile] = []
    private(set) var isSaving = false
    private(set) var errorMessage: String?

    func loadFriends(userID: UUID) async {
        friends = (try? await GroupsAPI.friends(userID: userID)) ?? []
    }

    func toggle(_ id: UUID) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    /// Returns the new group's id on success.
    func create(creator: UUID?, defaultCurrency: Currency) async -> UUID? {
        guard let name = name.nilIfBlank else {
            errorMessage = String(localized: "Group name is required.", bundle: .ui)
            return nil
        }
        guard let creator else {
            errorMessage = String(localized: "You need to be signed in.", bundle: .ui)
            return nil
        }
        isSaving = true
        defer { isSaving = false }
        do {
            errorMessage = nil
            return try await GroupsAPI.createGroup(name: name, description: description.nilIfBlank,
                                                   defaultCurrency: defaultCurrency, creator: creator,
                                                   inviting: Array(selected))
        } catch {
            errorMessage = AuthAPIError.from(error).userMessage
            return nil
        }
    }
}

struct CreateGroupView: View {
    @Environment(SessionStore.self) private var session
    @Environment(AppRouter.self) private var router
    @Environment(PrefsStore.self) private var prefs
    @State private var model = CreateGroupModel()
    /// specs/group-currency.md rule 2: the home currency until the user picks one.
    @State private var pickedCurrency: Currency?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                XTextField(placeholder: "Group name", text: $model.name, id: "group_name_field")
                    .textInputAutocapitalization(.words)
                XTextField(placeholder: "Description (optional)", text: $model.description, id: "group_description_field")
                    .textInputAutocapitalization(.sentences)
                GroupCurrencyPicker(currency: Binding(get: { pickedCurrency ?? prefs.homeCurrency },
                                                      set: { pickedCurrency = $0 }))

                Text("Invite friends").font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
                if model.friends.isEmpty {
                    Text("Add friends first to invite them, or share the group's invite link later.")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(model.friends) { friend in
                    Button { model.toggle(friend.id) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(friend.displayName).foregroundStyle(Theme.Colors.text)
                                if let username = friend.username {
                                    Text("@\(username)").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                                }
                            }
                            Spacer()
                            Image(systemName: model.selected.contains(friend.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(Theme.Colors.accent)
                        }
                        .padding(14)
                        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    }
                    .accessibilityIdentifier("invite_friend_\(friend.id.uuidString.lowercased())")
                }

                if let error = model.errorMessage { MessageText(text: error, kind: .error) }
                PrimaryButton(title: "Create group", id: "create_group_submit", isLoading: model.isSaving) {
                    Task {
                        guard let id = await model.create(creator: session.userID,
                                                       defaultCurrency: pickedCurrency ?? prefs.homeCurrency) else { return }
                        router.groupsPath = [.group(id: id, name: model.name)]
                    }
                }
                .padding(.top, 8)
            }
            .font(Theme.body())
            .padding(20)
        }
        .screenBackground()
        .screenIdentifier("create_group_screen")
        .navigationTitle("New group")
        .navigationBarTitleDisplayMode(.inline)
        .task { if let id = session.userID { await model.loadFriends(userID: id) } }
    }
}

// MARK: - Join by invite

struct JoinGroupView: View {
    @Environment(AppRouter.self) private var router
    let code: String
    @State private var error: String?

    var body: some View {
        VStack(spacing: 14) {
            if let error {
                Image(systemName: "exclamationmark.circle").font(.system(size: 44)).foregroundStyle(Theme.Colors.danger)
                Text("Couldn't join").font(Theme.display(28, .semibold)).foregroundStyle(Theme.Colors.text)
                Text(error).font(Theme.body()).foregroundStyle(Theme.Colors.textMuted).multilineTextAlignment(.center)
                    .accessibilityIdentifier("join_status_text")
                PrimaryButton(title: "Go to Groups", id: "join_back_button") { router.backToGroups() }
            } else {
                ProgressView().tint(Theme.Colors.accent)
                Text("Joining group…").font(Theme.body()).foregroundStyle(Theme.Colors.textMuted)
                    .accessibilityIdentifier("join_status_text")
            }
        }
        .padding(28)
        .screenBackground()
        .screenIdentifier("join_screen")
        .navigationBarBackButtonHidden(error == nil)
        .task(id: code) {
            error = nil // another link opened while this one showed its error
            do {
                let id = try await GroupsAPI.join(code: code)
                router.replaceJoin(withGroup: id)
            } catch {
                self.error = AuthAPIError.from(error).userMessage
            }
        }
    }
}
