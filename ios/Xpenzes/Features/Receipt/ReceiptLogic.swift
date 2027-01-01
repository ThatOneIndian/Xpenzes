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
    static let suggestedTip = #"\b(15|18|20|22|25)\s*%|\bsuggested\b"#
    /// A percentage the restaurant added itself, not a suggestion.
    static let chargedTip = #"\b(auto|automatic|mandatory|service\s*charge|srv\s*chg)\b"#
    static let ignoreKeywords = #"\b(visa|mastercard|amex|discover|debit|credit|cash|change|tender|tendered|card\s*#|auth\s*code|approval|aid\s*:|tvr\s*:|thank\s*you|welcome|customer\s*copy|merchant\s*copy|server\s*:|table\s*:|guests?\s*:|check\s*#|order\s*#|receipt\s*#|trans\s*#|terminal|tel\s*:|phone|www\.|http|cashier|register|points|balance|savings|you\s*saved|discount\s*total)\b"#
    static let decimalPriceEnd = #"^(.*?)\s+[$€£¥]?\s*(\d{1,5}(?:,\d{3})*\.\d{2})\s*[A-Z%]?$"#
    static let jpyPriceEnd = #"^(.*?)(?:\s+[¥\\$*#Y]?|[¥\\])\s*(\d{2,6}(?:,\d{3})*|\d{1,3},\d{3})\s*円?\s*[A-Z*※]?[\s()※軽内外込抜税]*$"#

    // Japanese receipts (spec rule 4a). No \b: Japanese has no spaces between words.
    static let jaSubtotal = #"小計|税抜(?:合計|計|金額)"#
    static let jaNoise = #"対[象像譲]|%\s*対|点数|ポイント|番号|預|お?釣(?:り|銭)|^お?釣$|残高|(?:値引|割引|クーポン)(?!後)"#
    static let jaIncludedTax = #"(?:内|うち)\s*(?:消費)?税"#
    static let jaTaxSum = #"税(?:額)?等?合計"#
    static let jaTax = #"消費税|外税|税額"#
    static let jaTip = #"サービス料|奉仕料"#
    static let jaTotal = #"[合音台]\s?計|総計|総額|会計|請求(?:金)?額|お買上げ?(?:計|額|金額)|現計|税込計"#
    static let jaIgnore = #"現金|クレジット|カード(?:支?払|決済|計)|^カード$|電子マネー|支払|領収|レシート|レジ(?!袋)|取引|伝票|担当|責任者|会員|客数|人数|電話|交通系|paypay|suica|pasmo|nanaco|waon|quicpay|楽天ペイ|d払い"#
    static let jaMarks: Set<String> = ["計", "税", "内", "外", "円", "点", "個", "数", "額"]
    static let jaText = #"[\x{3041}-\x{30FA}\x{4E00}-\x{9FFF}]"#
    static let jaUnitLine = #"^(?:単価|数量|@|\d[\d,.]*\s?円)"#
    static let jaLooseThousands = #"(?<!\d)(\d{1,3})\s?[,.]\s?(\d{3})(?!\d)"#
    static let jaReceipt = #"合計|小計|消費税|税込|領収|お釣|\d\s?円"#
    static let jaHeading = #"領収[書証]|納品書|レシート|明細|いらっしゃい|ありがとう|電話|〒|\d年\d{1,2}月"#

    /// NT$/NTD/TWD/新台幣 -> TWD, ¥/JPY/円 -> JPY, € -> EUR, £ -> GBP, Japanese text -> JPY, else USD (rule 4).
    static func detectCurrency(_ text: String) -> Currency {
        if test(#"NT\$|\bNTD\b|\bTWD\b|新[台臺]幣"#, text, caseInsensitive: false) { return .twd }
        if test(#"[¥￥]|\bJPY\b|円|\\(?=\d)"#, text, caseInsensitive: false) { return .jpy }
        if test(#"€|\bEUR\b"#, text, caseInsensitive: false) { return .eur }
        if test(#"£|\bGBP\b"#, text, caseInsensitive: false) { return .gbp }
        // No currency sign at all: Japanese text without dollar-like prices is yen.
        if test(#"消費税|[\x{3041}-\x{30FA}]"#, text, caseInsensitive: false), !test(#"\$|\d\.\d{2}(?!\d)"#, text, caseInsensitive: false) { return .jpy }
        return .usd
    }

    /// Spec rule 2: re-run OCR in Japanese when the text has ¥, 円 or kana.
    static func looksJapanese(_ text: String) -> Bool {
        test(#"[¥￥円\x{3040}-\x{30FF}]"#, text, caseInsensitive: false)
    }

    /// Spec rule 2: which OCR result to parse. The Latin pass often misreads the yen sign, so the Japanese
    /// text also wins when it reads like a Japanese receipt by itself.
    static func pickText(latin: String, japanese: String) -> String {
        if japanese.isEmpty || detectCurrency(latin) == .twd { return latin }
        let kana = japanese.unicodeScalars.filter { (0x3041...0x30FA).contains($0.value) }.count
        return looksJapanese(latin) || test(jaReceipt, japanese) || kana >= 5 ? japanese : latin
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
        // Yen receipts mix full-width digits and half-width kana: NFKC makes "￥１，２００" "¥1,200" and "ﾊﾟﾝ" "パン".
        let text = currency == .jpy ? rawText.precomposedStringWithCompatibilityMapping : rawText
        let lines = text.components(separatedBy: .newlines)
            // "NT$250" -> "$250", so the price patterns read Taiwan prices.
            .map { replace(#"\t+"#, in: $0, with: "   ").replacingOccurrences(of: "NT$", with: "$").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            // OCR splits wide digits: "¥ 3, 162" and "¥3.162" are 3,162.
            .map { currency == .jpy ? replace(jaLooseThousands, in: $0, with: "$1,$2") : $0 }

        var merchant = ""
        for line in lines.prefix(6) {
            let candidate = replace(#"[*#=_~-]+"#, in: line).trimmingCharacters(in: .whitespaces)
            if candidate.count >= (test(jaText, candidate) ? 2 : 3), candidate.count <= 40,
               !test(#"^\d+$"#, candidate),
               !test(#"\d{1,2}[/\-]\d{1,2}[/\-]\d{2,4}"#, candidate),
               !test(#"\d{3}[\-.\s]\d{3}[\-.\s]\d{4}"#, candidate),
               !test(#"\b(st|ave|rd|blvd|dr|ln|way|suite|ste|fl|floor|tel|phone|receipt|welcome)\b"#, candidate),
               !test(decimalPriceEnd, candidate), !test(jaHeading, candidate),
               !(jpy && test(jpyPriceEnd, candidate)) {
                merchant = candidate
                break
            }
        }

        var items: [ReceiptItem] = []
        var tax: Decimal = 0, tip: Decimal = 0, total: Decimal = 0, subtotal: Decimal = 0
        let limit: Decimal = jpy ? 500_000 : 10_000

        var totalLabel = ""
        // The last name on a line without a price: the product when the price is on its "単価" (unit price) line.
        // On a tilted photo it can share a row with 数量 (quantity).
        var product: String?
        func productName(_ line: String) -> String? {
            line.components(separatedBy: "   ").map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !test(jaUnitLine, $0) && (test(jaText, $0) || $0.filter(\.isLetter).count >= 3) }
        }
        for line in lines {
            let unitLine = test(jaUnitLine, line)
            if unitLine, !line.contains("¥"), !line.contains("円") { product = productName(line) ?? product; continue }
            guard let match = groups(decimalPriceEnd, line) ?? (jpy ? groups(jpyPriceEnd, line) : nil) else {
                if !unitLine { product = productName(line) ?? product }
                continue
            }
            var label = match[1].trimmingCharacters(in: .whitespaces)
            if unitLine {
                // "単価 170円" alone is a price per unit, not an amount.
                guard label.contains(where: \.isNumber) else { continue }
                label = product ?? label
            }
            let price = priceValue(match[2], jpy: jpy)
            guard price > 0, price <= limit else { continue }

            var quantity = 1
            if let q = groups(#"^(\d{1,2})\s*[xX@]?\s+(.+)$"#, label), !test(#"^\d{3,}$"#, q[2]) {
                quantity = Int(q[1]) ?? 1
                label = q[2].trimmingCharacters(in: .whitespaces)
            }
            label = replace(#"[.\-_]{2,}\s*$"#, in: label).trimmingCharacters(in: .whitespaces)
            label = replace(#"\s*@\s*[$€£¥]?\d+(\.\d{2})?$"#, in: label).trimmingCharacters(in: .whitespaces)
            // One character can be a whole name in Japanese and Chinese (茶, 卵), except column marks.
            guard label.count >= 2 || (test(jaText, label) && !jaMarks.contains(label)) else { continue }

            if test(jaSubtotal, label) { subtotal = price; continue }
            if test(jaNoise, label) || test(jaIncludedTax, label) { continue }
            if test(jaTaxSum, label) { tax = max(tax, price); continue }
            if test(jaTax, label) { tax += price; continue }
            if test(jaTip, label) { tip += price; continue }
            if test(jaTotal, label) { if price >= total { total = price; totalLabel = label }; continue }
            if test(jaIgnore, label) { continue }

            if test(subtotalKeywords, label) { subtotal = price; continue }
            if test(taxKeywords, label) { tax = Money.round(tax + price, to: currency); continue }
            if test(tipKeywords, label) {
                // Suggested-tip helper lines ("18% Tip 4.50").
                if test(suggestedTip, line), !test(chargedTip, line) { continue }
                tip = Money.round(tip + price, to: currency)
                continue
            }
            if test(totalKeywords, label) { if price >= total { total = price; totalLabel = label }; continue }
            if test(ignoreKeywords, label) { continue }
            if test(#"^\d+[\-/\s:]\d+"#, label) || test(#"^[\d\s#*\-]+$"#, label) { continue }

            items.append(ReceiptItem(name: quantity > 1 ? "\(quantity)x \(label)" : label, price: price))
        }

        // Only the total was readable: one item for the whole amount, so the receipt can still be split.
        if items.isEmpty, total > tax + tip { items.append(ReceiptItem(name: merchant.isEmpty ? totalLabel : merchant, price: total - tax - tip)) }
        let itemsSum = items.reduce(Decimal(0)) { $0 + $1.price }
        if tax == 0, total > itemsSum + tip, subtotal > 0, abs(subtotal - itemsSum) < Decimal(string: "0.05")! {
            let inferred = total - subtotal - tip
            if inferred > 0, inferred < subtotal * Decimal(string: "0.25")! { tax = Money.round(inferred, to: currency) }
        }
        // Tax already inside the prices, or printed twice: never add more than the total leaves room for.
        if currency == .jpy, tax > 0, total >= itemsSum + tip, total < itemsSum + tip + tax { tax = total - itemsSum - tip }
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
