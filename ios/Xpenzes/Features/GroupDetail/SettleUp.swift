import SwiftUI
import Supabase

/// specs/settle-up.md
/// One expense behind a pair debt (rule 8), signed from the debtor's side.
struct BreakdownRow: Identifiable, Equatable, Sendable {
    let id: Int
    let createdAt: Date
    let description: String
    let paidBy: UUID?
    let currency: Currency
    let amount: Decimal
    /// After the pair was last even in this currency; these add up to the debt.
    let sinceEven: Bool
}

enum SettleLogic {
    /// Rule 8: "since last even" by default, everything with Show all.
    static func visibleRows(_ rows: [BreakdownRow], showAll: Bool) -> [BreakdownRow] {
        showAll ? rows : rows.filter(\.sinceEven)
    }

    /// Rule 8: rows grouped by currency (app's currency order), newest first within each, with the total.
    static func grouped(_ rows: [BreakdownRow]) -> [(currency: Currency, rows: [BreakdownRow], total: Decimal)] {
        Currency.allCases.compactMap { code in
            let inCode = rows.filter { $0.currency == code }
            return inCode.isEmpty ? nil : (code, inCode, inCode.reduce(Decimal(0)) { $0 + $1.amount })
        }
    }

    /// Rule 8: total per currency, in the app's currency order.
    static func totals(_ rows: [BreakdownRow]) -> [(currency: Currency, amount: Decimal)] {
        Currency.allCases.compactMap { code in
            let inCode = rows.filter { $0.currency == code }
            return inCode.isEmpty ? nil : (code, inCode.reduce(Decimal(0)) { $0 + $1.amount })
        }
    }

    /// "+$80.00" adds to what the debtor owes, "−$7.25" reduces it.
    static func signedText(_ amount: Decimal, _ currency: Currency) -> String {
        (amount < 0 ? "−" : "+") + Money.format(abs(amount), currency)
    }

    enum Failure: Error, Equatable {
        case invalid
        case overpayment

        var title: String { self == .invalid ? String(localized: "Invalid Amount", bundle: .ui) : String(localized: "Overpayment Error", bundle: .ui) }
        var message: String {
            self == .invalid ? String(localized: "Please enter a valid positive amount.", bundle: .ui) : String(localized: "You can't settle more than what's owed.", bundle: .ui)
        }
    }

    /// Rule 3: positive, rounded to the currency, and no more than the debt plus one minor unit
    /// (rounding slack, as in legacy).
    static func validate(_ text: String, debt: Decimal, currency: Currency) -> Result<Decimal, Failure> {
        guard let raw = Money.parseInput(text) else { return .failure(.invalid) }
        let amount = Money.round(raw, to: currency)
        guard amount > 0 else { return .failure(.invalid) }
        let oneUnit = 1 / ExpenseMath.unitFactor(currency)
        guard amount <= debt + oneUnit else { return .failure(.overpayment) }
        return .success(amount)
    }

    static func description(debtor: String, creditor: String) -> String { "💸 Settle: \(debtor) ➔ \(creditor)" }

    /// `group` is nil for a 1:1 group, whose name people never see.
    static func settlementMessage(amount: Decimal, currency: Currency, group: String?) -> String {
        "Just posted a settlement payment of \(Money.format(amount, currency)) with you" + (group.map { " in \($0)." } ?? ".")
    }

    static func reminderMessage(from sender: String, amount: Decimal, currency: Currency, group: String?) -> String {
        "\(sender) sent a friendly reminder: you owe \(Money.format(amount, currency))" + (group.map { " in \($0)." } ?? ".")
    }
}

enum SettleAPI {
    /// Localization rule 10: what the notification says, as data (the server fills the rest, rule 13).
    enum Params: Encodable, Equatable {
        case settlement(expenseID: Int)
        case reminder(amount: String, currency: String)

