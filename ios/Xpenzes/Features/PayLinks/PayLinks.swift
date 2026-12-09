import Foundation

/// specs/pay-links.md. Pure logic: handle rules, display text, links. Money is `Decimal` only.
enum PayKind: String, CaseIterable, Identifiable, Sendable, Codable {
    case venmo, cashapp, paypal

    var id: String { rawValue }

    /// Brand names are not translated.
    var brand: String {
        switch self {
        case .venmo: "Venmo"
        case .cashapp: "Cash App"
        case .paypal: "PayPal"
        }
    }
}

enum PayHandleError: String, Error, Equatable, Sendable {
    case empty, invalid_characters, too_long, too_short, needs_letter
}

enum PayLinkContext: String, Sendable { case settle, card }

enum PayAmountNote: String, Equatable, Sendable {
    case usd_only, not_supported
}

struct PayLink: Equatable, Sendable {
    let url: String
    let amountPrefilled: Bool
    let amountNote: PayAmountNote?
}

enum PayLinks {
    // MARK: Handles (rule 3)

    /// ASCII whitespace only (U+0009-U+000D, U+0020), not the Unicode set.
    private static func isAsciiSpace(_ s: Unicode.Scalar) -> Bool { (0x09...0x0D).contains(s.value) || s.value == 0x20 }

