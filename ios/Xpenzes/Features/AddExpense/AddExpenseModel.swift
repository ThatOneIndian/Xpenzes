import Foundation
import Observation
import Supabase

enum ExpenseFrequency: String, Codable, CaseIterable, Sendable {
    case none, weekly, monthly
    var label: String {
        switch self {
        case .none: String(localized: "Doesn't repeat", bundle: .ui)
        case .weekly: String(localized: "Weekly", bundle: .ui)
        case .monthly: String(localized: "Monthly", bundle: .ui)
        }
    }
}

/// The half-entered form, saved per group on the device (rule 10). Legacy key `@expense_draft_<groupId>`.
struct ExpenseDraft: Codable, Equatable {
    var description = ""
    var amount = ""
    var currency = "USD"
    var paidBy: String?
    var splitMode: ExpenseMath.SplitMode = .equal
    var customSplits: [String: String] = [:]
    /// Rule 15. Optional so drafts saved before % existed still decode.
    var percentSplits: [String: String]?
    /// Rule 17. Optional for the same reason.
    var shareSplits: [String: String]?
    var involvedMembers: [String] = []
    var category = "general"
    var isCategoryPicked = false
    var frequency: ExpenseFrequency = .none
    /// pending-expenses.md rule 1.6. Optional so older drafts still decode.
    var isPending: Bool?
    /// multiple-payers.md rule 1.5. Optional so older drafts still decode.
    var severalPayers: Bool?
    var payerAmounts: [String: String]?
    /// expense-notes.md rule 5. Optional so older drafts still decode.
    var note: String?

    static func key(_ groupID: UUID) -> String { "@expense_draft_\(groupID.uuidString.lowercased())" }

    static func load(_ groupID: UUID, defaults: UserDefaults = .standard) -> ExpenseDraft? {
        defaults.data(forKey: key(groupID)).flatMap { try? JSONDecoder().decode(ExpenseDraft.self, from: $0) }
    }

    func save(_ groupID: UUID, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key(groupID)) }
    }

    static func clear(_ groupID: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(groupID))
    }
}

enum AddExpenseAPI {
    struct Member: Identifiable, Equatable, Sendable {
        let id: UUID
        let fullName: String
        var displayName: String { MemberName.full(fullName) }
        var isDeletedUser: Bool { fullName == "Deleted user" }
    }

    struct Existing: Sendable {
        let description: String
        let amount: Decimal
        let currency: Currency
        let rate: Decimal?
        let paidBy: UUID?
        let category: String?
        let receiptPath: String?
        let shares: [(userID: UUID, amount: Decimal)]
        var isPending = false
        /// Two or more payers; empty when `paidBy` paid it all.
        var payers: [ExpensePayer] = []
        var note: String? = nil
    }

    static func members(groupID: UUID) async throws -> [Member] {
        struct Row: Decodable {
            struct Profile: Decodable { let full_name: String? }
            let user_id: UUID
            let profiles: Profile?
        }
        let rows: [Row] = try await Backend.client.from("group_members")
            .select("user_id, profiles(full_name)").eq("group_id", value: groupID).eq("status", value: "accepted")
            .order("id", ascending: true) // the group's member order
            .execute().value
        return rows.map { Member(id: $0.user_id, fullName: $0.profiles?.full_name?.nilIfBlank ?? String(localized: "Unknown User", bundle: .ui)) }
    }

