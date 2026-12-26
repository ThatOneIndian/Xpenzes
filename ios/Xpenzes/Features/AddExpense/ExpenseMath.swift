import Foundation

/// Split math and validation for add/edit expense (specs/add-expense.md rules 1-5,
/// shared/fixtures/splitMath.json). Everything is integer minor units or Decimal; no floating point.
enum ExpenseMath {
    /// Splits `totalUnits` across ids in proportion to their weights. Floors each share, then hands
    /// leftover units to the largest fractional remainders; ties go to the earlier entry.
    /// Negative weights count as 0. All zeros if the total or the weight sum is not positive.
    static func splitUnitsByWeight(_ totalUnits: Int, _ weights: [(id: String, weight: Decimal)]) -> [String: Int] {
        let clamped = weights.map { (id: $0.id, weight: max(0, $0.weight)) }
        let weightSum = clamped.reduce(Decimal(0)) { $0 + $1.weight }
        guard weightSum > 0, totalUnits > 0 else {
            return Dictionary(clamped.map { ($0.id, 0) }, uniquingKeysWith: { a, _ in a })
        }

        var floored: [(id: String, units: Int, fraction: Decimal)] = clamped.map { entry in
            let exact = Decimal(totalUnits) * entry.weight / weightSum
            let whole = Money.round(exact, scale: 0, mode: .down)
            return (entry.id, NSDecimalNumber(decimal: whole).intValue, exact - whole)
        }

        var leftover = totalUnits - floored.reduce(0) { $0 + $1.units }
        // Stable: equal fractions keep list order, so ties go to the earlier member.
        let order = floored.indices.sorted { a, b in
            floored[a].fraction != floored[b].fraction ? floored[a].fraction > floored[b].fraction : a < b
        }
        var i = 0
        while leftover > 0 {
            floored[order[i % order.count]].units += 1
            leftover -= 1
            i += 1
        }
        return Dictionary(floored.map { ($0.id, $0.units) }, uniquingKeysWith: { a, _ in a })
    }

    static func unitFactor(_ currency: Currency) -> Decimal { currency.decimals == 0 ? 1 : 100 }

    /// Rule 2: total in minor units = round((amount × (1 + tax%/100)) × factor), half away from zero.
    static func totalUnits(amount: Decimal, taxPercent: Decimal?, currency: Currency) -> Int {
        let multiplier = 1 + (taxPercent ?? 0) / 100
        let units = Money.round(amount * multiplier * unitFactor(currency), scale: 0)
        return NSDecimalNumber(decimal: units).intValue
    }

    static func decimal(units: Int, currency: Currency) -> Decimal {
        Decimal(units) / unitFactor(currency)
    }

    /// Rule 3: base share each, the first `remainder` of `involved` (in turn order, rule 18) get one more.
    static func equalShares(totalUnits: Int, involved: [String]) -> [String: Int] {
        guard !involved.isEmpty else { return [:] }
        let base = totalUnits / involved.count
        let remainder = totalUnits % involved.count
        return Dictionary(uniqueKeysWithValues: involved.enumerated().map { ($0.element, base + ($0.offset < remainder ? 1 : 0)) })
    }

    enum SplitMode: String, Codable, Sendable { case equal, percent, shares, custom }

    enum ValidationError: Equatable {
        case missingInfo
        case invalidAmount
        case invalidTax
        case roundsToZero(Currency)
        case noMembers
        case invalidShare
        case negativeShare
        case unbalanced(remaining: Decimal, currency: Currency)
        case invalidPercent
        case unbalancedPercent(remaining: Decimal)
        case invalidShareCount
        case noShares

        var title: String {
            switch self {
            case .missingInfo: String(localized: "Missing Info", bundle: .ui)
            case .invalidAmount, .roundsToZero, .invalidShare: String(localized: "Invalid Amount", bundle: .ui)
            case .invalidTax: String(localized: "Invalid Tax", bundle: .ui)
            case .noMembers: String(localized: "No Members Selected", bundle: .ui)
            case .negativeShare, .unbalanced, .unbalancedPercent: String(localized: "Unbalanced Split", bundle: .ui)
            case .invalidPercent: String(localized: "Invalid Percentage", bundle: .ui)
            case .invalidShareCount, .noShares: String(localized: "Invalid Shares", bundle: .ui)
            }
        }

