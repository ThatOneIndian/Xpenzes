import Foundation
import Supabase
import Testing
@testable import Xpenzes

/// specs/chat-safety.md.
@MainActor
struct SafetyTests {
    private actor Server {
        var blocked: [UUID] = []
        var accepted: Int?
        var error: Error?
        var termsReads = 0
        /// Seconds the terms check takes.
        var delay: Duration = .zero

        func set(blocked: [UUID] = [], accepted: Int? = nil, error: Error? = nil, delay: Duration = .zero) {
            self.blocked = blocked
            self.accepted = accepted
            self.error = error
            self.delay = delay
        }

        private func check() throws { if let error { throw error } }
        func block(_ id: UUID) throws { try check(); blocked.append(id) }
        func unblock(_ id: UUID) throws { try check(); blocked.removeAll { $0 == id } }
        func list() throws -> [BlockedPerson] { try check(); return blocked.map { BlockedPerson(id: $0, fullName: " ", username: nil) } }
        func terms() async throws -> Int? {
            termsReads += 1
            try check()
            if delay > .zero { try await Task.sleep(for: delay) }
            return accepted
        }
        func accept(_ version: Int) throws { try check(); accepted = version }

        nonisolated var service: SafetyService {
            SafetyService(block: { try await self.block($0) }, unblock: { try await self.unblock($0) }, blocked: { try await self.list() },
                          report: { _, _, _ in }, acceptedTerms: { _ in try await self.terms() }, acceptTerms: { try await self.accept($0) })
        }
    }

    private let server = Server()
    private let me = UUID(), other = UUID()

    // MARK: Blocked people

    @Test func blockedPeopleLoadForTheAccountAndAreForgottenOnSignOut() async {
        await server.set(blocked: [other])
        let store = BlockStore(service: server.service)
        await store.start(userID: me)
        #expect(store.ids == [other])
        await store.start(userID: nil)
        #expect(store.ids.isEmpty)
    }

    @Test func blockAndUnblockUpdateTheSetOnlyWhenTheServerAgrees() async throws {
        let store = BlockStore(service: server.service)
        await store.start(userID: me)
        try await store.block(other)
        #expect(store.ids == [other])
        await server.set(error: URLError(.notConnectedToInternet))
        await #expect(throws: URLError.self) { try await store.unblock(other) }
        #expect(store.ids == [other])
        await server.set()
        try await store.unblock(other)
        #expect(store.ids.isEmpty)
    }

    // MARK: Terms

    private func gate(timeout: Duration = .seconds(5)) -> TermsGate {
        TermsGate(service: server.service, defaults: UserDefaults(suiteName: "SafetyTests.\(UUID().uuidString)")!, timeout: timeout)
    }

    @Test func neverAcceptedOrAnOlderVersionNeedsTheScreen() async {
        #expect(await gate().check(me) == .needed)
        await server.set(accepted: TermsGate.version - 1)
        #expect(await gate().check(me) == .needed)
    }

    @Test func acceptedElsewhereIsRemembered() async {
        await server.set(accepted: TermsGate.version)
        let gate = gate()
        #expect(await gate.check(me) == .accepted)
        #expect(await gate.check(me) == .accepted)
        #expect(await server.termsReads == 1)
    }

    @Test func offlineLetsInButAsksAgain() async {
        let gate = gate()
        await server.set(error: URLError(.notConnectedToInternet))
        #expect(await gate.check(me) == .accepted)
        await server.set()
        #expect(await gate.check(me) == .needed)
    }

    @Test func aSlowServerLetsIn() async {
        await server.set(delay: .seconds(60))
        let gate = gate(timeout: .milliseconds(50))
        #expect(await gate.check(me) == .accepted)
        #expect(!gate.isKnown(me))
    }

    @Test func acceptingIsPerAccountAndOnlyOnceSaved() async throws {
        let gate = gate()
        await server.set(error: URLError(.notConnectedToInternet))
        await #expect(throws: URLError.self) { try await gate.accept(me) }
        #expect(!gate.isKnown(me))
        await server.set()
        try await gate.accept(me)
        #expect(gate.isKnown(me) && !gate.isKnown(other))
    }

    // MARK: Server names

    @Test func errorCodes() {
        func error(_ code: String) -> SafetyError? { SafetyError(PostgrestError(code: code, message: "x")) }
        #expect(error("OC422") == .offensive && error("BL403") == .noContact)
        #expect(error("RP404") == .gone && error("RP429") == .tooManyReports)
        #expect(error("GC429") == nil && SafetyError(URLError(.timedOut)) == nil)
        #expect(AuthAPIError.from(PostgrestError(code: "BL403", message: "x")) == .server(SafetyError.noContact.message))
    }

    /// The server's CHECK constraints (content_reports).
    @Test func reportNames() {
        #expect(ReportKind.allCases.map(\.rawValue) == ["message", "comment", "expense", "person"])
        #expect(ReportReason.allCases.map(\.rawValue) == ["spam", "harassment", "hate", "sexual", "violence", "other"])
        let id = UUID()
        #expect(ReportTarget.person(SafetyPerson(id: id, name: "Ana")).id == id.uuidString.lowercased())
    }
}
