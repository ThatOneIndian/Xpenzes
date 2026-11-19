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
}