        var message: String {
            switch self {
            case .missingInfo: String(localized: "Please enter a description and an amount.", bundle: .ui)
            case .invalidAmount: String(localized: "Please enter a valid positive number for the expense amount.", bundle: .ui)
            case .invalidTax: String(localized: "Tax must be a number from 0 to 100.", bundle: .ui)
            case .roundsToZero(let currency): String(localized: "That amount rounds to \(Money.format(0, currency)). Enter a larger amount.", bundle: .ui)
            case .invalidShare: String(localized: "Custom amounts must be valid numbers.", bundle: .ui)
            case .negativeShare: String(localized: "Custom amounts can't be negative.", bundle: .ui)
            case .noMembers: String(localized: "At least one group member must be included to split the bill.", bundle: .ui)
            case .unbalanced(let remaining, let currency):
                String(localized: "The custom amounts don't add up to the total. Remaining: \(Money.format(remaining, currency))", bundle: .ui)
            case .invalidPercent: String(localized: "Percentages must be numbers from 0 to 100.", bundle: .ui)
            case .unbalancedPercent(let remaining):
                String(localized: "The percentages don't add up to 100%. Remaining: \(ExpenseMath.percentText(remaining))%", bundle: .ui)
            case .invalidShareCount: String(localized: "Shares must be numbers from 0 to 1000.", bundle: .ui)
            case .noShares: String(localized: "At least one person needs a share above 0.", bundle: .ui)
            }
        }
    }

    /// The value of the amount field (rule 13) or a custom share (rule 16): a plain number
    /// as typed, or an expression's result rounded to the currency's minor unit (what the field
    /// shows once it loses focus).
    static func amount(_ text: String, currency: Currency) -> Decimal? {
        guard AmountExpression.hasOperator(text) else { return Money.parseInput(text) }
        return AmountExpression.evaluate(text).map { Money.round($0, to: currency) }
    }

    /// Rule 13: what an expression becomes when the field loses focus. nil = leave the text as is
    /// (plain numbers, and expressions that aren't valid yet, so the user can fix them).
    static func evaluatedText(_ text: String, currency: Currency) -> String? {
        guard AmountExpression.hasOperator(text), let value = amount(text, currency: currency), value > 0 else { return nil }
        return self.text(value, currency)
    }

    /// Rule 16.3: like `evaluatedText` for a custom share, where a result of 0 is fine.
    static func evaluatedShareText(_ text: String, currency: Currency) -> String? {
        guard AmountExpression.hasOperator(text), let value = amount(text, currency: currency), value >= 0 else { return nil }
        return self.text(value, currency)
    }

    /// What's left to allocate in custom mode: subtotal minus entered amounts (blank = 0).
    static func remaining(amountText: String, customAmounts: [String: String], involved: [String], currency: Currency) -> Decimal {
        let total = amount(amountText, currency: currency) ?? 0
        let allocated = involved.reduce(Decimal(0)) { $0 + (amount(customAmounts[$1] ?? "", currency: currency) ?? 0) }
        return total - allocated
    }

    /// Rule 14, "Split remaining" in custom mode: what's left of the subtotal (whole minor units) goes
    /// evenly to the involved members with a blank amount, or, when nobody is blank, on top of
    /// everyone involved. Odd units go to the first of `involved` (rule 3). Returns the custom texts it
    /// sets, or nil when the button isn't offered (amount not valid, an invalid or negative custom
    /// amount, nobody involved, or less than one minor unit left).
    static func splitRemaining(amountText: String, customAmounts: [String: String], involved: [String],
                               currency: Currency) -> [String: String]? {
        guard !involved.isEmpty, let amount = amount(amountText, currency: currency), amount > 0 else { return nil }
        var entered: [String: Decimal] = [:]
        for id in involved {
            let raw = (customAmounts[id] ?? "").trimmingCharacters(in: .whitespaces)
            if raw.isEmpty { continue }
            guard let value = self.amount(raw, currency: currency), value >= 0 else { return nil }
            entered[id] = value
        }
        let left = amount - entered.values.reduce(0, +)
        let units = NSDecimalNumber(decimal: Money.round(left * unitFactor(currency), scale: 0, mode: .down)).intValue
        guard units >= 1 else { return nil }
        let blanks = involved.filter { entered[$0] == nil }
        let targets = blanks.isEmpty ? involved : blanks
        let shares = equalShares(totalUnits: units, involved: targets)
        return Dictionary(uniqueKeysWithValues: targets.map { id in
            let value = (entered[id] ?? 0) + decimal(units: shares[id] ?? 0, currency: currency)
            // Keep any extra decimals the user typed rather than rounding their amount away.
            let fits = Money.round(value, scale: currency.decimals) == value
            return (id, fits ? text(value, currency) : "\(value)")
        })
    }

    // MARK: Rule 15, split by percentage

