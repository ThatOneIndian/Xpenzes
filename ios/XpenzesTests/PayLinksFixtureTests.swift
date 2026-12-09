import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/payLinks.json: every case of every section.
@Suite("Pay links fixture")
struct PayLinksFixtureTests {
    struct File: Decodable {
        struct Handle: Decodable { let kind: String; let input: String; let valid: Bool; let normalized: String?; let error: String? }
        struct Display: Decodable { let kind: String; let handle: String; let expected: String }
        struct Encoding: Decodable { let input: String; let expected: String }
        struct Amount: Decodable { let amount: String; let currency: String; let expected: String }
        struct Note: Decodable { let groupName: String; let expected: String }
        struct Link: Decodable {
            let name: String; let kind: String; let handle: String; let amount: String; let currency: String
            let groupName: String; let context: String; let url: String; let amountPrefilled: Bool; let amountNote: String?
        }
        let handles: [Handle]
        let display: [Display]
        let encoding: [Encoding]
        let amounts: [Amount]
        let notes: [Note]
        let links: [Link]
    }

    let file: File = try! Fixtures.decode(File.self, from: "payLinks.json")

    @Test func handles() {
        #expect(file.handles.count >= 54, "at least 18 cases per kind")
        for kind in PayKind.allCases { #expect(file.handles.filter { $0.kind == kind.rawValue }.count >= 18, "\(kind)") }
        for c in file.handles {
            let kind = PayKind(rawValue: c.kind)!
            switch PayLinks.normalizeHandle(kind, c.input) {
            case .success(let value):
                #expect(c.valid && value == c.normalized, "\(c.kind) \(c.input.debugDescription): got \(value)")
            case .failure(let error):
                #expect(!c.valid && error.rawValue == c.error, "\(c.kind) \(c.input.debugDescription): got \(error)")
            }
        }
    }

    @Test func display() {
        #expect(file.display.count >= 3)
        for c in file.display { #expect(PayLinks.displayHandle(PayKind(rawValue: c.kind)!, c.handle) == c.expected, "\(c.kind)") }
    }

    @Test func encoding() {
        #expect(file.encoding.count >= 30)
        for c in file.encoding { #expect(PayLinks.percentEncode(c.input) == c.expected, "\(c.input.debugDescription)") }
    }

    @Test func amounts() {
        #expect(file.amounts.count >= 20)
        for c in file.amounts {
            let value = Money.parse(c.amount)!
            #expect(PayLinks.formatAmount(value, Currency(code: c.currency)) == c.expected, "\(c.amount) \(c.currency)")
        }
    }

    @Test func notes() {
        #expect(file.notes.count >= 13)
        for c in file.notes { #expect(PayLinks.noteText(c.groupName) == c.expected, "\(c.groupName.prefix(30))") }
    }

    @Test func links() {
        #expect(file.links.count >= 39)
        for c in file.links {
            let link = PayLinks.buildPayLink(kind: PayKind(rawValue: c.kind)!, handle: c.handle, amount: Money.parse(c.amount)!,
                                             currency: Currency(code: c.currency), groupName: c.groupName,
                                             context: PayLinkContext(rawValue: c.context)!)
            #expect(link.url == c.url, "\(c.name)")
            #expect(link.amountPrefilled == c.amountPrefilled, "\(c.name)")
            #expect(link.amountNote?.rawValue == c.amountNote, "\(c.name)")
        }
    }

    /// Every URL the builder can produce must be a URL the system can open.
    @Test func linksAreOpenableUrls() {
        for c in file.links { #expect(URL(string: c.url) != nil, "\(c.name)") }
    }
}
