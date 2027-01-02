import Foundation
import Observation
import Supabase

@Observable @MainActor
final class GroupDetailModel {
    enum Phase: Equatable { case loading, loaded, failed(String) }

    let groupID: UUID
    private(set) var phase: Phase = .loading
    /// As loaded; `data` is what the screen shows.
    private var loaded: GroupDetailData?
    /// Without expenses whose delete is waiting or done (specs/undo-delete.md).
    var data: GroupDetailData? { loaded?.hiding(deletes.hidden) }
    private let deletes: ExpenseDeleteQueue
    /// Rule 9: set once the group is deleted or I'm out of it; the screen then shows only a notice.
    private(set) var closed: GroupGone?
    /// I'm deleting or leaving it from here, which goes back to Groups without the notice.
    private var goingOnPurpose = false
    private let fetch: @Sendable (UUID) async throws -> GroupDetailData
    private let wasDeleted: @Sendable (UUID) async throws -> Bool
    var query = ""
    var categoryFilter: String?
    /// Shown as an alert.
    var actionError: String?
    /// My friendships/requests, for the member chips' friend buttons.
    private(set) var friendLinks: [FriendLink] = []
    /// False until friendships first load (or after a failed load), so the controls stay hidden.
    private(set) var friendLinksLoaded = false

    private var refreshTask: Task<Void, Never>?
    private var channel: RealtimeChannelV2?
    private var listeners: [Task<Void, Never>] = []

    init(groupID: UUID, deletes: ExpenseDeleteQueue? = nil,
         fetch: @escaping @Sendable (UUID) async throws -> GroupDetailData = { try await GroupDetailAPI.load(groupID: $0) },
         wasDeleted: @escaping @Sendable (UUID) async throws -> Bool = { id in
             try await DeletedGroupsAPI.list().contains { $0.id == id }
         }) {
        self.fetch = fetch
        self.wasDeleted = wasDeleted
        self.groupID = groupID
        self.deletes = deletes ?? .shared
    }

    var visibleExpenses: [GroupExpense] {
        GroupDetailLogic.filter(data?.expenses ?? [], members: data?.people ?? [], query: query, category: categoryFilter)
    }

    func load() async {
        guard closed == nil else { return }
        async let archived: Void = loadArchived() // alongside, so the group doesn't wait for it
        await loadGroup()
        await archived
    }

    func loadGroup() async {
        do {
            let fresh = try await fetch(groupID)
            loaded = fresh
            // undo-delete.md rule 8: already gone on the server.
            if let undoable, !fresh.expenses.contains(where: { $0.id == undoable.expenseID }) { deletes.dropWaiting() }
            phase = .loaded
        } catch is CancellationError {
            return
        } catch is GroupDetailAPI.NotVisible {
            await closeIfGone()
        } catch {
            loadFailed(error)
        }
    }

    private func loadFailed(_ error: Error) {
        if phase != .loaded { phase = .failed(AuthAPIError.from(error).userMessage) }
    }

    /// Rule 9. An expired sign-in sees no groups either, so the notice waits for the list of deleted
    /// groups, which only answers when I'm signed in.
    private func closeIfGone() async {
        do {
            let reason: GroupGone = try await wasDeleted(groupID) ? .deleted : .noAccess
            guard !goingOnPurpose else { return }
            if undoable != nil { deletes.dropWaiting() } // nothing left to delete it from
            actionError = nil
            leaveBlocker = nil
            closed = reason
        } catch {
            loadFailed(error)
        }
    }

    // MARK: Live updates (rule 6)

