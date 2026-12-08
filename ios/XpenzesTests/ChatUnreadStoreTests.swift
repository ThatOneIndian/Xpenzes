import Foundation
import Testing
@testable import Xpenzes

@MainActor
struct ChatUnreadStoreTests {
    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
        func bump() { lock.lock(); n += 1; lock.unlock() }
    }
    let group = UUID()

    func store(_ counter: Counter, interval: Duration = .milliseconds(150), count: Int = 4) -> ChatUnreadStore {
        let g = group
        return ChatUnreadStore(interval: interval, fetch: {
            counter.bump()
            return [ChatUnreadRow(groupID: g, unreadCount: count, muted: false, lastMessageAt: nil)]
        })
    }

    @Test func firstRefreshRunsAtOnceAndFillsCounts() async {
        let c = Counter(); let s = store(c)
        s.refresh()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(c.value == 1 && s.count(for: group) == 4 && s.count(for: UUID()) == 0)
    }

    @Test func burstCollapsesToOneImmediateAndOneTrailingCall() async {
        let c = Counter(); let s = store(c)
        for _ in 0..<10 { s.refresh(); await Task.yield() }
        try? await Task.sleep(for: .milliseconds(450))
        #expect(c.value == 2)
    }

    @Test func callsAreAtLeastOneIntervalApart() async {
        let c = Counter(); let s = store(c)
        s.refresh()
        try? await Task.sleep(for: .milliseconds(30))
        s.refresh()                              // within the interval: must wait
        try? await Task.sleep(for: .milliseconds(30))
        #expect(c.value == 1)
        try? await Task.sleep(for: .milliseconds(250))
        #expect(c.value == 2)
    }

    @Test func localMarkReadZeroesTheBadge() async {
        let c = Counter(); let s = store(c)
        await s.reload()
        s.markReadLocally(group)
        #expect(s.count(for: group) == 0)
    }

    @Test func failedFetchKeepsOldCounts() async {
        let g = group
        let calls = Counter()
        let s = ChatUnreadStore(interval: .milliseconds(10), fetch: {
            calls.bump()
            if calls.value > 1 { throw URLError(.notConnectedToInternet) }
            return [ChatUnreadRow(groupID: g, unreadCount: 2, muted: false, lastMessageAt: nil)]
        })
        await s.reload(); await s.reload()
        #expect(s.count(for: group) == 2)
    }
}
