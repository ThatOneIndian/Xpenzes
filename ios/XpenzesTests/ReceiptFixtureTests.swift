import Foundation
import Testing
@testable import Xpenzes

/// shared/fixtures/receipt.json
@Suite("Receipt fixture")
struct ReceiptFixtureTests {
    struct File: Decodable {
        struct Parse: Decodable {
            struct Expected: Decodable { let merchant: String; let items: [[String]]; let tax: String; let tip: String; let total: String; let currency: String }
            let name: String; let text: String; let expected: Expected
        }
        struct SplitCase: Decodable {
            struct Expected: Decodable { let memberShares: [String: String]; let subtotal: String?; let totalCalculated: String? }
            let name: String; let items: [Item]; let tax: String; let tip: String; let taxDistribution: String; let decimalPlaces: Int; let expected: Expected
        }
        /// ["name", "price", ["a", "b"]]
        struct Item: Decodable {
            let name: String; let price: String; let assigned: [String]
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                name = try c.decode(String.self); price = try c.decode(String.self); assigned = try c.decode([String].self)
            }
        }
        /// [text, left, top, height] with nulls when unplaced.
        struct Line: Decodable {
            let text: String; let left: Double?; let top: Double?; let height: Double?
            init(from decoder: Decoder) throws {
                var c = try decoder.unkeyedContainer()
                text = try c.decode(String.self)
                left = try c.decodeIfPresent(Double.self); top = try c.decodeIfPresent(Double.self); height = try c.decodeIfPresent(Double.self)
            }
        }
        struct Rows: Decodable { let name: String; let lines: [Line]; let expected: String }
        let parseReceiptText: [Parse]
        let parseJapaneseReceiptText: [Parse]
        let calculateMemberSplits: [SplitCase]
        let rowsFromOcrLines: [Rows]
    }

    let file: File = try! Fixtures.decode(File.self, from: "receipt.json")
    private func d(_ s: String) -> Decimal { Money.parse(s)! }

    @Test func parseReceiptText() {
        for c in file.parseReceiptText + file.parseJapaneseReceiptText {
            let r = ReceiptLogic.parse(c.text)
            #expect(r.merchant == c.expected.merchant, "\(c.name): merchant")
            #expect(r.items.map(\.name) == c.expected.items.map { $0[0] }, "\(c.name): item names")
            #expect(r.items.map(\.price) == c.expected.items.map { d($0[1]) }, "\(c.name): item prices")
            #expect(r.tax == d(c.expected.tax), "\(c.name): tax")
            #expect(r.tip == d(c.expected.tip), "\(c.name): tip")
            #expect(r.total == d(c.expected.total), "\(c.name): total")
            #expect(r.currency.code == c.expected.currency, "\(c.name): currency")
        }
    }

    @Test func calculateMemberSplits() {
        for c in file.calculateMemberSplits {
            let items = c.items.map { ReceiptItem(name: $0.name, price: d($0.price), assigned: $0.assigned) }
            let split = ReceiptLogic.split(items: items, tax: d(c.tax), tip: d(c.tip),
                                           distribution: .init(rawValue: c.taxDistribution)!,
                                           currency: c.decimalPlaces == 0 ? .jpy : .usd)
            #expect(split.byID == c.expected.memberShares.mapValues { d($0) }, "\(c.name): shares")
            if let s = c.expected.subtotal { #expect(split.subtotal == d(s), "\(c.name): subtotal") }
            if let t = c.expected.totalCalculated { #expect(split.totalCalculated == d(t), "\(c.name): total") }
        }
    }

    @Test func rowsFromOcrLines() {
        for c in file.rowsFromOcrLines {
            let lines = c.lines.map { l in
                OcrLine(text: l.text, frame: l.left.map { ($0, l.top ?? 0, 100, l.height ?? 0) })
            }
            #expect(ReceiptLogic.rows(from: lines) == c.expected, "\(c.name)")
        }
    }

    @Test func japaneseDetection() {
        #expect(ReceiptLogic.looksJapanese("ラーメン 1200"))
        #expect(ReceiptLogic.looksJapanese("Total ¥1,200"))
        #expect(!ReceiptLogic.looksJapanese("Burger 10.00"))
    }
}
