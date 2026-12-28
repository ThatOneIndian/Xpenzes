import Foundation
import Testing
@testable import Xpenzes

@Suite("Shared fixtures")
struct FixtureHarnessTests {
    static let expectedFiles = [
        "amountMath.json", "balances.json", "categories.json", "chatPhoto.json", "csv.json", "currency.json", "customSplit.json", "duplicateExpense.json", "extraUnits.json", "groupStats.json", "groupSummary.json",
        "invite.json", "leaveGroup.json", "mentions.json", "payLinks.json", "payers.json", "pendingExpense.json", "receipt.json", "splitMath.json",
    ]

    @Test("every fixture file is bundled")
    func allFilesPresent() {
        #expect(Fixtures.fileNames == Self.expectedFiles)
    }

    @Test("fixture parses and has at least one case list", arguments: expectedFiles)
    func parses(fileName: String) throws {
        let object = try JSONSerialization.jsonObject(with: Fixtures.data(fileName))
        let root = try #require(object as? [String: Any])
        let caseLists = root.values.compactMap { $0 as? [Any] }
        #expect(!caseLists.isEmpty)
        #expect(caseLists.allSatisfy { !$0.isEmpty })
    }

    @Test("invite fixture uses the app's URL scheme")
    func inviteScheme() throws {
        struct Invite: Decodable { let scheme: String }
        let invite = try Fixtures.decode(Invite.self, from: "invite.json")
        #expect(invite.scheme == AppConfig.urlScheme)
    }
}
