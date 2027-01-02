import Foundation
import Observation
import Supabase
import SwiftUI

/// specs/pending-expenses.md: pure helpers.
enum PendingLogic {
    /// Rule 7: the pending expenses between two people in a group (one paid, the other has a share
    /// above 0). `single` is the other person's share when there is exactly one.
    struct PairNote: Equatable {
        let count: Int
        let single: Decimal?
        let currency: Currency?
    }

    static func pairNote(_ a: UUID, _ b: UUID, expenses: [GroupExpense], shares: [ExpenseShare]) -> PairNote? {
        var found: [(amount: Decimal, currency: Currency)] = []
        for e in expenses where e.isPending {
            guard let payer = e.paidBy, payer == a || payer == b else { continue }
            let other = payer == a ? b : a
            if let share = shares.first(where: { $0.expenseID == e.id && $0.userID == other }), share.amount > 0 {
                found.append((share.amount, e.currency))
            }
        }
        guard !found.isEmpty else { return nil }
        return PairNote(count: found.count, single: found.count == 1 ? found[0].amount : nil,
                        currency: found.count == 1 ? found[0].currency : nil)
    }

    /// Rule 7's sentence.
    static func noteText(_ note: PairNote) -> String {
        if note.count == 1, let amount = note.single, let currency = note.currency {
            let money = "≈" + Money.format(amount, currency)
            return String(localized: "Doesn't include 1 pending expense (\(money)). It's added once it's finalized.", bundle: .ui)
        }
        return String(localized: "Doesn't include \(note.count) pending expenses. They're added once they're finalized.", bundle: .ui)
    }

    struct Pair: Identifiable, Equatable {
        let a: UUID
        let b: UUID
        var id: String { "\(a)|\(b)" }
    }

    /// Pairs (a < b by uuid string) with pending expenses but no open debt, for rule 7's last case.
    static func pendingOnlyPairs(expenses: [GroupExpense], shares: [ExpenseShare], debts: [PairDebt],
                                 members: Set<UUID>) -> [Pair] {
        var pairs: [Pair] = []
        var seen = Set<String>()
        for e in expenses where e.isPending {
            guard let payer = e.paidBy, members.contains(payer) else { continue }
            for s in shares where s.expenseID == e.id && s.userID != payer && s.amount > 0 && members.contains(s.userID) {
                let (x, y) = payer.uuidString < s.userID.uuidString ? (payer, s.userID) : (s.userID, payer)
                let key = "\(x)|\(y)"
                if seen.contains(key) { continue }
                seen.insert(key)
                let hasDebt = debts.contains { Set([$0.debtorID, $0.creditorID]) == Set([x, y]) }
                if !hasDebt { pairs.append(Pair(a: x, b: y)) }
            }
        }
        return pairs
    }

    /// Rule 3: "≈¥12000" for a pending amount, the plain amount otherwise.
    static func amountText(_ amount: Decimal, _ currency: Currency, pending: Bool) -> String {
        (pending ? "≈" : "") + Money.format(amount, currency)
    }
}

enum FinalizeAPI {
    struct Amounts: Encodable { let amount: String; let exchange_rate_to_usd: String }

    /// Rule 5.5: all-or-nothing on the server; one-way.
    static func finalize(expenseID: Int, amount: String, rate: String, splits: [AddExpenseAPI.SplitPayload]) async throws {
        struct Params: Encodable { let p_expense_id: Int; let p_expense: Amounts; let p_splits: [AddExpenseAPI.SplitPayload] }
        try await Backend.client.rpc("finalize_expense", params: Params(
            p_expense_id: expenseID, p_expense: Amounts(amount: amount, exchange_rate_to_usd: rate), p_splits: splits)).execute()
    }
}

/// Rule 5: the finalize sheet's state.
@Observable @MainActor
final class FinalizeModel {
    let expense: GroupExpense
    /// Every split row of the expense (zeros too), in member order.
    let oldShares: [(id: UUID, amount: Decimal)]

    /// add-expense.md rule 18; the sheet loads it.
    var extraUnits = ExtraUnits()
    var amountText: String
    private(set) var chargedText = ""
    private(set) var chargedEdited = false
    private(set) var isSaving = false
    private(set) var done = false
    var alert: (title: String, message: String)?

    init(expense: GroupExpense, shares: [ExpenseShare], memberOrder: [UUID]) {
        self.expense = expense
        let mine = shares.filter { $0.expenseID == expense.id }
        let position = Dictionary(uniqueKeysWithValues: memberOrder.enumerated().map { ($0.element, $0.offset) })
        oldShares = mine
            .sorted { (position[$0.userID] ?? Int.max) < (position[$1.userID] ?? Int.max) }
            .map { ($0.userID, $0.amount) }
        amountText = ExpenseMath.text(expense.amount, expense.currency)
    }

