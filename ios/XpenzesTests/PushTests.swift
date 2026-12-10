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
}
