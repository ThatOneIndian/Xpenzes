import Foundation
import Testing
@testable import Xpenzes

/// specs/notifications.md P2, P3, P5.
@MainActor
struct PushTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        var fail = false
        var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
        func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
    }

    func manager(_ calls: Calls) -> PushManager {
        let defaults = UserDefaults(suiteName: "push-tests-\(UUID())")!
        return PushManager(defaults: defaults, save: { token, env in
            if calls.fail { throw URLError(.notConnectedToInternet) }
            calls.add("save:\(token):\(env)")
        }, remove: { token in calls.add("remove:\(token)") })
    }

    @Test func tokenIsLowercaseHex() {
        #expect(PushToken.hex(Data([0x00, 0xAB, 0x0F, 0xFF])) == "00ab0fff")
        #expect(PushToken.hex(Data()) == "")
    }

    @Test func environmentDefaultsToSandbox() {
        #expect(PushEnvironment.resolve("production") == "production")
        #expect(PushEnvironment.resolve(" production\n") == "production")
        #expect(PushEnvironment.resolve("sandbox") == "sandbox")
        #expect(PushEnvironment.resolve("$(APNS_ENVIRONMENT)") == "sandbox")
        #expect(PushEnvironment.resolve(nil) == "sandbox")
        // Unit tests run the Debug build.
        #expect(PushEnvironment.current == "sandbox")
    }

    @Test func chatPushOpensThatChat() {
        let id = UUID()
        #expect(PushRoute.from(userInfo: ["type": "chat_message", "group_id": id.uuidString, "aps": [:]]) == .chat(groupID: id))
    }

    @Test func everythingElseOpensNotifications() {
        #expect(PushRoute.from(userInfo: ["type": "expense", "group_id": UUID().uuidString]) == .notifications)
        #expect(PushRoute.from(userInfo: ["type": "chat_message", "group_id": "not-a-uuid"]) == .notifications)
        #expect(PushRoute.from(userInfo: ["type": "chat_message"]) == .notifications)
        #expect(PushRoute.from(userInfo: [:]) == .notifications)
        #expect(PushRoute.from(userInfo: ["type": 5]) == .notifications)
    }

    @Test func tokenBeforeSignInWaitsThenSavesOnce() async {
        let calls = Calls(); let m = manager(calls)
        await m.didRegister(deviceToken: Data([1, 2]))
        #expect(calls.all.isEmpty)
        await m.setUser(UUID())
        await m.didRegister(deviceToken: Data([1, 2]))
        #expect(calls.all == ["save:0102:sandbox"])
    }

    @Test func newTokenOrNewUserSavesAgain() async {
        let calls = Calls(); let m = manager(calls)
        await m.setUser(UUID())
        await m.didRegister(deviceToken: Data([1]))
        await m.didRegister(deviceToken: Data([2]))
        m.signedOut()
        await m.setUser(UUID())
        #expect(calls.all == ["save:01:sandbox", "save:02:sandbox", "save:02:sandbox"])
    }

    @Test func failedSaveIsRetriedOnNextCallback() async {
        let calls = Calls(); let m = manager(calls)
        await m.setUser(UUID())
        calls.fail = true
        await m.didRegister(deviceToken: Data([9]))
        calls.fail = false
        await m.didRegister(deviceToken: Data([9]))
        #expect(calls.all == ["save:09:sandbox"])
    }

    @Test func unregisterRemovesThisDevicesToken() async {
        let calls = Calls(); let m = manager(calls)
        await m.unregister()
        #expect(calls.all.isEmpty) // no token yet: nothing to do
        await m.setUser(UUID())
        await m.didRegister(deviceToken: Data([0xAA]))
        await m.unregister()
        #expect(calls.all == ["save:aa:sandbox", "remove:aa"])
    }

    @Test func tappedRouteIsTakenOnce() {
        let m = manager(Calls())
        m.didTap(.notifications)
        #expect(m.takePendingRoute() == .notifications)
        #expect(m.takePendingRoute() == nil)
    }

    @Test func routerOpensNotificationsOrChat() {
        let r = AppRouter(defaults: UserDefaults(suiteName: "push-router-\(UUID())")!)
        r.open(.notifications)
        #expect(r.selectedTab == .notifications)
        let id = UUID()
        r.open(.chat(groupID: id))
        #expect(r.selectedTab == .groups && r.groupsPath == [.group(id: id, name: nil)])
        #expect(r.takePendingChat(for: UUID()) == false)
        #expect(r.takePendingChat(for: id) == true)
        #expect(r.takePendingChat(for: id) == false)
        r.open(.chat(groupID: id))
        r.resetForSignedOut()
        #expect(r.takePendingChat(for: id) == false)
    }

    @Test func chatPushWhileThatGroupIsOpenKeepsTheStack() {
        let r = AppRouter(defaults: UserDefaults(suiteName: "push-router-\(UUID())")!)
        let id = UUID()
        r.groupsPath = [.group(id: id, name: "Trip")]
        r.open(.chat(groupID: id))
        #expect(r.groupsPath == [.group(id: id, name: "Trip")])
        #expect(r.pendingChatGroupID == id)
    }

    @Test func chatPushWhileInThatChatDoesNothing() {
        let r = AppRouter(defaults: UserDefaults(suiteName: "push-router-\(UUID())")!)
        let id = UUID()
        r.groupsPath = [.group(id: id, name: nil), .chat(groupID: id, title: "Trip")]
        r.open(.chat(groupID: id))
        #expect(r.groupsPath.count == 2)
        #expect(r.pendingChatGroupID == nil)
    }

    @Test func chatPushForAnotherGroupReplacesTheStack() {
        let r = AppRouter(defaults: UserDefaults(suiteName: "push-router-\(UUID())")!)
        let a = UUID(), b = UUID()
        r.groupsPath = [.group(id: a, name: nil), .chat(groupID: a, title: "A")]
        r.open(.chat(groupID: b))
        #expect(r.groupsPath == [.group(id: b, name: nil)])
        #expect(r.pendingChatGroupID == b)
    }

    // MARK: Comment push -> expense (notifications.md P13)

    @Test func commentPushNeedsANotificationIDAndGroup() {
        let id = UUID()
        #expect(PushRoute.from(userInfo: ["type": "comment", "notification_id": "42", "group_id": id.uuidString, "aps": [:]])
                == .comment(notificationID: 42, groupID: id))
        #expect(PushRoute.from(userInfo: ["type": "comment", "notification_id": "", "group_id": id.uuidString]) == .notifications)
        #expect(PushRoute.from(userInfo: ["type": "comment", "notification_id": "4x", "group_id": id.uuidString]) == .notifications)
        #expect(PushRoute.from(userInfo: ["type": "comment", "notification_id": "-1", "group_id": id.uuidString]) == .notifications)
        #expect(PushRoute.from(userInfo: ["type": "comment", "notification_id": 42, "group_id": id.uuidString]) == .notifications)
        #expect(PushRoute.from(userInfo: ["type": "comment", "notification_id": "42", "group_id": ""]) == .notifications)
        #expect(PushRoute.from(userInfo: ["type": "comment", "notification_id": "42"]) == .notifications)
    }

    @Test func commentPushResolvesToTheExpenseOrNotifications() async {
        let group = UUID()
        let push = PushRoute.comment(notificationID: 42, groupID: group)
        var asked: [Int] = []
        let found = await push.resolved { id in asked.append(id); return CommentTarget(groupID: group, expenseID: 7) }
        #expect(found == .expense(groupID: group, expenseID: 7))
        #expect(asked == [42])
        #expect(await push.resolved { _ in nil } == .notifications) // row gone
        struct Offline: Error {}
        #expect(await push.resolved { _ in throw Offline() } == .notifications)
        // Other routes need no lookup.
        #expect(await PushRoute.chat(groupID: group).resolved { _ in Issue.record("no lookup"); return nil } == .chat(groupID: group))
    }

    @Test func commentTargetComesFromCommentRowsOnly() {
        let group = UUID()
        let params = NotificationParams(expenseID: 7, groupID: group.uuidString)
        #expect(CommentTarget.from(kind: "comment", params: params) == CommentTarget(groupID: group, expenseID: 7))
        // A mention in a comment (reactions-mentions M6/M8) opens the expense too.
        #expect(CommentTarget.from(kind: "comment_mention", params: params) == CommentTarget(groupID: group, expenseID: 7))
        #expect(CommentTarget.from(kind: "chat_mention", params: params) == nil)
        #expect(CommentTarget.from(kind: "expense_added", params: params) == nil)
        #expect(CommentTarget.from(kind: nil, params: params) == nil)
        #expect(CommentTarget.from(kind: "comment", params: nil) == nil)
        #expect(CommentTarget.from(kind: "comment", params: NotificationParams(expenseID: 7)) == nil)
        #expect(CommentTarget.from(kind: "comment", params: NotificationParams(expenseID: 7, groupID: "nope")) == nil)
        #expect(CommentTarget.from(kind: "comment", params: NotificationParams(groupID: group.uuidString)) == nil)
    }

    @Test func commentParamsDecodeGroupAndExpense() throws {
        let group = UUID()
        let json = #"{"sender":"Ana","expense_id":7,"comment_id":3,"group_id":"\#(group.uuidString.lowercased())","description":"Dinner","preview":"hi"}"#
        let params = try JSONDecoder().decode(NotificationParams.self, from: Data(json.utf8))
        #expect(CommentTarget.from(kind: "comment", params: params) == CommentTarget(groupID: group, expenseID: 7))
        let bad = try JSONDecoder().decode(NotificationParams.self, from: Data(#"{"expense_id":"7","group_id":5}"#.utf8))
        #expect(CommentTarget.from(kind: "comment", params: bad) == nil)
    }

    @Test func routerOpensTheExpenseOnce() {
        let r = AppRouter(defaults: UserDefaults(suiteName: "push-router-\(UUID())")!)
        let a = UUID(), b = UUID()
        r.selectedTab = .notifications
        r.groupsPath = [.group(id: a, name: nil), .chat(groupID: a, title: "A")]
        r.open(.expense(groupID: b, expenseID: 7))
        #expect(r.selectedTab == .groups && r.groupsPath == [.group(id: b, name: nil)])
        #expect(r.takePendingExpense(for: a) == nil)
        #expect(r.takePendingExpense(for: b) == 7)
        #expect(r.takePendingExpense(for: b) == nil)
        r.open(.expense(groupID: b, expenseID: 8))
        r.resetForSignedOut()
        #expect(r.takePendingExpense(for: b) == nil)
    }

    @Test func expenseRouteWhileThatGroupIsOpenKeepsTheStack() {
        let r = AppRouter(defaults: UserDefaults(suiteName: "push-router-\(UUID())")!)
        let id = UUID()
        r.groupsPath = [.group(id: id, name: "Trip")]
        r.open(.expense(groupID: id, expenseID: 7))
        #expect(r.groupsPath == [.group(id: id, name: "Trip")])
        #expect(r.pendingExpense == .init(groupID: id, expenseID: 7))
    }

    @Test func unresolvedCommentRouteOpensNotifications() {
        let r = AppRouter(defaults: UserDefaults(suiteName: "push-router-\(UUID())")!)
        r.open(.comment(notificationID: 1, groupID: UUID()))
        #expect(r.selectedTab == .notifications && r.pendingExpense == nil)
    }
}
