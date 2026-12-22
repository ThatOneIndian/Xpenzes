import SwiftUI
import UIKit

/// specs/undo-delete.md: deletes wait here until the undo time is over, then run. App-wide, so
/// Home and Groups can finish a waiting delete before they load balances.
@Observable @MainActor
final class ExpenseDeleteQueue {
    struct Waiting: Equatable, Sendable {
        let expenseID: Int
        let groupID: UUID
        let isSettlement: Bool
    }

    static let shared = ExpenseDeleteQueue()

    /// The delete that can still be undone (one at a time).
    private(set) var waiting: Waiting?
    /// Expenses to leave out of the group: waiting, being deleted, or deleted. Ids are never
    /// reused, so deleted ones stay here and a slow, older load can't bring them back.
    private(set) var hidden: Set<Int> = []
    /// Deletes being sent (or whose group is reloading), by expense id.
    private var running: [Int: (groupID: UUID, task: Task<Void, Never>)] = [:]

    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var onFinished: (@MainActor (Error?) async -> Void)?
    private let delete: @Sendable (Int) async throws -> Void
    /// Whether the server still has the expense; asked only after a failed delete.
    private let exists: @Sendable (Int) async throws -> Bool
    private let sleep: @Sendable (Duration) async throws -> Void

    init(delete: @escaping @Sendable (Int) async throws -> Void = { try await GroupDetailAPI.deleteExpense(id: $0) },
         exists: @escaping @Sendable (Int) async throws -> Bool = { try await GroupDetailAPI.expenseExists(id: $0) },
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.delete = delete
        self.exists = exists
        self.sleep = sleep
    }

    /// Rule 1: longer when a screen reader or switch has to reach the button.
    static var window: Duration {
        UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning ? .seconds(15) : .seconds(5)
    }

    /// True while a group's balances still include an expense that is going away.
    func isBusy(groupID: UUID) -> Bool {
        waiting?.groupID == groupID || running.values.contains { $0.groupID == groupID }
    }

    /// Hides the expense and starts the undo time. `onFinished` gets nil once it's deleted, or the
    /// error (the expense is visible again by then).
    func hold(_ delete: Waiting, window: Duration, onFinished: @escaping @MainActor (Error?) async -> Void) {
        runWaiting() // rule 5: one delete waits at a time
        waiting = delete
        hidden.insert(delete.expenseID)
        self.onFinished = onFinished
        timer = Task { [weak self, sleep] in
            guard (try? await sleep(window)) != nil, !Task.isCancelled else { return }
            self?.runWaiting()
        }
    }

    /// Rule 3.
    func undo() {
        guard let waiting else { return }
        hidden.remove(waiting.expenseID)
        clearWaiting()
    }

    /// Rule 8: someone else deleted it meanwhile, so there's nothing to send.
    func dropWaiting() { clearWaiting() }

    /// Rule 5: runs the waiting delete now and returns when no delete is running.
    func flush() async {
        runWaiting()
        for item in running.values { await item.task.value }
    }

    private func clearWaiting() {
        timer?.cancel()
        timer = nil
        waiting = nil
        onFinished = nil
    }

    private func runWaiting() {
        guard let item = waiting else { return }
        let finished = onFinished
        clearWaiting()
        let task = Task { [delete, exists] in
            do {
                try await delete(item.expenseID)
                await finished?(nil)
            } catch {
                // Rule 8: someone else's delete can win the race; the server then refuses ours with a
                // permission error, but the expense is gone, which is what was asked for.
                let gone = (try? await exists(item.expenseID)) == false
                if !gone { hidden.remove(item.expenseID) }
                await finished?(gone ? nil : error)
            }
            running[item.expenseID] = nil
        }
        running[item.expenseID] = (item.groupID, task)
    }
}

extension GroupDetailData {
    /// Without these expenses and their shares.
    func hiding(_ ids: Set<Int>) -> GroupDetailData {
        guard expenses.contains(where: { ids.contains($0.id) }) else { return self }
        var copy = self
        copy.expenses.removeAll { ids.contains($0.id) }
        copy.shares.removeAll { ids.contains($0.expenseID) }
        return copy
    }
}

/// Keeps the app running for a moment after it goes to the background.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// The bar above "Add expense" while a delete can be undone.
struct UndoDeleteBar: View {
    let waiting: ExpenseDeleteQueue.Waiting
    let onUndo: () -> Void

    private var message: String {
        waiting.isSettlement ? String(localized: "Payment deleted", bundle: .ui) : String(localized: "Expense deleted", bundle: .ui)
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(message).font(Theme.body(Theme.FontSize.body)).foregroundStyle(Theme.Colors.text)
            Spacer(minLength: 0)
            Button(action: onUndo) {
                Text("Undo").font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.accent)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("undo_delete_button")
        }
        .padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 4)
        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.Colors.border, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("undo_delete_bar")
        // Again when a second delete replaces the first.
        .task(id: waiting.expenseID) { AccessibilityNotification.Announcement(message).post() }
    }
}