    /// Rule 11: nil when the expense can't be loaded.
    static func expense(id: Int) async throws -> Existing? {
        struct Row: Decodable {
            let description: String?
            let amount: String?
            let currency: String?
            let exchange_rate_to_usd: String?
            let paid_by: UUID?
            let category: String?
            let receipt_path: String?
            let is_pending: Bool?
            let payers: [PayerRow]?
            let note: String?
        }
        struct Share: Decodable { let user_id: UUID; let amount_owed: String? }
        async let rows: [Row] = Backend.client.from("expenses")
            .select("description, amount::text, currency, exchange_rate_to_usd::text, paid_by, category, receipt_path, is_pending, payers, note")
            .eq("id", value: id).limit(1).execute().value
        async let shares: [Share] = Backend.client.from("expense_splits")
            .select("user_id, amount_owed::text").eq("expenses_id", value: id).execute().value
        guard let row = try await rows.first, let amount = Money.parse(row.amount) else { return nil }
        return Existing(
            description: row.description ?? "", amount: amount, currency: Currency(code: row.currency),
            rate: Money.parse(row.exchange_rate_to_usd), paidBy: row.paid_by, category: row.category,
            receiptPath: row.receipt_path,
            shares: try await shares.compactMap { s in Money.parse(s.amount_owed).map { (s.user_id, $0) } },
            isPending: row.is_pending ?? false, payers: PayerRow.parse(row.payers), note: row.note)
    }

    /// Money goes over the wire as text; Postgres parses it into numeric exactly.
    struct ExpensePayload: Encodable {
        let group_id: UUID
        let paid_by: UUID
        let description: String
        let amount: String
        let currency: String
        let exchange_rate_to_usd: String
        let category: String
        let receipt_path: String?
        /// pending-expenses.md rule 1: sent on create only (nil is left out of the JSON); the
        /// server ignores it on update.
        var is_pending: Bool? = nil
        /// nil: one payer. Always encoded, because a missing key would mean an older app
        /// (multiple-payers.md rule 12).
        var payers: [PayerRow]? = nil
        /// expense-notes.md rule 3: the expense form always sends it, "" clears it. nil (settlements)
        /// leaves the key out, and the server then keeps the saved note.
        var note: String? = nil

        enum CodingKeys: String, CodingKey {
            case group_id, paid_by, description, amount, currency, exchange_rate_to_usd, category, receipt_path, is_pending, payers, note
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(group_id, forKey: .group_id)
            try c.encode(paid_by, forKey: .paid_by)
            try c.encode(description, forKey: .description)
            try c.encode(amount, forKey: .amount)
            try c.encode(currency, forKey: .currency)
            try c.encode(exchange_rate_to_usd, forKey: .exchange_rate_to_usd)
            try c.encode(category, forKey: .category)
            try c.encodeIfPresent(receipt_path, forKey: .receipt_path)
            try c.encodeIfPresent(is_pending, forKey: .is_pending)
            try c.encode(payers, forKey: .payers)
            try c.encodeIfPresent(note, forKey: .note)
        }
    }

    struct SplitPayload: Encodable {
        let user_id: UUID
        let amount_owed: String
    }

    /// Rule 8: all-or-nothing on the server.
    /// Returns the new expense id (the RPC returns the created row), or nil if that can't be read:
    /// the expense is saved either way.
    @discardableResult
    static func create(_ expense: ExpensePayload, splits: [SplitPayload], frequency: ExpenseFrequency) async throws -> Int? {
        struct Params: Encodable { let p_expense: ExpensePayload; let p_splits: [SplitPayload]; let p_frequency: String? }
        let response = try await Backend.client.rpc("create_expense_with_splits", params: Params(
            p_expense: expense, p_splits: splits, p_frequency: frequency == .none ? nil : frequency.rawValue)).execute()
        return createdID(from: response.data)
    }

    /// `{"id": 123, ...}` -> 123.
    static func createdID(from data: Data) -> Int? {
        struct Created: Decodable { let id: Int }
        return (try? JSONDecoder().decode(Created.self, from: data))?.id
    }

    static func update(id: Int, _ expense: ExpensePayload, splits: [SplitPayload]) async throws {
        struct Params: Encodable { let p_expense_id: Int; let p_expense: ExpensePayload; let p_splits: [SplitPayload] }
        try await Backend.client.rpc("update_expense_with_splits", params: Params(
            p_expense_id: id, p_expense: expense, p_splits: splits)).execute()
    }
}