        enum CodingKeys: String, CodingKey { case expense_id, amount, currency }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .settlement(let id): try c.encode(id, forKey: .expense_id)
            case .reminder(let amount, let currency):
                try c.encode(amount, forKey: .amount)
                try c.encode(currency, forKey: .currency)
            }
        }
    }

    struct NotificationRow: Encodable {
        let user_id: UUID
        let sender_id: UUID
        let type: String
        /// nil = the old English-only row (no `kind`/`params` keys at all, not JSON null).
        let kind: String?
        let params: Params?
        let message: String
        let group_id: UUID

        enum CodingKeys: String, CodingKey { case user_id, sender_id, type, kind, params, message, group_id }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(user_id, forKey: .user_id)
            try c.encode(sender_id, forKey: .sender_id)
            try c.encode(type, forKey: .type)
            try c.encodeIfPresent(kind, forKey: .kind)
            try c.encodeIfPresent(params, forKey: .params)
            try c.encode(message, forKey: .message)
            try c.encode(group_id, forKey: .group_id)
        }
    }

    /// The column is NOT NULL for old servers and the server overwrites it (rule 12); keep it English, <= 500.
    /// Counted in code points like Postgres `char_length` (an emoji sequence is one Character but several).
    static func cappedMessage(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.prefix(500)))
    }

    static func settlementRow(to user: UUID, from sender: UUID, groupID: UUID, groupName: String?,
                              amount: Decimal, currency: Currency, expenseID: Int?) -> NotificationRow {
        // localization.md "Client calls": an unreadable expense id still notifies, as the old English-only row.
        NotificationRow(user_id: user, sender_id: sender, type: "settlement", kind: expenseID == nil ? nil : "settlement",
                        params: expenseID.map { .settlement(expenseID: $0) },
                        message: cappedMessage(SettleLogic.settlementMessage(amount: amount, currency: currency, group: groupName)),
                        group_id: groupID)
    }

    static func reminderRow(to debtor: UUID, from sender: UUID, groupID: UUID, groupName: String?, senderName: String,
                            amount: Decimal, currency: Currency) -> NotificationRow {
        NotificationRow(user_id: debtor, sender_id: sender, type: "reminder", kind: "reminder",
                        params: .reminder(amount: ExpenseMath.text(Money.round(amount, to: currency), currency), currency: currency.code),
                        message: cappedMessage(SettleLogic.reminderMessage(from: senderName, amount: amount, currency: currency, group: groupName)),
                        group_id: groupID)
    }

    /// Rule 4: an expense paid by the debtor, owed entirely by the creditor, category settlement.
    /// Returns the settlement expense id (nil if the RPC response couldn't be read; the payment is saved).
    static func settle(groupID: UUID, debt: PairDebt, amount: Decimal, rate: Decimal, debtorName: String, creditorName: String) async throws -> Int? {
        let currency = debt.amountCurrency
        return try await AddExpenseAPI.create(
            .init(group_id: groupID, paid_by: debt.debtorID,
                  description: SettleLogic.description(debtor: debtorName, creditor: creditorName),
                  amount: ExpenseMath.text(amount, currency), currency: currency.code,
                  exchange_rate_to_usd: "\(rate)", category: "settlement", receipt_path: nil),
            splits: [.init(user_id: debt.creditorID, amount_owed: ExpenseMath.text(amount, currency))],
            frequency: .none)
    }

    static func notify(_ row: NotificationRow) async throws {
        try await Backend.client.from("notifications").insert(row).execute()
    }

    /// nil = a reminder can be sent now.
    /// Rule 8: the expenses behind the debt (`get_pair_breakdown`), newest first.
    static func breakdown(groupID: UUID, debtor: UUID, creditor: UUID) async throws -> [BreakdownRow] {
        struct Params: Encodable { let p_group_id: UUID; let p_debtor: UUID; let p_creditor: UUID }
        struct Row: Decodable {
            let expense_id: Int; let created_at: Date; let description: String?; let paid_by: UUID?
            let currency: String?; let amount: String; let since_even: Bool
        }
        let rows: [Row] = try await Backend.client
            .rpc("get_pair_breakdown", params: Params(p_group_id: groupID, p_debtor: debtor, p_creditor: creditor))
            .execute().value
        return rows.compactMap { r in
            Money.parse(r.amount).map {
                BreakdownRow(id: r.expense_id, createdAt: r.created_at, description: r.description ?? "", paidBy: r.paid_by,
                             currency: Currency(code: r.currency), amount: $0, sinceEven: r.since_even)
            }
        }
    }

    static func reminderAvailableAt(groupID: UUID, debtor: UUID) async throws -> Date? {
        try await Backend.client.rpc("reminder_available_at", params: ["p_group_id": groupID, "p_debtor": debtor])
            .execute().value
    }
}