    /// A typed percentage: blank = nil (counts as 0); a number from 0 to 100; anything else invalid.
    private static func percents(_ texts: [String: String], involved: [String]) -> [String: Decimal]? {
        var entered: [String: Decimal] = [:]
        for id in involved {
            let raw = (texts[id] ?? "").trimmingCharacters(in: .whitespaces)
            if raw.isEmpty { continue }
            guard let value = Money.parseInput(raw), value >= 0, value <= 100 else { return nil }
            entered[id] = value
        }
        return entered
    }

    /// 100 minus the typed percentages (blank or invalid = 0).
    static func remainingPercent(_ texts: [String: String], involved: [String]) -> Decimal {
        100 - involved.reduce(Decimal(0)) { $0 + (Money.parseInput(texts[$1]) ?? 0) }
    }

    /// Rule 15.1: the share shown beside each percentage. Until they add up to 100% that's simply
    /// total × % (splitting by weight would stretch them to the whole total); at 100% it's exactly
    /// what will be saved.
    static func percentPreview(_ texts: [String: String], involved: [String], totalUnits: Int,
                               currency: Currency) -> [String: Decimal]? {
        guard abs(remainingPercent(texts, involved: involved)) > Decimal(string: "0.01")! else { return nil }
        let total = decimal(units: totalUnits, currency: currency)
        return Dictionary(uniqueKeysWithValues: involved.map { id in
            (id, Money.round(total * (Money.parseInput(texts[id]) ?? 0) / 100, to: currency))
        })
    }

    /// "33.33", "50", "-10": as few decimals as needed.
    static func percentText(_ value: Decimal) -> String { "\(value)" }

    /// Rule 15.4: like `splitRemaining`, in hundredths of a percent out of 100%.
    static func percentSplitRemaining(_ texts: [String: String], involved: [String]) -> [String: String]? {
        guard !involved.isEmpty, let entered = percents(texts, involved: involved) else { return nil }
        let left = 100 - entered.values.reduce(0, +)
        let units = NSDecimalNumber(decimal: Money.round(left * 100, scale: 0, mode: .down)).intValue
        guard units >= 1 else { return nil }
        let blanks = involved.filter { entered[$0] == nil }
        let targets = blanks.isEmpty ? involved : blanks
        let shares = equalShares(totalUnits: units, involved: targets)
        return Dictionary(uniqueKeysWithValues: targets.map { id in
            (id, percentText((entered[id] ?? 0) + Decimal(shares[id] ?? 0) / 100))
        })
    }

    // MARK: Rule 17, split by shares