/// specs/expense-notes.md rule 2: same trim set and code-point length as comments; the server repeats both.
enum ExpenseNote {
    static let maxLength = 1000
    static var tooLongMessage: String { String(localized: "Notes can be at most 1000 characters.", bundle: .ui) }
    static func trimmed(_ text: String) -> String { CommentsLogic.trimmed(text) }
    static func isTooLong(_ text: String) -> Bool { CommentsLogic.length(text) > maxLength }
}

@Observable @MainActor
final class AddExpenseModel {
    let groupID: UUID
    let expenseID: Int?
    /// "Add again" (specs/duplicate-expense.md): the expense a new one is filled in from.
    let copyFrom: Int?
    var isEditing: Bool { expenseID != nil }

    /// Set by `load`; tests set it directly.
    var members: [AddExpenseAPI.Member] = []
    /// Rule 18: who takes the extra units next, and the edited expense's own equal shares.
    var extraUnits = ExtraUnits()
    private var savedEqual: SavedEqualShares?
    private(set) var isLoading = true
    private(set) var isSaving = false
    private(set) var notFound = false
    private(set) var saved = false
    /// Saved, but an alert must be dismissed before leaving.
    var savedWithNotice = false
    /// Shown as an alert: (title, message).
    var alert: (title: String, message: String)?

    var description = "" { didSet { autoPickCategory(); saveDraft() } }
    var amountText = "" { didSet { saveDraft() } }
    var currency: Currency = .usd {
        didSet {
            // A charged amount typed for another currency means nothing for this one.
            if currency != oldValue { chargedEdited = false; chargedText = "" }
            saveDraft()
        }
    }
    /// "Charged to card" as typed (rule 6). Only used once `chargedEdited`.
    private(set) var chargedText = ""
    private(set) var chargedEdited = false
    var paidBy: UUID? { didSet { saveDraft() } }
    /// multiple-payers.md: "Several people" is chosen, with what each member paid as typed. Such an
    /// expense can't repeat (rule 6.2).
    private(set) var severalPayers = false { didSet { saveDraft() } }
    var payerAmounts: [UUID: String] = [:] { didSet { saveDraft() } }
    var category = "general" { didSet { saveDraft() } }
    private(set) var isCategoryPicked = false
    var involved: Set<UUID> = [] { didSet { saveDraft() } }
    var mode: ExpenseMath.SplitMode = .equal { didSet { saveDraft() } }
    var customAmounts: [UUID: String] = [:] { didSet { saveDraft() } }
    var percentTexts: [UUID: String] = [:] { didSet { saveDraft() } }
    /// Rule 17: numbers of shares as typed (blank = 1).
    var shareTexts: [UUID: String] = [:] { didSet { saveDraft() } }
    var taxEnabled = false
    var taxText = ""
    var frequency: ExpenseFrequency = .none { didSet { saveDraft() } }
    /// pending-expenses.md rule 1: "Final amount not known yet". Can't repeat; can't be turned off
    /// while editing (finalizing is its own step).
    var isPending = false {
        didSet {
            if isPending {
                frequency = .none
                severalPayers = false // multiple-payers.md rule 6.1
            }
            saveDraft()
        }
    }

    /// expense-notes.md: optional free text.
    var note = "" { didSet { saveDraft() } }
    var isNoteTooLong: Bool { ExpenseNote.isTooLong(note) }

    /// A scanned receipt photo to upload with the expense (rule 9).
    var receiptJPEG: Data?

