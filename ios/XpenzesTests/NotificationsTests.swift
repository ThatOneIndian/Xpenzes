import Foundation
import Testing
@testable import Xpenzes

@Suite("Notifications")
struct NotificationsTests {
    @Test("titles follow legacy NOTIF_STYLES")
    func titles() {
        let item = { (type: String) in NotificationsAPI.Item(id: 1, type: type, message: "", createdAt: .now, isRead: false) }
        #expect(item("expense").title == "New Expense")
        #expect(item("settlement").title == "Payment Received")
        #expect(item("reminder").title == "Payment Reminder")
        #expect(item("other").title == "Update")
    }

    // Rule 7: "Clear all".
    private func item(_ id: Int) -> NotificationsAPI.Item {
        .init(id: id, type: "expense", message: "", createdAt: Date(timeIntervalSince1970: Double(id)), isRead: true)
    }
    private var inbox: NotificationsAPI.Inbox {
        .init(friendRequests: [.init(id: 1, senderID: UUID(), name: "Blair", username: nil)],
              groupInvites: [.init(id: 2, groupName: "Trip")],
              items: [item(12), item(11), item(10)])
    }

    @Test("clear all removes the rows and keeps requests and invites")
    func clearAll() {
        let cleared = inbox.clearing(upTo: 12)
        #expect(cleared.items.isEmpty)
        #expect(cleared.friendRequests.map(\.id) == [1])
        #expect(cleared.groupInvites.map(\.id) == [2])
    }

    @Test("clear all keeps a row that arrived after the tap")
    func clearAllKeepsNewer() {
        #expect(inbox.clearing(upTo: 11).items.map(\.id) == [12])
    }

    @Test("a failed clear restores the rows once, newest first, with newer arrivals")
    func clearAllRestores() {
        var after = inbox.clearing(upTo: 12)
        after.items = [item(13), item(12)] // 12 is back from a reload
        #expect(after.restoring(inbox.items).items.map(\.id) == [13, 12, 11, 10])
    }
}
