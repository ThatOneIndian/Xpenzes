import SwiftUI

struct AddExpenseView: View {
    @Environment(SessionStore.self) private var session
    @Environment(PrefsStore.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var model: AddExpenseModel
    @State private var showScanner = false
    @FocusState private var mathField: MathField?
    /// The member whose percentage or number of shares is focused: plain numbers, so no operator bar.
    @FocusState private var plainField: UUID?
    @FocusState private var noteFocused: Bool
    private static let doneBarHeight: CGFloat = 60

    init(groupID: UUID, expenseID: Int?, copyFrom: Int? = nil) {
        _model = State(initialValue: AddExpenseModel(groupID: groupID, expenseID: expenseID, copyFrom: copyFrom))
    }

    var body: some View {
        @Bindable var model = model
        Group {
            if model.notFound {
                notFoundMessage
            } else if model.isLoading {
                ProgressView().tint(Theme.Colors.accent)
            } else {
                form
            }
        }
        .screenBackground()
        .navigationTitle(model.isEditing ? "Edit Expense" : "Add Expense")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load(me: session.userID) }
        .sheet(isPresented: $showScanner) {
            ReceiptScannerView(members: model.members, me: session.userID) { model.apply($0) }
        }
        .onChange(of: model.saved) { _, saved in if saved { dismiss() } }
        .alert(model.alert?.title ?? "", isPresented: .constant(model.alert != nil)) {
            Button("OK") {
                model.alert = nil
                if model.savedWithNotice { dismiss() }
            }
        } message: { Text(model.alert?.message ?? "") }
        .screenIdentifier("add_expense_screen")
    }

    /// Rule 11. Part of the screen, not an alert: opened from the expense sheet, the alert never showed
    /// and the spinner stayed up (probably because the sheet was still closing).
    private var notFoundMessage: some View {
        VStack(spacing: 16) {
            Text("Not Found").font(Theme.display(28, .semibold)).foregroundStyle(Theme.Colors.text)
            Text("This expense could not be loaded.")
                .font(Theme.body()).foregroundStyle(Theme.Colors.textMuted).multilineTextAlignment(.center)
            PrimaryButton(title: "OK", id: "expense_not_found_ok_button", isLoading: false) { dismiss() }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var form: some View {
        ScrollViewReader { proxy in
            formScroll
                // Rules 15-17: the bar above the keyboard can cover the field just tapped, so once the
                // keyboard is up bring that member's row to the middle of the screen.
                .task(id: focusedMember) {
                    guard let id = focusedMember else { return }
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    withAnimation { proxy.scrollTo(MathField.share(id), anchor: .center) }
                }
                // expense-notes.md rule 10: SwiftUI doesn't follow the caret as a multi-line field grows,
                // so keep the end of the note section (text and message) just above the keyboard.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    revealNote(proxy)
                }
                .onChange(of: noteFocused) { revealNote(proxy) }
                .onChange(of: model.note) { revealNote(proxy) }
        }
    }

    /// The member whose split field (custom amount, percentage or shares) is focused.
    private var focusedMember: UUID? {
        if case .share(let id) = mathField { return id }
        return plainField
    }

    private func revealNote(_ proxy: ScrollViewProxy) {
        guard noteFocused else { return }
        // Next turn of the run loop: the field has its new height by then.
        Task { @MainActor in
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("note_section", anchor: .bottom) }
        }
    }