    var currency: Currency { expense.currency }

    /// The final amount (rule 5.1; an expression's result), or nil when it isn't a positive number.
    var finalAmount: Decimal? {
        guard let value = ExpenseMath.amount(amountText, currency: currency), value > 0 else { return nil }
        return value
    }

    /// Rule 5.1 = add-expense.md rules 13.1 and 13.5: an operator key, and the result once the field is left.
    func insert(_ op: AmountOperator) { amountText += op.symbol }

    func evaluateAmount() {
        if let result = ExpenseMath.evaluatedText(amountText, currency: currency) { amountText = result }
    }

    var finalTotalUnits: Int {
        ExpenseMath.totalUnits(amount: finalAmount ?? 0, taxPercent: nil, currency: currency)
    }

    var total: Decimal { ExpenseMath.decimal(units: finalTotalUnits, currency: currency) }

    /// Rule 5.3: the new share of every split row.
    var newShares: [UUID: Decimal] {
        let factor = ExpenseMath.unitFactor(currency)
        let old = oldShares.map { (id: $0.id.uuidString, units: NSDecimalNumber(decimal: $0.amount * factor).intValue) }
        let units = ExpenseMath.finalizeShares(old, finalTotalUnits: finalTotalUnits,
                                               turnOrder: extraUnits.turnOrder(old.map(\.id), currency: currency))
        return Dictionary(uniqueKeysWithValues: oldShares.map { ($0.id, ExpenseMath.decimal(units: units[$0.id.uuidString] ?? 0, currency: currency)) })
    }

    // MARK: Charged to card (rule 5.2 = add-expense.md rule 6)

    func showsCharged(home: Currency) -> Bool { currency != home && currency != .usd }

    func chargedDisplay(home: Currency, today: RatesToUSD) -> String {
        if chargedEdited { return chargedText }
        guard total > 0 else { return "" }
        return ExpenseMath.text(ChargedAmount.prefill(total: total, rateToUSD: today.rate(for: currency), home: home, today: today), home)
    }

    func setCharged(_ text: String) {
        chargedText = text
        chargedEdited = !text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Untouched: today's rate at finalize time, not the creation rate.
    func rateForSave(home: Currency, today: RatesToUSD) -> Decimal? {
        guard chargedEdited, showsCharged(home: home) else { return today.rate(for: currency) }
        guard let charged = Money.parseInput(chargedText),
              let rate = ChargedAmount.rateToUSD(charged: charged, total: total, home: home, today: today),
              ChargedAmount.isPlausible(rateToUSD: rate, for: currency) else { return nil }
        return rate
    }

    /// Rule 5.1's checks, with add-expense's messages.
    func validationError() -> ExpenseMath.ValidationError? {
        if amountText.trimmingCharacters(in: .whitespaces).isEmpty { return .missingInfo }
        guard finalAmount != nil else { return .invalidAmount }
        if finalTotalUnits < 1 { return .roundsToZero(currency) }
        return nil
    }

    func save(home: Currency, today: RatesToUSD) async {
        if let error = validationError() {
            alert = (error.title, error.message)
            return
        }
        guard let rate = rateForSave(home: home, today: today) else {
            alert = (String(localized: "Check the Amount", bundle: .ui),
                     String(localized: "That conversion looks off. Check the charged amount.", bundle: .ui))
            return
        }
        isSaving = true
        defer { isSaving = false }
        let shares = newShares
        let splits = oldShares.map { AddExpenseAPI.SplitPayload(user_id: $0.id, amount_owed: ExpenseMath.text(shares[$0.id] ?? 0, currency)) }
        do {
            try await FinalizeAPI.finalize(expenseID: expense.id, amount: ExpenseMath.text(total, currency),
                                           rate: "\(rate)", splits: splits)
            done = true
        } catch {
            alert = (String(localized: "Submission Error", bundle: .ui), AuthAPIError.from(error).userMessage)
        }
    }
}

/// Rule 5: "Finalize <description>".
struct FinalizeExpenseSheet: View {
    @Environment(PrefsStore.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var model: FinalizeModel
    @FocusState private var amountFocused: Bool
    let groupID: UUID
    let members: [GroupMember]
    let me: UUID?
    let onEditSplit: () -> Void
    let onFinalized: () -> Void

    init(groupID: UUID, expense: GroupExpense, shares: [ExpenseShare], members: [GroupMember], me: UUID?,
         onEditSplit: @escaping () -> Void, onFinalized: @escaping () -> Void) {
        _model = State(initialValue: FinalizeModel(expense: expense, shares: shares, memberOrder: members.map(\.userID)))
        self.groupID = groupID
        self.members = members
        self.me = me
        self.onEditSplit = onEditSplit
        self.onFinalized = onFinalized
    }

    private func name(_ id: UUID) -> String {
        id == me ? String(localized: "You", bundle: .ui)
            : members.first { $0.userID == id }?.displayName ?? String(localized: "Someone", bundle: .ui)
    }

    var body: some View {
        @Bindable var model = model
        let currency = model.currency
        let home = prefs.homeCurrency
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Quoted \(Money.format(model.expense.quotedAmount ?? model.expense.amount, currency))")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                        .accessibilityIdentifier("finalize_quote_text")

                    Text("Final amount").font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.text)
                    HStack(spacing: 10) {
                        Text("\(currency.symbol) \(currency.code)")
                            .font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.textMuted)
                            .frame(height: 52).padding(.horizontal, 14)
                            .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                        XTextField(placeholder: currency.decimals == 0 ? "0" : "0.00", text: $model.amountText,
                                   id: "finalize_amount_field", keyboard: currency.decimals == 0 ? .numberPad : .decimalPad)
                            .focused($amountFocused)
                    }
                    if AmountExpression.hasOperator(model.amountText), let value = model.finalAmount {
                        Text("= \(Money.format(value, currency))")
                            .font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.textMuted)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    Text("The total you actually paid, tax included.")
                        .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)

