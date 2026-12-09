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

    func store(_ counter: Counter, time: ManualClock, count: Int = 4) -> ChatUnreadStore {
        let g = group
        return ChatUnreadStore(interval: .seconds(1), clock: time.clock, fetch: {
            counter.bump()
            return [ChatUnreadRow(groupID: g, unreadCount: count, muted: false, lastMessageAt: nil)]
        })
    }

    @Test func firstRefreshRunsAtOnceAndFillsCounts() async {
        let c = Counter(), time = ManualClock(); let s = store(c, time: time)
        s.refresh()
        #expect(await Wait.until { c.value == 1 && s.count(for: group) == 4 })
        #expect(s.count(for: UUID()) == 0 && time.waiterCount == 0)
    }

    @Test func burstCollapsesToOneImmediateAndOneTrailingCall() async {
        let c = Counter(), time = ManualClock(); let s = store(c, time: time)
        s.refresh()
        #expect(await Wait.until { c.value == 1 })
        for _ in 0..<10 { s.refresh() }
        #expect(await Wait.until { time.waiterCount == 1 })       // one trailing call is waiting
        await Wait.settle()
        #expect(c.value == 1)
        time.advance(by: .seconds(1))
        #expect(await Wait.until { c.value == 2 })
        await Wait.settle()
        #expect(c.value == 2 && time.waiterCount == 0)
    }

    @Test func callsAreAtLeastOneIntervalApart() async {
        let c = Counter(), time = ManualClock(); let s = store(c, time: time)
        s.refresh()
        #expect(await Wait.until { c.value == 1 })
        time.advance(by: .milliseconds(300))
        s.refresh()                                              // within the interval: must wait
        #expect(await Wait.until { time.waiterCount == 1 })
        time.advance(by: .milliseconds(600))                     // 900 ms after the first call
        await Wait.settle()
        #expect(c.value == 1)
        time.advance(by: .milliseconds(100))                     // 1000 ms
        #expect(await Wait.until { c.value == 2 })
    }

    @Test func aTriggerAfterTheIntervalRunsAtOnce() async {
        let c = Counter(), time = ManualClock(); let s = store(c, time: time)
        s.refresh()
        #expect(await Wait.until { c.value == 1 })
        time.advance(by: .seconds(5))
        s.refresh()
        #expect(await Wait.until { c.value == 2 })
        #expect(time.waiterCount == 0)
    }

    @Test func stoppingCancelsTheWaitingTrailingCall() async {
        let c = Counter(), time = ManualClock(); let s = store(c, time: time)
        s.refresh()
        #expect(await Wait.until { c.value == 1 })
        s.refresh()
        #expect(await Wait.until { time.waiterCount == 1 })
        await s.stop()
        #expect(await Wait.until { time.waiterCount == 0 })
        time.advance(by: .seconds(5))
        await Wait.settle()
        #expect(c.value == 1)
    }

    @Test func localMarkReadZeroesTheBadge() async {
        let c = Counter(); let s = store(c, time: ManualClock())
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