    private var formScroll: some View {
        @Bindable var model = model
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                XTextField(placeholder: "What was it for?", text: $model.description, id: "expense_description_field")
                    .textInputAutocapitalization(.sentences)
                if !model.isEditing {
                    Button { showScanner = true } label: {
                        Label(model.receiptJPEG == nil ? "Scan receipt" : "Receipt attached ✓", systemImage: "doc.text.viewfinder")
                    }
                    .accessibilityIdentifier("scan_receipt_button")
                }

                HStack(spacing: 10) {
                    Menu {
                        ForEach(Currency.allCases) { c in Button("\(c.symbol) \(c.code)") { model.currency = c } }
                    } label: {
                        Text("\(model.currency.symbol) \(model.currency.code)")
                            .font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.text)
                            .frame(height: 52).padding(.horizontal, 14)
                            .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                    }
                    .accessibilityIdentifier("currency_picker")
                    XTextField(placeholder: model.currency.decimals == 0 ? "0" : "0.00", text: $model.amountText,
                               id: "expense_amount_field", keyboard: model.currency.decimals == 0 ? .numberPad : .decimalPad)
                        .focused($mathField, equals: .amount)
                }
                // Rule 13: live result while the amount is an expression (nothing while it's incomplete).
                if AmountExpression.hasOperator(model.amountText),
                   let value = ExpenseMath.amount(model.amountText, currency: model.currency), value > 0 {
                    Text("= \(Money.format(value, model.currency))")
                        .font(Theme.body(Theme.FontSize.small, .medium))
                        .foregroundStyle(Theme.Colors.textMuted)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("expense_amount_preview")
                }

                pendingSection
                taxSection
                if model.showsCharged(home: prefs.homeCurrency) {
                    chargedSection
                }
                payerAndCategory
                splitSection