    /// Several rows change at once (an expense and its splits), so batch into one refresh.
    private func refreshSoon() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await self?.load()
        }
    }

    func startLive() async {
        guard channel == nil else { return }
        let channel = Backend.client.channel("group-\(groupID.uuidString.lowercased())-\(UUID().uuidString.lowercased())")
        let expenses = channel.postgresChange(AnyAction.self, table: "expenses",
                                              filter: .eq("group_id", value: groupID.uuidString.lowercased()))
        // Deletes can't be filtered by group; check whether the row was one of ours.
        let deletes = channel.postgresChange(DeleteAction.self, table: "expenses")
        // Comment counts on the rows (expense-comments rule 7); deletes are checked like expenses.
        let comments = channel.postgresChange(AnyAction.self, table: "expense_comments",
                                              filter: .eq("group_id", value: groupID.uuidString.lowercased()))
        let commentDeletes = channel.postgresChange(DeleteAction.self, table: "expense_comments")
        let members = channel.postgresChange(AnyAction.self, table: "group_members",
                                             filter: .eq("group_id", value: groupID.uuidString.lowercased()))
        // Only the deleted row's id arrives, and it can't be filtered: someone left, or the group is gone.
        let memberDeletes = channel.postgresChange(DeleteAction.self, table: "group_members")
        self.channel = channel
        listeners = [
            Task { [weak self] in for await _ in expenses { self?.refreshSoon() } },
            Task { [weak self] in
                for await action in deletes {
                    guard let self else { return }
                    let id = action.oldRecord["id"]?.intValue
                    if let id, self.loaded?.expenses.contains(where: { $0.id == id }) == true { self.refreshSoon() }
                }
            },
            Task { [weak self] in for await _ in members { self?.refreshSoon() } },
            Task { [weak self] in
                for await action in memberDeletes {
                    guard let self else { return }
                    let id = action.oldRecord["id"]?.intValue
                    if let id, self.loaded?.members.contains(where: { $0.id == id }) == true { self.refreshSoon() }
                }
            },
            Task { [weak self] in for await _ in comments { self?.refreshSoon() } },
            // Under RLS the old record has only the comment id; any delete we can see may change a count.
            Task { [weak self] in for await _ in commentDeletes { self?.refreshSoon() } },
        ]
        try? await channel.subscribeWithError()
    }

    func stopLive() async {
        listeners.forEach { $0.cancel() }
        listeners = []
        refreshTask?.cancel()
        if let channel { await Backend.client.removeChannel(channel) }
        channel = nil
    }

    // MARK: Actions

    private func perform(_ action: () async throws -> Void) async -> Bool {
        do {
            try await action()
            return true
        } catch {
            actionError = AuthAPIError.from(error).userMessage
            return false
        }
    }

    /// The delete that can still be undone here (specs/undo-delete.md).
    var undoable: ExpenseDeleteQueue.Waiting? { deletes.waiting?.groupID == groupID ? deletes.waiting : nil }
    /// The server's balances still include an expense that is being deleted.
    var balancesUpdating: Bool { deletes.isBusy(groupID: groupID) }

    /// Hides it now; the delete runs when the undo time is over.
    func deleteExpense(_ expense: GroupExpense) {
        deletes.hold(.init(expenseID: expense.id, groupID: groupID, isSettlement: expense.isSettlement),
                     window: ExpenseDeleteQueue.window) { [weak self] error in
            if let error { self?.actionError = AuthAPIError.from(error).userMessage }
            await self?.load()
        }
    }

    func undoDelete() { deletes.undo() }
    func finishDeletes() async { await deletes.flush() }

    func loadFriendLinks(me: UUID?) async {
        guard let me else { return }
        if let links = try? await GroupDetailAPI.friendLinks(me: me) {
            friendLinks = links
            friendLinksLoaded = true
        }
    }

    func friendState(of member: GroupMember, me: UUID?) -> MemberFriendState? {
        GroupDetailLogic.friendState(me: me, member: member, links: friendLinks)
    }

    /// Rule 5: send a friend request to another member (friends.md rule 2).
    func sendFriendRequest(to member: GroupMember, me: UUID?) async {
        guard let me else { return }
        if await perform({ _ = try await FriendsAPI.sendRequest(to: member.userID, me: me) }) { await loadFriendLinks(me: me) }
    }

    /// Rule 5: accept their pending request (friends.md rule 3).
    func acceptFriendRequest(_ requestID: Int, from member: GroupMember, me: UUID?) async {
        guard let me else { return }
        let request = NotificationsAPI.FriendRequest(id: requestID, senderID: member.userID, name: member.fullName, username: nil)
        if await perform({ try await NotificationsAPI.acceptFriend(request, me: me) }) { await loadFriendLinks(me: me) }
    }

    func removeMember(_ member: GroupMember) async {
        if await perform({ try await GroupDetailAPI.removeMember(rowID: member.id) }) { await load() }
    }

    func invite(_ friend: FriendProfile) async -> Bool {
        await perform { try await GroupDetailAPI.invite(friend: friend.id, to: groupID) }
    }

    func resetInvite() async {
        var code: String?
        if await perform({ code = try await GroupDetailAPI.resetInvite(groupID: groupID) }), let code {
            loaded?.info.inviteCode = code
        }
    }

    /// Rule 4: name can't be empty.
    func update(name: String, description: String, defaultCurrency: Currency? = nil) async -> Bool {
        guard let name = name.nilIfBlank else {
            actionError = String(localized: "Group name cannot be empty.", bundle: .ui)
            return false
        }
        let ok = await perform {
            try await GroupDetailAPI.update(groupID: groupID, name: name, description: description.nilIfBlank,
                                            defaultCurrency: defaultCurrency)
        }
        if ok {
            loaded?.info.name = name
            loaded?.info.description = description.nilIfBlank
        }
        return ok
    }

    /// Rule 3. Its pin and draft stay on the phone for a restore (deleted-groups.md rule 4).
    func deleteGroup() async -> Bool {
        await finishDeletes()
        goingOnPurpose = true
        goingOnPurpose = await perform { try await GroupDetailAPI.deleteGroup(id: groupID) }
        return goingOnPurpose
    }

    private func forgetGroupLocally(userID: UUID?) {
        if let userID {
            let pins = GroupPins(userID: userID)
            if pins.ids.contains(groupID) { pins.toggle(groupID) }
        }
        UserDefaults.standard.removeObject(forKey: "@expense_draft_\(groupID.uuidString.lowercased())")
    }

    // MARK: Archive (specs/archive-group.md)

    /// nil until it has been read; the button stays hidden (rule 9).
    private(set) var isArchived: Bool?
    private(set) var savingArchived = false

    private func loadArchived() async {
        guard !savingArchived, let ids = try? await GroupArchiveAPI.archivedIDs(), !savingArchived else { return }
        isArchived = ids.contains(groupID)
    }

    /// Rule 3. True when saved.
    func setArchived(_ archived: Bool) async -> Bool {
        guard !savingArchived else { return false }
        savingArchived = true
        defer { savingArchived = false }
        let ok = await perform {
            if archived { try await GroupArchiveAPI.archive(groupID: groupID) }
            else { try await GroupArchiveAPI.unarchive(groupID: groupID) }
        }
        if ok { isArchived = archived }
        return ok
    }

    // MARK: Leave (specs/leave-group.md)

    /// Rule 2 on what's loaded; the server checks again.
    func leaveCheck(me: UUID?) -> LeaveGroupLogic.Check<UUID>? {
        guard let me, let data else { return nil }
        return LeaveGroupLogic.check(me: me, data: data)
    }

    /// Set when the server refuses with a rule 2 reason (shown in the "You can't leave yet" alert).
    var leaveBlocker: LeaveGroupLogic.Blocker?
    private(set) var leaving = false

    /// Rule 5: true when I left (the screen then goes back to Groups).
    func leave(userID: UUID?) async -> Bool {
        leaving = true
        defer { leaving = false }
        await finishDeletes()
        goingOnPurpose = true
        do {
            switch try await LeaveGroupAPI.leave(groupID: groupID) {
            case .left:
                forgetGroupLocally(userID: userID)
                return true
            case .blocked(let blocker):
                leaveBlocker = blocker
            case .notAllowed:
                actionError = String(localized: "You can't leave this group.", bundle: .ui)
            }
        } catch {
            actionError = AuthAPIError.from(error).userMessage
        }
        goingOnPurpose = false
        await load()
        return false
    }
}