struct SettleUpSheet: View {
    let debt: PairDebt
    let groupName: String
    /// Nil for a 1:1 group: people never see its stored name.
    private var messageGroup: String? { model.data?.info.isDirect == true ? nil : groupName }
    let model: GroupDetailModel
    let me: UUID?
    @Environment(PrefsStore.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var amountText = ""
    @State private var saving = false
    @State private var alert: (title: String, message: String)?
    @State private var remindAvailableAt: Date?
    @State private var reminding = false
    @State private var reminded = false
    @State private var showBreakdown = false
    @State private var showAllRows = false
    @State private var breakdown: [BreakdownRow]?
    @State private var breakdownError: String?
    @State private var payModel = PayOptionsModel()

    private var members: [GroupMember] { model.data?.members ?? [] }
    private func fullName(_ id: UUID) -> String { members.first { $0.userID == id }?.displayName ?? String(localized: "Someone", bundle: .ui) }
    private func firstName(_ id: UUID) -> String { members.first { $0.userID == id }?.firstName ?? String(localized: "Someone", bundle: .ui) }
    private var currency: Currency { debt.amountCurrency }

    // MARK: What's this for? (rule 8)

    @ViewBuilder private var breakdownSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                showBreakdown.toggle()
                if showBreakdown && breakdown == nil { Task { await loadBreakdown() } }
            } label: {
                HStack {
                    Text("What's this for?").font(Theme.body(Theme.FontSize.small, .medium))
                    Image(systemName: showBreakdown ? "chevron.up" : "chevron.down").font(.caption)
                }
                .foregroundStyle(Theme.Colors.accent)
            }
            .accessibilityIdentifier("settle_breakdown_toggle")