    private static func isAsciiAlnum(_ s: Unicode.Scalar) -> Bool {
        (0x30...0x39).contains(s.value) || (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
    }

    private static func isAsciiLetter(_ s: Unicode.Scalar) -> Bool {
        (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
    }

    private static func trimAscii(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var out = scalars[...]
        while let f = out.first, isAsciiSpace(f) { out = out.dropFirst() }
        while let l = out.last, isAsciiSpace(l) { out = out.dropLast() }
        return Array(out)
    }

    static func minLength(_ kind: PayKind) -> Int { kind == .venmo ? 5 : 1 }
    static func maxLength(_ kind: PayKind) -> Int { kind == .venmo ? 30 : 20 }

    /// Trim, strip ONE leading `@` (Venmo) / `$` (Cash App), then check: empty, invalid_characters,
    /// too_long, too_short, needs_letter. The result is the value to store (typed case kept).
    static func normalizeHandle(_ kind: PayKind, _ input: String) -> Result<String, PayHandleError> {
        var s = trimAscii(Array(input.unicodeScalars))
        if let f = s.first, (kind == .venmo && f == "@") || (kind == .cashapp && f == "$") { s.removeFirst() }
        if s.isEmpty { return .failure(.empty) }
        let allowed: (Unicode.Scalar) -> Bool = { kind == .venmo ? (isAsciiAlnum($0) || $0 == "_" || $0 == "-") : isAsciiAlnum($0) }
        if !s.allSatisfy(allowed) { return .failure(.invalid_characters) }
        if s.count > maxLength(kind) { return .failure(.too_long) }
        if s.count < minLength(kind) { return .failure(.too_short) }
        if kind == .cashapp, !s.contains(where: isAsciiLetter) { return .failure(.needs_letter) }
        var text = String.UnicodeScalarView(); text.append(contentsOf: s)
        return .success(String(text))
    }

    static func errorMessage(_ error: PayHandleError, kind: PayKind) -> String {
        switch error {
        case .empty: String(localized: "Enter a username.", bundle: .ui)
        case .invalid_characters:
            kind == .venmo ? String(localized: "Use only letters, numbers, - and _.", bundle: .ui)
                           : String(localized: "Use only letters and numbers.", bundle: .ui)
        case .too_short: String(localized: "Must be at least \(minLength(kind)) characters.", bundle: .ui)
        case .too_long: String(localized: "Can be at most \(maxLength(kind)) characters.", bundle: .ui)
        case .needs_letter: String(localized: "Must include at least one letter.", bundle: .ui)
        }
    }

    /// Rule 4: also what the copy buttons copy.
    static func displayHandle(_ kind: PayKind, _ handle: String) -> String {
        switch kind {
        case .venmo: "@\(handle)"
        case .cashapp: "$\(handle)"
        case .paypal: "paypal.me/\(handle)"
        }
    }

    // MARK: Amount (rule 11)

    /// The currency's decimals, `.` separator, no grouping, no symbol, half-up.
    static func formatAmount(_ amount: Decimal, _ currency: Currency) -> String {
        Money.round(amount, to: currency).formatted(
            .number.precision(.fractionLength(currency.decimals)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    // MARK: Note (rule 14) and encoding (rule 15)

    static func noteText(_ groupName: String) -> String {
        var words: [[Unicode.Scalar]] = []
        var current: [Unicode.Scalar] = []
        for s in groupName.unicodeScalars {
            if isAsciiSpace(s) {
                if !current.isEmpty { words.append(current); current = [] }
            } else { current.append(s) }
        }
        if !current.isEmpty { words.append(current) }
        var text = String.UnicodeScalarView()
        if words.isEmpty {
            text.append(contentsOf: "Xpenzes".unicodeScalars)
        } else {
            text.append(contentsOf: "Xpenzes: ".unicodeScalars)
            for (i, w) in words.enumerated() {
                if i > 0 { text.append(" ") }
                text.append(contentsOf: w)
            }
        }
        return String(String.UnicodeScalarView(text.prefix(100)))
    }

    /// RFC 3986 unreserved characters kept, every other UTF-8 byte as %XX (uppercase hex).
    static func percentEncode(_ text: String) -> String {
        let hex = Array("0123456789ABCDEF")
        var out = ""
        for b in text.utf8 {
            let unreserved = (0x30...0x39).contains(b) || (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b)
                || b == 0x2D || b == 0x2E || b == 0x5F || b == 0x7E
            if unreserved { out.unicodeScalars.append(Unicode.Scalar(b)) }
            else { out.append("%"); out.append(hex[Int(b >> 4)]); out.append(hex[Int(b & 0x0F)]) }
        }
        return out
    }

    // MARK: Links (rule 12)

    static func buildPayLink(kind: PayKind, handle: String, amount: Decimal, currency: Currency,
                             groupName: String, context: PayLinkContext) -> PayLink {
        let a = formatAmount(amount, currency)
        switch (kind, context) {
        case (.venmo, .card):
            return PayLink(url: "https://venmo.com/" + handle, amountPrefilled: false, amountNote: nil)
        case (.cashapp, .card):
            return PayLink(url: "https://cash.app/$" + handle, amountPrefilled: false, amountNote: nil)
        case (.paypal, .card):
            return PayLink(url: "https://paypal.me/" + handle, amountPrefilled: false, amountNote: nil)
        case (.venmo, .settle):
            let note = percentEncode(noteText(groupName))
            if currency == .usd {
                return PayLink(url: "https://venmo.com/" + handle + "?txn=pay&amount=" + a + "&note=" + note,
                               amountPrefilled: true, amountNote: nil)
            }
            return PayLink(url: "https://venmo.com/" + handle + "?txn=pay&note=" + note, amountPrefilled: false, amountNote: .usd_only)
        case (.cashapp, .settle):
            return PayLink(url: "https://cash.app/$" + handle, amountPrefilled: false, amountNote: .not_supported)
        case (.paypal, .settle):
            return PayLink(url: "https://paypal.me/" + handle + "/" + a + currency.code, amountPrefilled: true, amountNote: nil)
        }
    }

    /// Rule 13: the line under a button that cannot carry the amount; `amount` is formatted like the rest of the app.
    static func amountNoteText(_ note: PayAmountNote, amount: Decimal, currency: Currency) -> String {
        let shown = Money.format(amount, currency)
        switch note {
        case .usd_only: return String(localized: "Venmo only takes USD: enter \(shown) yourself", bundle: .ui)
        case .not_supported: return String(localized: "Cash App can't take an amount from a link: enter \(shown) yourself", bundle: .ui)
        }
    }

    // MARK: Settle amount (rule 10)

    /// The value in the amount field when it is a valid positive amount no larger than the debt
    /// (`SettleLogic.validate`); otherwise the full debt.
    static func settleAmount(fieldText: String, debt: Decimal, currency: Currency) -> Decimal {
        if case .success(let value) = SettleLogic.validate(fieldText, debt: debt, currency: currency), value <= debt { return value }
        return debt
    }
}