    /// Spec receipt-scan rule 8: fill the form from a scan.
    func apply(_ scan: ReceiptScanResult) {
        if !scan.merchant.trimmingCharacters(in: .whitespaces).isEmpty {
            description = scan.merchant
            if !isCategoryPicked, let guessed = ExpenseCategory.guess(scan.merchant) { category = guessed }
        }
        currency = scan.currency
        amountText = ExpenseMath.text(scan.total, scan.currency)
        setCharged("") // typed for the old amount
        taxEnabled = false
        mode = .custom
        let shares = scan.shares.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } }
        involved = Set(shares.map(\.0))
        customAmounts = Dictionary(uniqueKeysWithValues: shares.map { ($0.0, ExpenseMath.text($0.1, scan.currency)) })
        if scan.photoJPEG != nil { receiptJPEG = scan.photoJPEG }
    }

    /// Edit mode keeps the expense's saved rate unless the currency changes.
    private var savedRate: (currency: Currency, rate: Decimal)?
    private var existingReceiptPath: String?
    private var draftReady = false

    init(groupID: UUID, expenseID: Int?, copyFrom: Int? = nil) {
        self.groupID = groupID
        self.expenseID = expenseID
        self.copyFrom = copyFrom
    }

    func pickCategory(_ id: String) {
        category = id
        isCategoryPicked = true
    }

    /// Rule 7: guess from the description until the user picks one.
    private func autoPickCategory() {
        guard !isCategoryPicked, !isEditing, let guessed = ExpenseCategory.guess(description) else { return }
        if guessed != category { category = guessed }
    }

    func toggle(_ member: UUID) {
        if involved.contains(member) { involved.remove(member) } else { involved.insert(member) }
    }

    // MARK: Several payers (specs/multiple-payers.md)

    var canHaveSeveralPayers: Bool { members.count > 1 && !isPending }

    func pickPayer(_ id: UUID) {
        paidBy = id
        severalPayers = false
    }

    func pickSeveralPayers() {
        guard canHaveSeveralPayers else { return }
        severalPayers = true
        frequency = .none
    }

    private var payersByString: [String: String] {
        Dictionary(uniqueKeysWithValues: payerAmounts.map { ($0.key.uuidString, $0.value) })
    }

    var payersRemaining: Decimal {
        Payers.remaining(payersByString, members: memberOrder, total: total, currency: currency)
    }

    var memberOrder: [String] { members.map { $0.id.uuidString } }
    var involvedInOrder: [String] { members.filter { involved.contains($0.id) }.map { $0.id.uuidString } }
    var turnOrder: [String] { extraUnits.turnOrder(memberOrder, currency: currency) }
    private var involvedInTurn: [String] {
        let ids = Set(involvedInOrder)
        return turnOrder.filter(ids.contains)
    }
    private var customByString: [String: String] {
        Dictionary(uniqueKeysWithValues: customAmounts.map { ($0.key.uuidString, $0.value) })
    }
    private var percentByString: [String: String] {
        Dictionary(uniqueKeysWithValues: percentTexts.map { ($0.key.uuidString, $0.value) })
    }

    private var sharesByString: [String: String] {
        Dictionary(uniqueKeysWithValues: shareTexts.map { ($0.key.uuidString, $0.value) })
    }

    var totalShares: Decimal { ExpenseMath.totalShares(sharesByString, involved: involvedInOrder) }
    var remainingPercent: Decimal { ExpenseMath.remainingPercent(percentByString, involved: involvedInOrder) }

    /// Invalid tax counts as none in the preview; saving reports it.
    var taxPercent: Decimal? { taxEnabled ? (ExpenseMath.taxPercent(taxText) ?? nil) : nil }

    var totalUnits: Int {
        ExpenseMath.totalUnits(amount: ExpenseMath.amount(amountText, currency: currency) ?? 0, taxPercent: taxPercent, currency: currency)
    }

    var total: Decimal { ExpenseMath.decimal(units: totalUnits, currency: currency) }

    /// Rule 14: the custom amounts "Split remaining" would set, or nil when it isn't offered.
    var splitRemainingResult: [UUID: String]? {
        let result: [String: String]? = switch mode {
        case .equal, .shares: nil
        case .custom: ExpenseMath.splitRemaining(amountText: amountText, customAmounts: customByString,
                                                 involved: involvedInTurn, currency: currency)
        case .percent: ExpenseMath.percentSplitRemaining(percentByString, involved: involvedInTurn)
        }
        guard let result else { return nil }
        return Dictionary(uniqueKeysWithValues: result.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    func splitRemaining() {
        guard let result = splitRemainingResult else { return }
        if mode == .percent { percentTexts.merge(result) { _, new in new } } else { customAmounts.merge(result) { _, new in new } }
    }

    var remaining: Decimal {
        ExpenseMath.remaining(amountText: amountText, customAmounts: customByString, involved: involvedInOrder, currency: currency)
    }

    /// Preview of each involved member's share, as it will be saved.
    var previewShares: [UUID: Decimal] {
        if mode == .percent, let partial = ExpenseMath.percentPreview(percentByString, involved: involvedInOrder,
                                                                         totalUnits: totalUnits, currency: currency) {
            return Dictionary(uniqueKeysWithValues: partial.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
        }
        return Dictionary(uniqueKeysWithValues: splitsForSave.compactMap { row in UUID(uuidString: row.id).map { ($0, row.amount) } })
    }

    private var splitsForSave: [(id: String, amount: Decimal)] {
        ExpenseMath.splitsForSave(memberIDs: memberOrder, involved: Set(involvedInOrder), mode: mode,
                                  customAmounts: customByString, totalUnits: totalUnits, currency: currency,
                                  percents: percentByString, shareCounts: sharesByString,
                                  turnOrder: turnOrder, savedEqual: savedEqual)
    }

    /// Rules 13 and 16: an operator key adds its symbol to the focused field.
    func insert(_ op: AmountOperator, into field: MathField) {
        switch field {
        case .amount: amountText += op.symbol
        case .share(let id): customAmounts[id, default: ""] += op.symbol
        }
    }

    /// Rules 13.5 and 16.3: leaving a field replaces a valid expression with its result.
    func evaluate(_ field: MathField) {
        switch field {
        case .amount:
            if let result = ExpenseMath.evaluatedText(amountText, currency: currency) { amountText = result }
        case .share(let id):
            if let result = ExpenseMath.evaluatedShareText(customAmounts[id] ?? "", currency: currency) { customAmounts[id] = result }
        }
    }

    // MARK: Load

    func load(me: UUID?) async {
        do {
            // specs/group-currency.md rule 4: new expenses start in the group's default (best effort).
            let groupDefault: Task<Currency?, Never>? = expenseID == nil && copyFrom == nil ? Task { await GroupCurrency.load(groupID: groupID) } : nil
            async let extras = ExtraUnits.load(groupID: groupID, excluding: expenseID)
            members = try await AddExpenseAPI.members(groupID: groupID)
            extraUnits = await extras
            if let expenseID {
                guard let existing = try await AddExpenseAPI.expense(id: expenseID) else {
                    notFound = true
                    return
                }
                apply(existing)
            } else if let copyFrom {
                guard let source = try await AddExpenseAPI.expense(id: copyFrom) else {
                    notFound = true
                    return
                }
                applyCopy(of: source, me: me)
            } else {
                paidBy = me ?? members.first?.id
                involved = Self.startingInvolved(members)
                let draft = ExpenseDraft.load(groupID)
                if let draft { restore(draft) }
                let draftCurrency = draft.flatMap {
                    GroupCurrency.draftCurrency(description: $0.description, amount: $0.amount, currency: $0.currency)
                }
                currency = GroupCurrency.starting(draftCurrency: draftCurrency, groupDefault: await groupDefault?.value)
                draftReady = true
            }
            isLoading = false
        } catch {
            alert = (String(localized: "Error", bundle: .ui), AuthAPIError.from(error).userMessage)
            isLoading = false
        }
    }

    /// Rule 19: everyone but deleted accounts, who can still be ticked.
    static func startingInvolved(_ members: [AddExpenseAPI.Member]) -> Set<UUID> {
        Set(members.filter { !$0.isDeletedUser }.map(\.id))
    }

    func apply(_ e: AddExpenseAPI.Existing) {
        let memberIDs = Set(members.map(\.id))
        let shares = e.shares.filter { $0.amount > 0 && memberIDs.contains($0.userID) }
        description = e.description
        amountText = ExpenseMath.text(e.amount, e.currency)
        currency = e.currency
        savedRate = e.rate.map { (e.currency, $0) }
        paidBy = e.paidBy
        category = e.category ?? "general"
        isCategoryPicked = true
        existingReceiptPath = e.receiptPath
        involved = shares.isEmpty ? memberIDs : Set(shares.map(\.userID))
        isPending = e.isPending
        severalPayers = !e.payers.isEmpty
        // multiple-payers.md rule 11: former members have no field.
        payerAmounts = Dictionary(uniqueKeysWithValues: e.payers.filter { memberIDs.contains($0.userID) }
            .map { ($0.userID, ExpenseMath.text($0.amount, e.currency)) })
        note = e.note ?? ""
        let factor = ExpenseMath.unitFactor(e.currency)
        let units = shares.map { NSDecimalNumber(decimal: $0.amount * factor).intValue }
        if ExpenseMath.looksEqual(units) {
            mode = .equal
            customAmounts = [:]
            savedEqual = SavedEqualShares(currency: e.currency, units: Dictionary(
                zip(shares.map(\.userID.uuidString), units), uniquingKeysWith: { a, _ in a }))
        } else {
            mode = .custom
            customAmounts = Dictionary(uniqueKeysWithValues: shares.map { ($0.userID, ExpenseMath.text($0.amount, e.currency)) })
        }
    }

    /// specs/duplicate-expense.md rules 2-4. The saved rate, receipt photo and repeat aren't copied,
    /// and `draftReady` stays off so the group's own draft is left alone (rule 5).
    func applyCopy(of e: AddExpenseAPI.Existing, me: UUID?) {
        let factor = ExpenseMath.unitFactor(e.currency)
        // Rule 3: a deleted account counts as someone who left.
        let active = members.filter { !$0.isDeletedUser }.map(\.id.uuidString)
        let form = ExpenseCopy.form(
            payer: e.paidBy?.uuidString,
            shares: e.shares.map { ($0.userID.uuidString, NSDecimalNumber(decimal: $0.amount * factor).intValue) },
            members: active, me: me?.uuidString)
        isCategoryPicked = true // before the description, so it isn't guessed from it
        category = e.category ?? "general"
        description = e.description
        amountText = ExpenseMath.text(e.amount, e.currency)
        currency = e.currency
        paidBy = form.payer.flatMap(UUID.init(uuidString:))
        involved = Set(form.involved.compactMap(UUID.init(uuidString:)))
        mode = form.customUnits == nil ? .equal : .custom
        customAmounts = Dictionary(uniqueKeysWithValues: (form.customUnits ?? [:]).compactMap { id, units in
            UUID(uuidString: id).map { ($0, ExpenseMath.text(ExpenseMath.decimal(units: units, currency: e.currency), e.currency)) }
        })
        isPending = e.isPending
        if ExpenseCopy.keepsPayers(e.payers.map(\.userID.uuidString), members: active) {
            severalPayers = true
            payerAmounts = Dictionary(uniqueKeysWithValues: e.payers.map { ($0.userID, ExpenseMath.text($0.amount, e.currency)) })
        }
        note = e.note ?? ""
    }

    private func restore(_ d: ExpenseDraft) {
        let memberIDs = Set(members.map(\.id))
        description = d.description
        amountText = d.amount
        currency = Currency(code: d.currency)
        if let payer = d.paidBy.flatMap(UUID.init(uuidString:)), memberIDs.contains(payer) { paidBy = payer }
        mode = d.splitMode
        customAmounts = Dictionary(uniqueKeysWithValues: d.customSplits.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
        percentTexts = Dictionary(uniqueKeysWithValues: (d.percentSplits ?? [:]).compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
        shareTexts = Dictionary(uniqueKeysWithValues: (d.shareSplits ?? [:]).compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
        let restored = Set(d.involvedMembers.compactMap(UUID.init(uuidString:))).intersection(memberIDs)
        if !restored.isEmpty { involved = restored }
        category = d.category
        isCategoryPicked = d.isCategoryPicked
        frequency = d.frequency
        isPending = d.isPending ?? false
        severalPayers = d.severalPayers == true && canHaveSeveralPayers
        payerAmounts = Dictionary(uniqueKeysWithValues: (d.payerAmounts ?? [:]).compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
        note = d.note ?? ""
    }

    /// Rule 10: new expenses only.
    private func saveDraft() {
        guard draftReady, !isEditing else { return }
        ExpenseDraft(description: description, amount: amountText, currency: currency.code,
                     paidBy: paidBy?.uuidString, splitMode: mode,
                     customSplits: customByString, percentSplits: percentByString.isEmpty ? nil : percentByString,
                     shareSplits: sharesByString.isEmpty ? nil : sharesByString,
                     involvedMembers: involvedInOrder,
                     category: category, isCategoryPicked: isCategoryPicked, frequency: frequency,
                     isPending: isPending ? true : nil,
                     severalPayers: severalPayers ? true : nil,
                     payerAmounts: payerAmounts.isEmpty ? nil : payersByString,
                     note: note.isEmpty ? nil : note)
            .save(groupID)
    }

    // MARK: Save

    /// Rule 6: today's rate for the chosen currency (edit keeps the saved rate if unchanged).
    func rateToUSD(today: RatesToUSD) -> Decimal {
        if let savedRate, savedRate.currency == currency, savedRate.rate > 0 { return savedRate.rate }
        return today.rate(for: currency)
    }

    // MARK: Charged to card (rule 6)

    /// Shown only for a currency other than the home currency, and never for USD: a USD expense's
    /// rate is always 1, so a charged amount could only fail the plausibility check.
    /// Hidden for a pending expense: what the card charges isn't known yet (pending rule 1.2).
    func showsCharged(home: Currency) -> Bool { !isPending && currency != home && currency != .usd }

    /// What the field shows: the typed value, or the pre-fill that follows amount and currency.
    func chargedDisplay(home: Currency, today: RatesToUSD) -> String {
        if chargedEdited { return chargedText }
        guard total > 0 else { return "" }
        return ExpenseMath.text(ChargedAmount.prefill(total: total, rateToUSD: rateToUSD(today: today), home: home, today: today), home)
    }

    /// Typing sets the value; clearing the field goes back to following the amount.
    func setCharged(_ text: String) {
        chargedText = text
        chargedEdited = !text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The rate to save, or an alert when the typed charged amount doesn't make sense.
    func rateForSave(home: Currency, today: RatesToUSD) -> Result<Decimal, AlertMessage> {
        guard chargedEdited, showsCharged(home: home) else { return .success(rateToUSD(today: today)) }
        let offMessage = AlertMessage(title: String(localized: "Check the Amount", bundle: .ui), message: String(localized: "That conversion looks off. Check the charged amount.", bundle: .ui))
        guard let charged = Money.parseInput(chargedText),
              let rate = ChargedAmount.rateToUSD(charged: charged, total: total, home: home, today: today) else {
            return .failure(offMessage)
        }
        return ChargedAmount.isPlausible(rateToUSD: rate, for: currency) ? .success(rate) : .failure(offMessage)
    }

    struct AlertMessage: Error, Equatable { let title: String; let message: String }

    func save(today: RatesToUSD, home: Currency) async {
        // A second tap before the button turns off or the screen closes.
        guard !isSaving, !saved, !savedWithNotice else { return }
        if let error = ExpenseMath.validate(description: description, amountText: amountText, involved: involvedInOrder,
                                            mode: mode, customAmounts: customByString, currency: currency,
                                            taxText: taxEnabled ? taxText : nil, percents: percentByString,
                                            shareCounts: sharesByString) {
            alert = (error.title, error.message)
            return
        }
        if isNoteTooLong {
            alert = (String(localized: "Note", bundle: .ui), ExpenseNote.tooLongMessage)
            return
        }
        // multiple-payers.md rules 2-3: one person's amount alone is an ordinary expense.
        var mainPayer = paidBy
        var payerRows: [PayerRow] = []
        if severalPayers {
            switch Payers.resolve(payersByString, members: memberOrder, total: total, currency: currency) {
            case .success(let resolved):
                mainPayer = UUID(uuidString: resolved.paidBy)
                payerRows = resolved.payers.compactMap { p in
                    UUID(uuidString: p.id).map { PayerRow(user_id: $0, amount_paid: ExpenseMath.text(p.amount, currency)) }
                }
            case .failure(let problem):
                alert = (problem.title, problem.message)
                return
            }
        }
        let rate: Decimal
        switch rateForSave(home: home, today: today) {
        case .success(let value): rate = value
        case .failure(let message):
            alert = (message.title, message.message)
            return
        }
        guard let mainPayer else {
            alert = (String(localized: "Missing Info", bundle: .ui), String(localized: "Choose who paid.", bundle: .ui))
            return
        }
        isSaving = true
        defer { isSaving = false }
        let splits = splitsForSave
        // Rule 9: upload a new receipt photo first; if that fails, still save the expense.
        var newReceiptPath: String?
        var photoFailed = false
        if let jpeg = receiptJPEG {
            do { newReceiptPath = try await ReceiptStorage.upload(jpeg, groupID: groupID) }
            catch { photoFailed = true }
        }
        let payload = AddExpenseAPI.ExpensePayload(
            group_id: groupID, paid_by: mainPayer, description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            amount: ExpenseMath.text(total, currency), currency: currency.code,
            exchange_rate_to_usd: "\(rate)", category: category,
            receipt_path: newReceiptPath, // nil keeps an edited expense's existing photo (server coalesces)
            is_pending: !isEditing && isPending ? true : nil,
            payers: payerRows.isEmpty ? nil : payerRows,
            note: ExpenseNote.trimmed(note))
        let splitPayload = splits.compactMap { row in
            UUID(uuidString: row.id).map { AddExpenseAPI.SplitPayload(user_id: $0, amount_owed: ExpenseMath.text(row.amount, currency)) }
        }
        do {
            if let expenseID {
                try await AddExpenseAPI.update(id: expenseID, payload, splits: splitPayload)
            } else {
                try await AddExpenseAPI.create(payload, splits: splitPayload, frequency: isPending || severalPayers ? .none : frequency)
                // Stop saving first: a field committing as the screen closes (e.g. the focused
                // amount) would otherwise write the draft straight back after it's cleared.
                draftReady = false
                if copyFrom == nil { ExpenseDraft.clear(groupID) }
            }
            // An edit that replaced the photo: remove the old one (best effort).
            if isEditing, newReceiptPath != nil, let old = existingReceiptPath { await ReceiptStorage.remove([old]) }
            if photoFailed {
                alert = (String(localized: "Saved", bundle: .ui), String(localized: "The expense was saved, but the receipt photo couldn't be uploaded.", bundle: .ui))
                savedWithNotice = true
            } else {
                saved = true
            }
        } catch {
            // The save failed: don't leave an orphaned photo behind.
            if let newReceiptPath { await ReceiptStorage.remove([newReceiptPath]) }
            alert = (String(localized: "Submission Error", bundle: .ui), AuthAPIError.from(error).userMessage)
        }
    }
}

/// Receipt photos in the private `receipts` bucket at `<groupId>/<uuid>.jpg` (legacy receiptStorage.ts).
enum ReceiptStorage {
    static func upload(_ jpeg: Data, groupID: UUID) async throws -> String {
        let path = "\(groupID.uuidString.lowercased())/\(UUID().uuidString.lowercased()).jpg"
        try await Backend.client.storage.from("receipts")
            .upload(path, data: jpeg, options: FileOptions(contentType: "image/jpeg"))
        return path
    }

    /// Best effort; a leftover photo is harmless.
    static func remove(_ paths: [String]) async {
        guard !paths.isEmpty else { return }
        _ = try? await Backend.client.storage.from("receipts").remove(paths: paths)
    }
}