            if showBreakdown {
                if let breakdownError {
                    MessageText(text: breakdownError, kind: .error)
                } else if let rows = breakdown {
                    let groups = SettleLogic.grouped(SettleLogic.visibleRows(rows, showAll: showAllRows))
                    VStack(spacing: 0) {
                        ForEach(groups, id: \.currency) { group in
                            ForEach(group.rows) { row in breakdownRow(row) }
                            if groups.count > 1 {
                                let total = group
                                HStack {
                                    Text("Total \(total.currency.rawValue)").font(Theme.body(Theme.FontSize.small, .medium))
                                    Spacer()
                                    Text(SettleLogic.signedText(total.total, total.currency)).font(Theme.body(Theme.FontSize.small, .semibold))
                                }
                                .foregroundStyle(Theme.Colors.text)
                                .padding(.vertical, 6)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("settle_breakdown_total_\(total.currency.rawValue)")
                                if group.currency != groups.last?.currency { Divider().overlay(Theme.Colors.border) }
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    .screenIdentifier("settle_breakdown_list")
                    if rows.contains(where: { !$0.sinceEven }) {
                        Button(showAllRows ? "Show only since you were last even" : "Show all") { showAllRows.toggle() }
                            .font(Theme.body(Theme.FontSize.caption, .medium)).foregroundStyle(Theme.Colors.accent)
                            .accessibilityIdentifier("settle_breakdown_show_all")
                    }
                } else {
                    ProgressView().tint(Theme.Colors.accent)
                }
            }
        }
    }

    private func breakdownRow(_ row: BreakdownRow) -> some View {
        let payer = row.paidBy == me ? String(localized: "You", bundle: .ui) : (row.paidBy.map(firstName) ?? String(localized: "Someone", bundle: .ui))
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.description).font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.text).lineLimit(1)
                Text("\(row.createdAt.formatted(.dateTime.day().month().year().locale(L10n.locale))) · \(payer) paid")
                    .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
            }
            Spacer()
            Text(SettleLogic.signedText(row.amount, row.currency))
                .font(Theme.body(Theme.FontSize.small, .semibold))
                .foregroundStyle(row.amount < 0 ? Theme.Colors.success : Theme.Colors.text)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settle_breakdown_row_\(row.id)")
    }

    private func loadBreakdown() async {
        breakdownError = nil
        do {
            breakdown = try await SettleAPI.breakdown(groupID: model.groupID, debtor: debt.debtorID, creditor: debt.creditorID)
        } catch {
            breakdownError = AuthAPIError.from(error).userMessage
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView { VStack(alignment: .leading, spacing: 16) {
                Text(L10n.debt(debtor: firstName(debt.debtorID), creditor: firstName(debt.creditorID),
                               debtorIsMe: debt.debtorID == me, creditorIsMe: debt.creditorID == me))
                    .font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                Text(Money.format(debt.amount, currency)).font(Theme.display(36, .semibold)).foregroundStyle(Theme.Colors.text)
                if debt.currency == nil {
                    Text("Mixed currencies, settled in USD: \(GroupDetailLogic.formula(debt.breakdown))")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                }
                // pending-expenses.md rule 7: pending expenses aren't in this amount.
                if let data = model.data,
                   let note = PendingLogic.pairNote(debt.debtorID, debt.creditorID, expenses: data.expenses, shares: data.shares) {
                    Label(PendingLogic.noteText(note), systemImage: "hourglass")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.warning)
                        .accessibilityIdentifier("pending_settle_note")
                }
                breakdownSection

                Text("Amount paid").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                XTextField(placeholder: "0", text: $amountText, id: "settle_amount_field",
                           keyboard: currency.decimals == 0 ? .numberPad : .decimalPad)

                // pay-links.md rules 10-17: debtor only.
                if PayOptionsModel.showsSettleSection(debtorID: debt.debtorID, me: me) {
                    PayOptionsView(model: payModel, target: debt.creditorID, firstName: firstName(debt.creditorID),
                                   mode: .settle(debt: debt.amount, currency: currency, groupName: groupName, amountText: amountText))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("settle_pay_with_section")
                }
                PrimaryButton(title: "Record payment", id: "settle_confirm_button", isLoading: saving) { Task { await settle() } }

                // Rule 6: creditor only.
                if debt.creditorID == me {
                    Divider().overlay(Theme.Colors.border).padding(.vertical, 4)
                    if reminded {
                        Label("\(firstName(debt.debtorID)) has been reminded", systemImage: "checkmark")
                            .foregroundStyle(Theme.Colors.success)
                    } else if let at = remindAvailableAt, at > .now {
                        Text("You can remind \(firstName(debt.debtorID)) again \(at.formatted(.relative(presentation: .named).locale(L10n.locale))).")
                            .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                            .accessibilityIdentifier("remind_next_text")
                    } else {
                        Button { Task { await remind() } } label: {
                            Label("Remind \(firstName(debt.debtorID))", systemImage: "bell")
                        }
                        .disabled(reminding)
                        .accessibilityIdentifier("remind_button")
                    }
                }
            }
            .font(Theme.body())
            .padding(20) }
            .scrollDismissesKeyboard(.interactively)
            .screenBackground()
            .navigationTitle("Settle up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() } } }
            .alert(alert?.title ?? "", isPresented: .constant(alert != nil)) { Button("OK") { alert = nil } } message: { Text(alert?.message ?? "") }
            .task {
                amountText = ExpenseMath.text(debt.amount, currency)
                if debt.creditorID == me {
                    remindAvailableAt = try? await SettleAPI.reminderAvailableAt(groupID: model.groupID, debtor: debt.debtorID)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func settle() async {
        let amount: Decimal
        switch SettleLogic.validate(amountText, debt: debt.amount, currency: currency) {
        case .failure(let f): alert = (f.title, f.message); return
        case .success(let a): amount = a
        }
        guard let me else { return }
        saving = true
        defer { saving = false }
        let expenseID: Int?
        do {
            expenseID = try await SettleAPI.settle(groupID: model.groupID, debt: debt, amount: amount, rate: prefs.rates.rate(for: currency),
                                                   debtorName: fullName(debt.debtorID), creditorName: fullName(debt.creditorID))
        } catch {
            alert = (String(localized: "Settlement Failed", bundle: .ui), AuthAPIError.from(error).userMessage) // keep the sheet open to retry
            return
        }
        // Rule 5: the payment is saved; a failed (or impossible) notification must not undo it.
        // An unreadable expense id (nil) still notifies with the English-only row (localization.md "Client calls").
        let other = debt.debtorID == me ? debt.creditorID : debt.debtorID
        try? await SettleAPI.notify(SettleAPI.settlementRow(to: other, from: me, groupID: model.groupID, groupName: messageGroup,
                                                           amount: amount, currency: currency, expenseID: expenseID))
        await model.load()
        dismiss()
    }

    private func remind() async {
        guard let me else { return }
        reminding = true
        defer { reminding = false }
        do {
            try await SettleAPI.notify(SettleAPI.reminderRow(
                to: debt.debtorID, from: me, groupID: model.groupID, groupName: messageGroup, senderName: firstName(me),
                amount: debt.amount, currency: currency))
            reminded = true
        } catch {
            alert = (String(localized: "Couldn't Send", bundle: .ui), AuthAPIError.from(error).userMessage)
            remindAvailableAt = try? await SettleAPI.reminderAvailableAt(groupID: model.groupID, debtor: debt.debtorID)
        }
    }
}
