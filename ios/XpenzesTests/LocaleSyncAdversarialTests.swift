import Foundation
import Testing
@testable import Xpenzes

/// QA: the app root's `.task(id: LocaleSync.key(...))` behaviour, replayed through the public key/apply path.
/// SwiftUI cancels the previous task when the id changes, then starts a new one; `Driver` does the same.
@MainActor
@Suite("LocaleSync adversarial")
struct LocaleSyncAdversarialTests {
    final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [AppLanguage] = []
        private var cancelledDuringSave = false
        func record(_ l: AppLanguage) { lock.lock(); log.append(l); lock.unlock() }
        func sawCancel() { lock.lock(); cancelledDuringSave = true; lock.unlock() }
        var saves: [AppLanguage] { lock.lock(); defer { lock.unlock() }; return log }
        var final: AppLanguage? { saves.last }
        var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelledDuringSave }
    }

    /// Mimics `.task(id:)`: a new key cancels the running task and starts another.
    final class Driver {
        let sync: LocaleSync
        var current: Task<Void, Never>?
        var all: [Task<Void, Never>] = []
        init(_ sync: LocaleSync) { self.sync = sync }
        @MainActor func set(_ key: LocaleSync.Key?) {
            current?.cancel()
            let t = Task { @MainActor in _ = await sync.apply(key) }
            current = t; all.append(t)
        }
        @MainActor func settle() async { for t in all { await t.value } }
    }

    /// Slow saves: earlier languages take longer, so a naive concurrent implementation would reorder.
    private func slowSync(_ server: Server) -> LocaleSync {
        LocaleSync { l in
            let ms: Int
            switch l { case .ja: ms = 60; case .zhHans: ms = 30; case .zhHant: ms = 15; default: ms = 2 }
            try? await Task.sleep(for: .milliseconds(ms))
            if Task.isCancelled { server.sawCancel() }
            server.record(l)
        }
    }

    @Test func flappingAtoBtoAEndsOnTheLastKey() async {
        let server = Server()
        let d = Driver(slowSync(server))
        let u = UUID()
        d.set(.init(user: u, language: .ja))
        d.set(.init(user: u, language: .en))
        d.set(.init(user: u, language: .ja))
        await d.settle()
        #expect(server.final == .ja)
        #expect(server.saves == [.ja, .en, .ja])   // in order, nothing dropped, nothing reordered
        #expect(!server.cancelled, "cancelling the waiting task must not cancel the save")
    }

    @Test func manyRapidFlipsKeepOrderAndFinalValue() async {
        let server = Server()
        let d = Driver(slowSync(server))
        let u = UUID()
        let langs: [AppLanguage] = [.ja, .zhHans, .zhHant, .en, .ja, .ja, .zhHans, .en, .zhHant, .zhHant, .ja, .en, .zhHans]
        for l in langs { d.set(.init(user: u, language: l)) }
        await d.settle()
        var expected: [AppLanguage] = []
        for l in langs where expected.last != l { expected.append(l) }
        #expect(server.saves == expected)
        #expect(server.final == .zhHans)
    }

    @Test func signOutMidSaveThenSameUserSignsInSavesAgain() async {
        let server = Server()
        let d = Driver(slowSync(server))
        let u = UUID()
        d.set(.init(user: u, language: .ja))
        try? await Task.sleep(for: .milliseconds(10))   // the ja save is in flight
        d.set(nil)                                      // sign-out
        d.set(.init(user: u, language: .ja))            // same user signs in again
        await d.settle()
        #expect(server.saves == [.ja, .ja])
        #expect(server.final == .ja)
    }

    @Test func userSwitchMidSaveEndsOnTheNewUsersLanguage() async {
        let server = Server()
        let d = Driver(slowSync(server))
        let a = UUID(), b = UUID()
        d.set(.init(user: a, language: .ja))
        try? await Task.sleep(for: .milliseconds(10))
        d.set(nil)
        d.set(.init(user: b, language: .en))
        await d.settle()
        #expect(server.saves == [.ja, .en])
        #expect(server.final == .en)
    }

    @Test func directUserSwitchWithoutSignedOutGapSavesForNewUser() async {
        let server = Server()
        let d = Driver(slowSync(server))
        let a = UUID(), b = UUID()
        d.set(.init(user: a, language: .zhHans))
        d.set(.init(user: b, language: .zhHans))   // same language, different user: must still save
        await d.settle()
        #expect(server.saves == [.zhHans, .zhHans])
    }

    @Test func fakeUITestSessionNeverSaves() async {
        let server = Server()
        let sync = slowSync(server)
        // --ui-test-signed-in: route == .main but session.userID == nil.
        for l in AppLanguage.allCases {
            let key = LocaleSync.key(isMain: true, user: nil, language: l)
            #expect(key == nil)
            #expect(await sync.apply(key) == false)
        }
        #expect(server.saves.isEmpty)
        // Not-main routes with a real user (createProfile, setNewPassword, loading) never save either.
        let u = UUID()
        for l in AppLanguage.allCases { #expect(LocaleSync.key(isMain: false, user: u, language: l) == nil) }
    }

    @Test func routeLeavingMainAndReturningForSameUserResavesOnce() async {
        let server = Server()
        let sync = slowSync(server)
        let u = UUID()
        #expect(await sync.apply(.init(user: u, language: .zhHant)))
        #expect(await sync.apply(LocaleSync.key(isMain: false, user: u, language: .zhHant)) == false)
        #expect(await sync.apply(LocaleSync.key(isMain: true, user: u, language: .zhHant)))
        #expect(await sync.apply(LocaleSync.key(isMain: true, user: u, language: .zhHant)) == false)
        #expect(server.saves == [.zhHant, .zhHant])
    }

    @Test func systemAndEnglishCollapseToOneKey() async {
        let server = Server()
        let sync = slowSync(server)
        let u = UUID()
        #expect(LocaleSync.key(isMain: true, user: u, language: .system) == LocaleSync.key(isMain: true, user: u, language: .en))
        #expect(await sync.apply(LocaleSync.key(isMain: true, user: u, language: .system)))
        #expect(await sync.apply(LocaleSync.key(isMain: true, user: u, language: .en)) == false)
        #expect(server.saves == [.en])
    }

    @Test func concurrentApplyFromManyTasksSavesEachDistinctChangeOnce() async {
        let server = Server()
        let sync = slowSync(server)
        let u = UUID()
        let tasks = (0..<30).map { _ in Task { @MainActor in await sync.apply(.init(user: u, language: .zhHans)) } }
        var trues = 0
        for t in tasks where await t.value { trues += 1 }
        #expect(trues == 1)
        #expect(server.saves == [.zhHans])
    }

    // MARK: The real (non-mocked) save path

    @Test func testHostSetsTheEnvironmentTheSaveGuardReliesOn() {
        // If this ever stops being true, ProfileLocaleAPI.save would write to the live profile from unit tests.
        #expect(ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil)
    }

    @Test func defaultLocaleSyncUsesTheRealSaveAndSkipsTheNetworkInTheTestHost() async {
        // The default LocaleSync runs the real ProfileLocaleAPI.save path.
        let sync = LocaleSync()
        let saved = await sync.apply(.init(user: UUID(), language: .ja))
        #expect(saved)
        // The real save reports it did not send the RPC from the test host (no timing involved).
        let sent = await ProfileLocaleAPI.save(.zhHant)
        #expect(sent == false, "the real save reached the network from the test host")
    }

    @Test func saveGuardSendsOnlyWithoutTheXCTestKey() {
        #expect(ProfileLocaleAPI.shouldSend(environment: [:]))
        #expect(ProfileLocaleAPI.shouldSend(environment: ["HOME": "/x"]))
        #expect(!ProfileLocaleAPI.shouldSend(environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]))
    }
}
