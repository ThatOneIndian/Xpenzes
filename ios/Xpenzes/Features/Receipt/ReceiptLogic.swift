import Foundation

/// Receipt parsing and splitting (legacy utils/receiptScanner.ts, shared/fixtures/receipt.json).
/// Money is Decimal; positions on the photo are plain Doubles (geometry, not money).
struct ReceiptItem: Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var price: Decimal
    var assigned: [String] = []
}

struct ScannedReceipt: Equatable, Sendable {
    var merchant: String
    var items: [ReceiptItem]
    var tax: Decimal
    var tip: Decimal
    var total: Decimal
    var currency: Currency
}

struct OcrLine: Sendable {
    let text: String
    /// left, top, width, height in image coordinates (top-left origin); nil when unknown.
    let frame: (left: Double, top: Double, width: Double, height: Double)?
}

enum ReceiptLogic {
    // MARK: Regex helpers (ICU, close to JavaScript for these patterns)

    private static func regex(_ pattern: String, caseInsensitive: Bool = true) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    private static func test(_ pattern: String, _ text: String, caseInsensitive: Bool = true) -> Bool {
        regex(pattern, caseInsensitive: caseInsensitive).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func groups(_ pattern: String, _ text: String, caseInsensitive: Bool = true) -> [String]? {
        let re = regex(pattern, caseInsensitive: caseInsensitive)
        guard let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static func replace(_ pattern: String, in text: String, with template: String = "") -> String {
        regex(pattern).stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    static let totalKeywords = #"\b(total|grand\s*total|amount\s*due|balance\s*due|total\s*due|amt\s*due|order\s*total)\b"#
    static let subtotalKeywords = #"\b(sub\s*total|subtotal|sub-total|net\s*amount|food\s*total|item\s*total)\b"#
    static let taxKeywords = #"\b(sales\s*tax|state\s*tax|city\s*tax|local\s*tax|tax|vat|gst|hst|pst)\b"#
    static let tipKeywords = #"\b(tip|gratuity|service\s*charge|auto\s*grat|srv\s*chg)\b"#
    static let ignoreKeywords = #"\b(visa|mastercard|amex|discover|debit|credit|cash|change|tender|tendered|card\s*#|auth\s*code|approval|aid\s*:|tvr\s*:|thank\s*you|welcome|customer\s*copy|merchant\s*copy|server\s*:|table\s*:|guests?\s*:|check\s*#|order\s*#|receipt\s*#|trans\s*#|terminal|tel\s*:|phone|www\.|http|cashier|register|points|balance|savings|you\s*saved|discount\s*total)\b"#
    static let decimalPriceEnd = #"^(.*?)\s+[$€£¥]?\s*(\d{1,5}(?:,\d{3})*\.\d{2})\s*[A-Z%]?$"#
    static let jpyPriceEnd = #"^(.*?)\s+[¥$]?\s*(\d{2,6}(?:,\d{3})*|\d{1,3},\d{3})\s*[A-Z*]?$"#

    /// NT$/NTD/TWD/新台幣 -> TWD, ¥/JPY/円 -> JPY, € -> EUR, £ -> GBP, else USD (rule 4).
    static func detectCurrency(_ text: String) -> Currency {
        if test(#"NT\$|\bNTD\b|\bTWD\b|新[台臺]幣"#, text, caseInsensitive: false) { return .twd }
        if test(#"¥|\bJPY\b|円"#, text, caseInsensitive: false) { return .jpy }
        if test(#"€|\bEUR\b"#, text, caseInsensitive: false) { return .eur }
        if test(#"£|\bGBP\b"#, text, caseInsensitive: false) { return .gbp }
        return .usd
    }

    /// Spec rule 2: re-run OCR in Japanese when the text has ¥, 円 or kana.
    static func looksJapanese(_ text: String) -> Bool {
        test(#"[¥円\x{3040}-\x{30FF}]"#, text, caseInsensitive: false)
    }

    private static func priceValue(_ raw: String, jpy: Bool) -> Decimal {
        let cleaned = raw.filter { !"$€£¥, ".contains($0) && !$0.isWhitespace }
        guard let value = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")), value >= 0 else { return 0 }
        return jpy ? Money.round(value, scale: 0) : value
    }

    // MARK: parseReceiptText

    static func parse(_ rawText: String) -> ScannedReceipt {
        let currency = detectCurrency(rawText)
        // Whole-unit currencies (JPY, TWD) also accept prices without decimals.
        let jpy = currency.decimals == 0
        let lines = rawText.components(separatedBy: .newlines)
            // "NT$250" -> "$250", so the price patterns read Taiwan prices.
            .map { replace(#"\t+"#, in: $0, with: "   ").replacingOccurrences(of: "NT$", with: "$").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var merchant = ""
        for line in lines.prefix(6) {
            let candidate = replace(#"[*#=_~-]+"#, in: line).trimmingCharacters(in: .whitespaces)
            if candidate.count >= 3, candidate.count <= 40,
               !test(#"^\d+$"#, candidate),
               !test(#"\d{1,2}[/\-]\d{1,2}[/\-]\d{2,4}"#, candidate),
               !test(#"\d{3}[\-.\s]\d{3}[\-.\s]\d{4}"#, candidate),
               !test(#"\b(st|ave|rd|blvd|dr|ln|way|suite|ste|fl|floor|tel|phone|receipt|welcome)\b"#, candidate),
               !test(decimalPriceEnd, candidate) {
                merchant = candidate
                break
            }
        }

        var items: [ReceiptItem] = []
        var tax: Decimal = 0, tip: Decimal = 0, total: Decimal = 0, subtotal: Decimal = 0
        let limit: Decimal = jpy ? 500_000 : 10_000

        for line in lines {
            guard let match = groups(decimalPriceEnd, line) ?? (jpy ? groups(jpyPriceEnd, line) : nil) else { continue }
            var label = match[1].trimmingCharacters(in: .whitespaces)
            let price = priceValue(match[2], jpy: jpy)
            guard price > 0, price <= limit else { continue }

            var quantity = 1
            if let q = groups(#"^(\d{1,2})\s*[xX@]?\s+(.+)$"#, label), !test(#"^\d{3,}$"#, q[2]) {
                quantity = Int(q[1]) ?? 1
                label = q[2].trimmingCharacters(in: .whitespaces)
            }
            label = replace(#"[.\-_]{2,}\s*$"#, in: label).trimmingCharacters(in: .whitespaces)
            label = replace(#"\s*@\s*[$€£¥]?\d+(\.\d{2})?$"#, in: label).trimmingCharacters(in: .whitespaces)
            guard label.count >= 2 else { continue }

            if test(subtotalKeywords, label) { subtotal = price; continue }
            if test(taxKeywords, label) { tax = Money.round(tax + price, to: currency); continue }
            if test(tipKeywords, label) {
                // Suggested-tip helper lines ("18% Tip 4.50").
                if test(#"\b(15|18|20|22|25)\s*%|\bsuggested\b"#, line) { continue }
                tip = Money.round(tip + price, to: currency)
                continue
            }
            if test(totalKeywords, label) { if price >= total { total = price }; continue }
            if test(ignoreKeywords, label) { continue }
            if test(#"^\d+[\-/\s:]\d+"#, label) || test(#"^[\d\s#*\-]+$"#, label) { continue }

            items.append(ReceiptItem(name: quantity > 1 ? "\(quantity)x \(label)" : label, price: price))
        }

        let itemsSum = items.reduce(Decimal(0)) { $0 + $1.price }
        if tax == 0, total > itemsSum + tip, subtotal > 0, abs(subtotal - itemsSum) < Decimal(string: "0.05")! {
            let inferred = total - subtotal - tip
            if inferred > 0, inferred < subtotal * Decimal(string: "0.25")! { tax = Money.round(inferred, to: currency) }
        }
        if total <= 0 { total = Money.round(itemsSum + tax + tip, to: currency) }
        return ScannedReceipt(merchant: merchant, items: items, tax: tax, tip: tip, total: total, currency: currency)
    }

    // MARK: rowsFromOcrLines

    /// Lines whose vertical centers are within 0.6 × the median line height are one row, ordered
    /// left to right and joined with three spaces. Lines without a box go last.
    static func rows(from lines: [OcrLine]) -> String {
        struct Placed { let text: String; let left: Double; let centerY: Double; let height: Double }
        let placed = lines.compactMap { l -> Placed? in
            let t = l.text.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, let f = l.frame, f.height > 0 else { return nil }
            return Placed(text: t, left: f.left, centerY: f.top + f.height / 2, height: f.height)
        }
        let unplaced = lines.filter { l in
            !l.text.trimmingCharacters(in: .whitespaces).isEmpty && !(l.frame.map { $0.height > 0 } ?? false)
        }.map { $0.text.trimmingCharacters(in: .whitespaces) }
        guard !placed.isEmpty else { return unplaced.joined(separator: "\n") }

        let heights = placed.map(\.height).sorted()
        let tolerance = heights[heights.count / 2] * 0.6
        var rows: [(centerY: Double, parts: [(text: String, left: Double)])] = []
        for line in placed.sorted(by: { $0.centerY < $1.centerY }) {
            if let i = rows.firstIndex(where: { abs($0.centerY - line.centerY) <= tolerance }) {
                let n = Double(rows[i].parts.count)
                rows[i].centerY = (rows[i].centerY * n + line.centerY) / (n + 1)
                rows[i].parts.append((line.text, line.left))
            } else {
                rows.append((line.centerY, [(line.text, line.left)]))
            }
        }
        let text = rows.sorted { $0.centerY < $1.centerY }
            .map { $0.parts.sorted { $0.left < $1.left }.map(\.text).joined(separator: "   ") }
        return (text + unplaced).joined(separator: "\n")
    }

    // MARK: calculateMemberSplits

    enum ExtraDistribution: String, Sendable { case proportional, equal }

    struct Split: Equatable {
        /// In first-assigned order.
        var shares: [(id: String, amount: Decimal)]
        var subtotal: Decimal
        var totalCalculated: Decimal

        static func == (a: Split, b: Split) -> Bool {
            a.subtotal == b.subtotal && a.totalCalculated == b.totalCalculated
                && a.shares.map(\.id) == b.shares.map(\.id) && a.shares.map(\.amount) == b.shares.map(\.amount)
        }

        var byID: [String: Decimal] { Dictionary(uniqueKeysWithValues: shares.map { ($0.id, $0.amount) }) }
    }

    /// Shared items split equally among their assignees; tax + tip spread proportionally to item
    /// spend (or equally); leftover minor units go to the largest remainders (ties:
    /// `turnOrder`, else first assigned) so shares sum to the rounded total. Unassigned items are ignored.
    static func split(items: [ReceiptItem], tax: Decimal, tip: Decimal, distribution: ExtraDistribution, currency: Currency,
                      turnOrder: [String] = []) -> Split {
        var order: [String] = []
        var itemTotals: [String: Decimal] = [:]
        for item in items where !item.assigned.isEmpty {
            let share = item.price / Decimal(item.assigned.count)
            for id in item.assigned {
                if itemTotals[id] == nil { order.append(id) }
                itemTotals[id, default: 0] += share
            }
        }
        guard !order.isEmpty else { return Split(shares: [], subtotal: 0, totalCalculated: 0) }

        let factor = ExpenseMath.unitFactor(currency)
        let itemsSubtotal = order.reduce(Decimal(0)) { $0 + itemTotals[$1]! }
        let extra = tax + tip
        let targetUnits = Money.round((itemsSubtotal + extra) * factor, scale: 0)

        var entries: [(id: String, units: Decimal, fraction: Decimal)] = order.map { id in
            let mine = itemTotals[id]!
            var extraShare: Decimal = 0
            if extra > 0 {
                extraShare = distribution == .proportional && itemsSubtotal > 0
                    ? mine / itemsSubtotal * extra
                    : extra / Decimal(order.count)
            }
            let raw = (mine + extraShare) * factor
            let floored = Money.round(raw, scale: 0, mode: .down)
            return (id, floored, raw - floored)
        }
        var remainder = targetUnits - entries.reduce(Decimal(0)) { $0 + $1.units }
        let turns = entries.map { turnOrder.firstIndex(of: $0.id) ?? -1 }
        let byFraction = entries.indices.sorted { a, b in
            if entries[a].fraction != entries[b].fraction { return entries[a].fraction > entries[b].fraction }
            return turns[a] != turns[b] ? turns[a] < turns[b] : a < b
        }
        for i in byFraction where remainder > 0 {
            entries[i].units += 1
            remainder -= 1
        }
        let shares = entries.map { ($0.id, $0.units / factor) }
        return Split(shares: shares, subtotal: Money.round(itemsSubtotal, to: currency),
                     totalCalculated: shares.reduce(Decimal(0)) { $0 + $1.1 })
    }
}