    /// One member's number of shares: blank = 1 (what the field's placeholder shows); a number from
    /// 0 to 1000; anything else is invalid (nil).
    static func shareCount(_ text: String?) -> Decimal? {
        guard let raw = text?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return 1 }
        guard let value = Money.parseInput(raw), value >= 0, value <= 1000 else { return nil }
        return value
    }

    /// The involved members' shares added up (an invalid one counts as 0 until it's fixed).
    static func totalShares(_ texts: [String: String], involved: [String]) -> Decimal {
        involved.reduce(Decimal(0)) { $0 + (shareCount(texts[$1]) ?? 0) }
    }

    /// Tax % for the total: blank is 0; a number from 0 to 100 is used; anything else is invalid (nil).
    static func taxPercent(_ taxText: String?) -> Decimal?? {
        guard let taxText, !taxText.trimmingCharacters(in: .whitespaces).isEmpty else { return .some(nil) }
        guard let tax = Money.parseInput(taxText), tax >= 0, tax <= 100 else { return nil }
        return .some(tax)
    }

    /// Rule 1, in order, each with its own message. `taxText` is nil when tax is off.
    static func validate(description: String, amountText: String, involved: [String], mode: SplitMode,
                         customAmounts: [String: String], currency: Currency, taxText: String? = nil,
                         percents percentTexts: [String: String] = [:],
                         shareCounts: [String: String] = [:]) -> ValidationError? {
        if description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || amountText.trimmingCharacters(in: .whitespaces).isEmpty { return .missingInfo }
        guard let amount = amount(amountText, currency: currency), amount > 0 else { return .invalidAmount }
        guard let tax = taxPercent(taxText) else { return .invalidTax }
        if totalUnits(amount: amount, taxPercent: tax, currency: currency) < 1 { return .roundsToZero(currency) }
        if involved.isEmpty { return .noMembers }
        if mode == .custom {
            var entered: [Decimal] = []
            for id in involved {
                let raw = (customAmounts[id] ?? "").trimmingCharacters(in: .whitespaces)
                if raw.isEmpty { continue }
                guard let value = self.amount(raw, currency: currency) else { return .invalidShare }
                entered.append(value)
            }
            if entered.contains(where: { $0 < 0 }) { return .negativeShare }
            let left = remaining(amountText: amountText, customAmounts: customAmounts, involved: involved, currency: currency)
            // Nothing entered can't be split, even when the total is within the 0.01 tolerance.
            if abs(left) > Decimal(string: "0.01")! || !entered.contains(where: { $0 > 0 }) {
                return .unbalanced(remaining: left, currency: currency)
            }
        }
        if mode == .percent {
            guard let entered = percents(percentTexts, involved: involved) else { return .invalidPercent }
            let left = 100 - entered.values.reduce(0, +)
            if abs(left) > Decimal(string: "0.01")! || !entered.values.contains(where: { $0 > 0 }) {
                return .unbalancedPercent(remaining: left)
            }
        }
        if mode == .shares {
            if involved.contains(where: { shareCount(shareCounts[$0]) == nil }) { return .invalidShareCount }
            if totalShares(shareCounts, involved: involved) <= 0 { return .noShares }
        }
        return nil
    }

    /// Rule 5: a split row for every group member (in member order); not involved = 0. Extra units go
    /// by `turnOrder` (rule 18; member order without it); `savedEqual` is kept while it still fits.
    static func splitsForSave(memberIDs: [String], involved: Set<String>, mode: SplitMode,
                              customAmounts: [String: String], totalUnits: Int, currency: Currency,
                              percents: [String: String] = [:],
                              shareCounts: [String: String] = [:], turnOrder: [String]? = nil,
                              savedEqual: SavedEqualShares? = nil) -> [(id: String, amount: Decimal)] {
        let involvedInOrder = (turnOrder ?? memberIDs).filter(involved.contains)
        let units: [String: Int] = switch mode {
        case .equal:
            if let savedEqual, savedEqual.matches(involved: Set(involvedInOrder), totalUnits: totalUnits, currency: currency) {
                savedEqual.units
            } else {
                equalShares(totalUnits: totalUnits, involved: involvedInOrder)
            }
        case .custom: splitUnitsByWeight(totalUnits, involvedInOrder.map { ($0, amount(customAmounts[$0] ?? "", currency: currency) ?? 0) })
        // Rule 15.3: the percentages are weights, so shares always sum to the total (tax included).
        case .percent: splitUnitsByWeight(totalUnits, involvedInOrder.map { ($0, Money.parseInput(percents[$0]) ?? 0) })
        // Rule 17.3: so are the numbers of shares.
        case .shares: splitUnitsByWeight(totalUnits, involvedInOrder.map { ($0, shareCount(shareCounts[$0]) ?? 0) })
        }
        return memberIDs.map { ($0, decimal(units: units[$0] ?? 0, currency: currency)) }
    }

    /// Edit mode: shares within one minor unit of each other were an equal split.
    static func looksEqual(_ shareUnits: [Int]) -> Bool {
        guard let lo = shareUnits.min(), let hi = shareUnits.max() else { return false }
        return hi - lo <= 1
    }

    /// specs/pending-expenses.md rule 5.3 (shared/fixtures/pendingExpense.json): the shares when a
    /// pending expense is finalized at `finalTotalUnits`. Shares above 0 that are within one unit of
    /// each other were an equal split, so it is split equally again (unchanged when the total is);
    /// otherwise the old shares are the weights. Members at 0 stay at 0. Extra units go by
    /// `turnOrder` (add-expense.md rule 18; the order of `oldShares` without it).
    static func finalizeShares(_ oldShares: [(id: String, units: Int)], finalTotalUnits: Int,
                               turnOrder: [String]? = nil) -> [String: Int] {
        let old = Dictionary(oldShares.map { ($0.id, $0.units) }, uniquingKeysWith: { a, _ in a })
        let involved = (turnOrder ?? oldShares.map(\.id)).compactMap { id in
            old[id].flatMap { $0 > 0 ? (id: id, units: $0) : nil }
        }
        if involved.reduce(0, { $0 + $1.units }) == finalTotalUnits { return old }
        var result = old.mapValues { _ in 0 }
        if looksEqual(involved.map(\.units)) {
            result.merge(equalShares(totalUnits: finalTotalUnits, involved: involved.map(\.id))) { _, new in new }
        } else {
            result.merge(splitUnitsByWeight(finalTotalUnits, involved.map { ($0.id, Decimal($0.units)) })) { _, new in new }
        }
        return result
    }

    /// Fixed-decimal text for a field ("10.00", "1000").
    static func text(_ value: Decimal, _ currency: Currency) -> String {
        Money.format(value, currency).replacingOccurrences(of: currency.symbol, with: "")
    }
}

extension Money {
    static func round(_ value: Decimal, scale: Int, mode: NSDecimalNumber.RoundingMode) -> Decimal {
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, scale, mode)
        return result
    }
}
