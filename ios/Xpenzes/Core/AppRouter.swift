import Foundation
import Observation

/// Screens pushed inside the Groups tab.
enum GroupsRoute: Hashable {
    case group(id: UUID, name: String?)
    case createGroup
    case join(code: String)
    case addExpense(groupID: UUID, expenseID: Int?)
    /// "Add again" (specs/duplicate-expense.md): a new expense filled in from `expenseID`.
    case copyExpense(groupID: UUID, expenseID: Int)
    case chat(groupID: UUID, title: String)
}

/// App-wide navigation state: selected tab, the Groups stack, and invite links that arrive
/// before the user is fully signed in (specs/auth.md rule 7, specs/groups.md rule 4).
@Observable @MainActor
final class AppRouter {
    var selectedTab: AppTab = .home
    var groupsPath: [GroupsRoute] = []

    private let defaults: UserDefaults
    static let pendingInviteKey = "invite.pendingCode"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Opens Join for an invite link now, or remembers it until sign-in completes.
    func handleInvite(code: String, signedIn: Bool) {
        if signedIn {
            openJoin(code: code)
        } else {
            defaults.set(code, forKey: Self.pendingInviteKey)
        }
    }

    /// Called once the user reaches the main tabs: opens a remembered invite exactly once.
    func openPendingInviteIfAny() {
        guard let code = defaults.string(forKey: Self.pendingInviteKey) else { return }
        defaults.removeObject(forKey: Self.pendingInviteKey)
        openJoin(code: code)
    }

    /// Forget a remembered invite (e.g. on sign out) so the next user doesn't inherit it.
    func clearPendingInvite() {
        defaults.removeObject(forKey: Self.pendingInviteKey)
    }

    func openJoin(code: String) {
        selectedTab = .groups
        groupsPath = [.join(code: code)]
    }

    /// Join succeeded: replace the Join screen with the group.
    /// Set when an invite link opens a group, so it can offer adding its members as friends once.
    var justJoinedGroupID: UUID?

    func replaceJoin(withGroup id: UUID) {
        justJoinedGroupID = id
        groupsPath = [.group(id: id, name: nil)]
    }

    /// The main tabs went away (sign out, account deleted): the next sign-in starts on Home with
    /// an empty Groups stack (specs/auth.md acceptance step 2). A remembered invite is kept.
    func resetForSignedOut() {
        selectedTab = .home
        groupsPath = []
        justJoinedGroupID = nil
        pendingChatGroupID = nil
        pendingExpense = nil
    }

    /// Set by a tapped chat push: GroupDetailView opens its chat once it knows the title.
    var pendingChatGroupID: UUID?

    /// Set by a tapped comment push or row (notifications.md P13): GroupDetailView opens that
    /// expense's sheet once its list is loaded.
    var pendingExpense: PendingExpense?

    struct PendingExpense: Equatable {
        let groupID: UUID
        let expenseID: Int
    }

    /// A tapped push (specs/notifications.md P5, P13). A `.comment` route must be resolved first
    /// (`PushRoute.resolved`); one that wasn't opens the Notifications tab.
    func open(_ route: PushRoute) {
        switch route {
        case .notifications, .comment:
            selectedTab = .notifications
        case .expense(let groupID, let expenseID):
            selectedTab = .groups
            pendingChatGroupID = nil
            pendingExpense = PendingExpense(groupID: groupID, expenseID: expenseID)
            if case .group(let id, _) = groupsPath.last, id == groupID {
                // GroupDetailView is showing: it reacts to the change.
            } else {
                groupsPath = [.group(id: groupID, name: nil)]
            }
        case .chat(let groupID):
            selectedTab = .groups
            switch groupsPath.last {
            case .chat(let id, _) where id == groupID:
                pendingChatGroupID = nil // already in that chat
            case .group(let id, _) where id == groupID:
                pendingChatGroupID = groupID // GroupDetailView is showing: it reacts to the change
            default:
                pendingChatGroupID = groupID
                groupsPath = [.group(id: groupID, name: nil)]
            }
        }
    }

    /// GroupDetailView asks once its data is loaded; true means "push the chat now".
    func takePendingChat(for groupID: UUID) -> Bool {
        guard pendingChatGroupID == groupID else { return false }
        pendingChatGroupID = nil
        return true
    }

    /// GroupDetailView asks once its data is loaded; the expense id to show, once.
    func takePendingExpense(for groupID: UUID) -> Int? {
        guard let pending = pendingExpense, pending.groupID == groupID else { return nil }
        pendingExpense = nil
        return pending.expenseID
    }

    func backToGroups() {
        selectedTab = .groups
        groupsPath = []
    }
}