                    if model.showsCharged(home: home) {
                        let binding = Binding(get: { model.chargedDisplay(home: home, today: prefs.rates) },
                                              set: { model.setCharged($0) })
                        Text("Charged to card").font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.text)
                        HStack(spacing: 10) {
                            Text("\(home.symbol) \(home.code)")
                                .font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.textMuted)
                                .frame(height: 52).padding(.horizontal, 14)
                                .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                            XTextField(placeholder: home.decimals == 0 ? "0" : "0.00", text: binding,
                                       id: "finalize_charged_field", keyboard: home.decimals == 0 ? .numberPad : .decimalPad)
                        }
                        Text("Paid by card? Enter the amount on your statement.")
                            .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                    }

                    Text("New shares").font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.text)
                    let shares = model.newShares
                    VStack(spacing: 8) {
                        ForEach(model.oldShares.filter { $0.amount > 0 }, id: \.id) { old in
                            HStack {
                                Text(name(old.id)).foregroundStyle(Theme.Colors.text)
                                Spacer()
                                Text(verbatim: "≈\(Money.format(old.amount, currency)) → \(Money.format(shares[old.id] ?? 0, currency))")
                                    .foregroundStyle(Theme.Colors.textMuted)
                            }
                            .font(Theme.body())
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("finalize_share_\(old.id.uuidString.lowercased())")
                        }
                    }
                    .padding(14)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))

                    Button {
                        dismiss()
                        onEditSplit()
                    } label: { Label("Edit split", systemImage: "slider.horizontal.3") }
                        .font(Theme.body(Theme.FontSize.body, .medium))
                        .accessibilityIdentifier("finalize_edit_split_button")

                    PrimaryButton(title: "Finalize", id: "finalize_save_button", isLoading: model.isSaving) {
                        Task { await model.save(home: home, today: prefs.rates) }
                    }
                    .padding(.top, 8)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .screenBackground()
            .scrollDismissesKeyboard(.interactively)
            .keyboardBar {
                if amountFocused { AmountOperatorKeys { model.insert($0) } }
            }
            .onChange(of: amountFocused) { _, focused in if !focused { model.evaluateAmount() } }
            .navigationTitle("Finalize \(model.expense.description)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } } }
            .task { model.extraUnits = await ExtraUnits.load(groupID: groupID, excluding: model.expense.id) }
            .onChange(of: model.done) { _, done in
                if done {
                    dismiss()
                    onFinalized()
                }
            }
            .alert(model.alert?.title ?? "", isPresented: .constant(model.alert != nil)) {
                Button("OK") { model.alert = nil }
            } message: { Text(model.alert?.message ?? "") }
        }
        .screenIdentifier("finalize_expense_screen")
    }
}

/// Rule 3: the "Pending" chip.
struct PendingChip: View {
    let id: String
    var body: some View {
        Text("Pending")
            .font(Theme.body(Theme.FontSize.caption, .semibold))
            .foregroundStyle(Theme.Colors.warning)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Theme.Colors.warning.opacity(0.15), in: Capsule())
            .accessibilityIdentifier(id)
    }
}