                if !model.isEditing && !model.isPending && !model.severalPayers {
                    Picker("Repeat", selection: $model.frequency) {
                        ForEach(ExpenseFrequency.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("repeat_picker")
                }

                // The scroll target reaches below the note by the height of the "Done" bar: when the note opens
                // the keyboard, the scroll view stops at the keyboard's edge and the bar floats over the field.
                // The negative padding takes the space back, so the layout doesn't change.
                noteSection
                    .padding(.bottom, Self.doneBarHeight).id("note_section").padding(.bottom, -Self.doneBarHeight)

                PrimaryButton(title: model.isEditing ? "Save changes" : "Add expense", id: "save_expense_button",
                              isLoading: model.isSaving) {
                    Task { await model.save(today: prefs.rates, home: prefs.homeCurrency) }
                }
                .padding(.top, 8)
            }
            .font(Theme.body())
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            // Rule 13.1: the number pads have no operator keys. Real key-sized buttons (44 pt tall):
            // plain toolbar buttons were too small to notice on an iPhone 15 (beta feedback).
            ToolbarItem(placement: .keyboard) {
                if let mathField {
                    HStack(spacing: 8) {
                        ForEach(AmountOperator.allCases, id: \.self) { op in
                            Button { model.insert(op, into: mathField) } label: {
                                Text(op.symbol)
                                    .font(.system(size: 24, weight: .semibold))
                                    .foregroundStyle(Theme.Colors.text)
                                    .frame(width: 56, height: 44)
                                    // Opaque (fill over surface): nothing behind the bar shows through a key.
                                    .background(Color(light: 0xE4E6F0, dark: 0x2A2C45), in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(op.label)
                            .accessibilityIdentifier("amount_op_\(op.rawValue)")
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
        .onChange(of: mathField) { left, _ in
            // Rules 13 and 16: leaving the field replaces a valid expression with its result.
            if let left { model.evaluate(left) }
        }
    }

    /// pending-expenses.md rule 1: the amount is a quote; finalize it after paying.
    private var pendingSection: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 4) {
            Toggle("Final amount not known yet", isOn: $model.isPending)
                .tint(Theme.Colors.accent).foregroundStyle(Theme.Colors.text)
                .disabled(model.isEditing)
                .accessibilityIdentifier("pending_switch")
            if model.isPending {
                Text(model.isEditing ? "Pending. Use Finalize once it's paid." : "Enter the quote. You'll finalize it after you pay.")
                    .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
            }
        }
    }

    /// specs/expense-notes.md
    private var noteSection: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 6) {
            TextField("", text: $model.note,
                      prompt: Text("Add a note (optional)").foregroundStyle(Theme.Colors.text.opacity(0.38)), axis: .vertical)
                .lineLimit(2...6)
                .focused($noteFocused)
                .textInputAutocapitalization(.sentences)
                .font(Theme.body(Theme.FontSize.bodyLarge))
                .foregroundStyle(Theme.Colors.text)
                .padding(.horizontal, 16).padding(.vertical, 14)
                .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.Colors.border, lineWidth: 1))
                .accessibilityLabel("Note")
                .accessibilityIdentifier("expense_note_field")
            if model.isNoteTooLong {
                Text(ExpenseNote.tooLongMessage)
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.danger)
                    .accessibilityIdentifier("expense_note_error")
            }
        }
    }

    // Rule 2: the entered amount is the subtotal before tax.
    private var taxSection: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 8) {
            Toggle("Add tax", isOn: $model.taxEnabled).tint(Theme.Colors.accent).foregroundStyle(Theme.Colors.text)
            if model.taxEnabled {
                HStack {
                    XTextField(placeholder: "Tax %", text: $model.taxText, id: "tax_field", keyboard: .decimalPad)
                    Text("%").foregroundStyle(Theme.Colors.textMuted)
                }
                Text("Total with tax: \(Money.format(model.total, model.currency))")
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
            }
        }
    }

    /// Rule 6: the home-currency amount from the card statement; the saved rate comes from it.
    private var chargedSection: some View {
        let binding = Binding(
            get: { model.chargedDisplay(home: prefs.homeCurrency, today: prefs.rates) },
            set: { model.setCharged($0) }
        )
        return VStack(alignment: .leading, spacing: 6) {
            Text("Charged to card")
                .font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.text)
            HStack(spacing: 10) {
                Text("\(prefs.homeCurrency.symbol) \(prefs.homeCurrency.code)")
                    .font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.textMuted)
                    .frame(height: 52).padding(.horizontal, 14)
                    .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                XTextField(placeholder: prefs.homeCurrency.decimals == 0 ? "0" : "0.00", text: binding,
                           id: "charged_amount_field",
                           keyboard: prefs.homeCurrency.decimals == 0 ? .numberPad : .decimalPad)
            }
            Text(model.chargedEdited
                 ? "Saved rate: 1 \(model.currency.code) = \(rateCaption) \(prefs.homeCurrency.code)"
                 : "Paid by card? Enter the amount on your statement.")
                .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                .accessibilityIdentifier("charged_amount_hint")
        }
    }

    /// Home-currency value of one unit of the expense currency at the typed charged amount.
    private var rateCaption: String {
        guard let charged = Money.parseInput(model.chargedText), model.total > 0 else { return "–" }
        let perUnit = charged / model.total
        return "\(Money.round(perUnit, scale: model.currency.decimals == 0 ? 5 : 4))"
    }

    private var payerAndCategory: some View {
        VStack(alignment: .leading, spacing: 10) {
            Menu {
                ForEach(model.members) { m in
                    Button(m.id == session.userID ? String(localized: "You", bundle: .ui) : m.fullName) { model.pickPayer(m.id) }
                }
                if model.canHaveSeveralPayers {
                    Button("Several people") { model.pickSeveralPayers() }
                        .accessibilityIdentifier("payer_several")
                }
            } label: {
                HStack {
                    Text("Paid by").foregroundStyle(Theme.Colors.textMuted)
                    Spacer()
                    Text(payerName).foregroundStyle(Theme.Colors.text)
                    Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(Theme.Colors.textMuted)
                }
                .padding(14).background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            }
            .accessibilityIdentifier("payer_picker")
            if model.severalPayers { payerAmounts }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ExpenseCategory.all) { c in
                        let on = model.category == c.id
                        Button { model.pickCategory(c.id) } label: {
                            Label(c.label, systemImage: c.systemImage)
                                .font(Theme.body(Theme.FontSize.small, .medium))
                                .foregroundStyle(on ? Theme.Colors.background : c.color)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(on ? c.color : c.color.opacity(0.12), in: Capsule())
                        }
                        .accessibilityIdentifier("category_\(c.id)")
                    }
                }
            }
            .accessibilityIdentifier("category_picker")
        }
    }

    /// multiple-payers.md rule 1: what each member paid, tax included.
    private var payerAmounts: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.members) { m in
                HStack(spacing: 12) {
                    Text(m.id == session.userID ? String(localized: "You", bundle: .ui) : m.fullName).foregroundStyle(Theme.Colors.text)
                    Spacer()
                    TextField("0", text: Binding(
                        get: { model.payerAmounts[m.id] ?? "" },
                        set: { model.payerAmounts[m.id] = $0 }))
                        .keyboardType(model.currency.decimals == 0 ? .numberPad : .decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 120)
                        .padding(8).background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                        .foregroundStyle(Theme.Colors.text)
                        .accessibilityIdentifier("payer_amount_field_\(m.id.uuidString.lowercased())")
                }
                .padding(12)
                .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            }
            let left = model.payersRemaining
            Text(left == 0 ? "Paid in full ✓" : "Remaining: \(Money.format(left, model.currency))")
                .font(Theme.body(Theme.FontSize.small, .medium))
                .foregroundStyle(left == 0 ? Theme.Colors.success : Theme.Colors.warning)
                .accessibilityIdentifier("payers_remaining_text")
        }
    }

    private var payerName: String {
        if model.severalPayers { return String(localized: "Several people", bundle: .ui) }
        guard let paidBy = model.paidBy else { return String(localized: "Choose", bundle: .ui) }
        if paidBy == session.userID { return String(localized: "You", bundle: .ui) }
        return model.members.first { $0.id == paidBy }?.fullName ?? String(localized: "Someone", bundle: .ui)
    }

    private func modeLabel(_ mode: ExpenseMath.SplitMode) -> LocalizedStringKey {
        switch mode {
        case .equal: "Equal"
        case .percent: "%"
        case .shares: "Shares"
        case .custom: "Custom"
        }
    }

    /// Rule 16: one member's custom amount, with the live result while it's an expression.
    private func customShareField(_ id: UUID) -> some View {
        let text = model.customAmounts[id] ?? ""
        return VStack(alignment: .trailing, spacing: 4) {
            TextField("0", text: Binding(
                get: { model.customAmounts[id] ?? "" },
                set: { model.customAmounts[id] = $0 }))
                .keyboardType(model.currency.decimals == 0 ? .numberPad : .decimalPad)
                .multilineTextAlignment(.trailing)
                .focused($mathField, equals: .share(id))
                .frame(width: 120)
                .padding(8).background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                .foregroundStyle(Theme.Colors.text)
                .accessibilityIdentifier("custom_amount_field_\(id.uuidString.lowercased())")
            if AmountExpression.hasOperator(text),
               let value = ExpenseMath.amount(text, currency: model.currency), value >= 0 {
                Text("= \(Money.format(value, model.currency))")
                    .font(Theme.body(Theme.FontSize.small, .medium))
                    .foregroundStyle(Theme.Colors.textMuted)
                    .accessibilityIdentifier("custom_amount_preview_\(id.uuidString.lowercased())")
            }
        }
    }

    private var splitSection: some View {
        @Bindable var model = model
        let preview = model.previewShares
        return VStack(alignment: .leading, spacing: 10) {
            Text("Split").font(Theme.body(Theme.FontSize.title, .semibold)).foregroundStyle(Theme.Colors.text)
            // Buttons (not a segmented Picker) so each mode has its own accessibility ID. On their own
            // line: four modes don't fit beside the title on a small phone.
            HStack(spacing: 4) {
                ForEach([ExpenseMath.SplitMode.equal, .percent, .shares, .custom], id: \.self) { mode in
                    let on = model.mode == mode
                    Button { model.mode = mode } label: {
                        Text(modeLabel(mode))
                            .font(Theme.body(Theme.FontSize.small, .semibold))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(on ? Theme.Colors.background : Theme.Colors.text)
                            .padding(.horizontal, 6).padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background(on ? Theme.Colors.accent : Theme.Colors.fill, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("split_mode_\(mode.rawValue)")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            ForEach(model.members) { m in
                let on = model.involved.contains(m.id)
                HStack(spacing: 12) {
                    Button { model.toggle(m.id) } label: {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundStyle(on ? Theme.Colors.accent : Theme.Colors.textMuted)
                    }
                    .accessibilityIdentifier("member_toggle_\(m.id.uuidString.lowercased())")
                    Text(m.id == session.userID ? String(localized: "You", bundle: .ui) : m.fullName).foregroundStyle(Theme.Colors.text)
                    Spacer()
                    if model.mode == .custom && on {
                        customShareField(m.id)
                    } else if model.mode == .percent && on {
                        // Rule 15: the percentage, with the share it makes (tax included) beside it.
                        Text(PendingLogic.amountText(preview[m.id] ?? 0, model.currency, pending: model.isPending))
                            .font(Theme.body(Theme.FontSize.small))
                            .foregroundStyle(Theme.Colors.textMuted)
                        HStack(spacing: 2) {
                            TextField("0", text: Binding(
                                get: { model.percentTexts[m.id] ?? "" },
                                set: { model.percentTexts[m.id] = $0 }))
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .focused($plainField, equals: m.id)
                                .accessibilityIdentifier("percent_field_\(m.id.uuidString.lowercased())")
                            Text("%").foregroundStyle(Theme.Colors.textMuted)
                        }
                        .frame(width: 80)
                        .padding(8).background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                        .foregroundStyle(Theme.Colors.text)
                    } else if model.mode == .shares && on {
                        // Rule 17: the number of shares (blank = 1), with the amount it makes beside it.
                        Text(PendingLogic.amountText(preview[m.id] ?? 0, model.currency, pending: model.isPending))
                            .font(Theme.body(Theme.FontSize.small))
                            .foregroundStyle(Theme.Colors.textMuted)
                        HStack(spacing: 2) {
                            Text("×").foregroundStyle(Theme.Colors.textMuted)
                            TextField("1", text: Binding(
                                get: { model.shareTexts[m.id] ?? "" },
                                set: { model.shareTexts[m.id] = $0 }))
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .focused($plainField, equals: m.id)
                                .accessibilityIdentifier("shares_field_\(m.id.uuidString.lowercased())")
                        }
                        .frame(width: 64)
                        .padding(8).background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
                        .foregroundStyle(Theme.Colors.text)
                    } else {
                        Text(PendingLogic.amountText(preview[m.id] ?? 0, model.currency, pending: model.isPending))
                            .foregroundStyle(on ? Theme.Colors.text : Theme.Colors.textMuted)
                    }
                }
                .padding(12)
                .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .id(MathField.share(m.id))
            }
            if model.mode == .shares {
                Text("Total shares: \(ExpenseMath.percentText(model.totalShares))")
                    .font(Theme.body(Theme.FontSize.small, .medium))
                    .foregroundStyle(Theme.Colors.textMuted)
                    .accessibilityIdentifier("total_shares_text")
            } else if model.mode != .equal {
                let isPercent = model.mode == .percent
                let left = isPercent ? model.remainingPercent : model.remaining
                HStack {
                    Text(left == 0 ? (isPercent ? "100% allocated ✓" : "All allocated ✓")
                         : "Remaining: \(isPercent ? ExpenseMath.percentText(left) + "%" : Money.format(left, model.currency))")
                        .font(Theme.body(Theme.FontSize.small, .medium))
                        .foregroundStyle(left == 0 ? Theme.Colors.success : Theme.Colors.warning)
                        .accessibilityIdentifier("remaining_balance_text")
                    Spacer()
                    // Rules 14 and 15.4.
                    if model.splitRemainingResult != nil {
                        Button("Split remaining") { model.splitRemaining() }
                            .font(Theme.body(Theme.FontSize.small, .semibold))
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("split_remaining_button")
                    }
                }
            }
            if model.mode != .equal && model.taxEnabled {
                Text("Shares scale with tax so they add up to the total.")
                    .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
            }
        }
    }
}

/// The fields that accept maths (rules 13 and 16).
enum MathField: Hashable {
    case amount
    case share(UUID)
}

/// The operator keys shown above the keyboard while the amount or a custom share is focused (rules 13, 16).
enum AmountOperator: String, CaseIterable {
    case plus, minus, times, divide

    var symbol: String {
        switch self {
        case .plus: "+"
        case .minus: "\u{2212}"
        case .times: "\u{00D7}"
        case .divide: "\u{00F7}"
        }
    }

    var label: String {
        switch self {
        case .plus: String(localized: "Plus", bundle: .ui)
        case .minus: String(localized: "Minus", bundle: .ui)
        case .times: String(localized: "Times", bundle: .ui)
        case .divide: String(localized: "Divided by", bundle: .ui)
        }
    }
}
