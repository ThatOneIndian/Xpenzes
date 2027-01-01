import SwiftUI

// MARK: How to pay me (Settings -> Account)

struct PayMethodsScreen: View {
    @State private var model = PayMethodsModel()
    @State private var editor: Editing?
    @State private var removing: PayKind?

    private struct Editing: Identifiable {
        let kind: PayKind?   // nil = adding
        var id: String { kind?.rawValue ?? "new" }
    }

    var body: some View {
        List {
            Section {
                Text("Xpenzes never asks for bank details. We only store your public username and link to the app.")
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                    .accessibilityIdentifier("pay_methods_bank_note")
            }
            switch model.phase {
            case .loading:
                Section { ProgressView().frame(maxWidth: .infinity).accessibilityIdentifier("pay_methods_loading") }
            case .failed:
                Section {
                    Text("Couldn't load your payment methods.").foregroundStyle(Theme.Colors.danger)
                        .accessibilityIdentifier("pay_methods_error_text")
                    Button("Try again") { Task { await model.load() } }.accessibilityIdentifier("pay_methods_retry")
                }
            case .loaded:
                if model.methods.isEmpty {
                    Section {
                        Text("No payment methods yet. Add one so people in your groups can pay you.")
                            .foregroundStyle(Theme.Colors.textMuted).accessibilityIdentifier("pay_methods_empty_text")
                    }
                } else {
                    Section {
                        ForEach(model.methods) { method in row(method) }
                    }
                }
                if model.canAdd {
                    Section {
                        Button { editor = Editing(kind: nil) } label: { Label("Add payment method", systemImage: "plus") }
                            .accessibilityIdentifier("pay_method_add")
                    }
                }
            }
        }
        .font(Theme.body())
        .scrollContentBackground(.hidden)
        .screenBackground()
        .navigationTitle("How to pay me")
        .navigationBarTitleDisplayMode(.inline)
        .screenIdentifier("pay_methods_screen")
        .task { await model.load() }
        .sheet(item: $editor) { PayMethodEditor(model: model, editing: $0.kind) }
        .confirmationDialog(removing.map { String(localized: "Remove \($0.brand)?", bundle: .ui) } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { kind in
            Button("Remove", role: .destructive) {
                removing = nil
                Task { await model.remove(kind: kind) }
            }.accessibilityIdentifier("pay_method_delete_confirm")
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { _ in
            Text("People in your groups won't see it in Settle Up any more.")
        }
        .alert("Something went wrong. Please try again.", isPresented: $model.actionFailed) { Button("OK") {} }
    }

    private func row(_ method: PaymentMethod) -> some View {
        let kind = method.kind
        return HStack(spacing: 8) {
            Button { editor = Editing(kind: kind) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: kind.brand).foregroundStyle(Theme.Colors.text)
                    Text(verbatim: PayLinks.displayHandle(kind, method.handle))
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("pay_method_row_\(kind.rawValue)")
            Button { Task { await model.move(kind, by: -1) } } label: { Image(systemName: "arrow.up") }
                .disabled(!model.canMove(kind, by: -1)).accessibilityLabel("Move up")
                .accessibilityIdentifier("pay_method_move_up_\(kind.rawValue)")
            Button { Task { await model.move(kind, by: 1) } } label: { Image(systemName: "arrow.down") }
                .disabled(!model.canMove(kind, by: 1)).accessibilityLabel("Move down")
                .accessibilityIdentifier("pay_method_move_down_\(kind.rawValue)")
            Button { removing = kind } label: { Image(systemName: "trash").foregroundStyle(Theme.Colors.danger) }
                .accessibilityLabel("Remove")
                .accessibilityIdentifier("pay_method_delete_\(kind.rawValue)")
        }
        .buttonStyle(.borderless)
    }
}

extension PayKind {
    /// Placeholder per kind (rule 3 table).
    var fieldKey: LocalizedStringKey {
        switch self {
        case .venmo: "Venmo username"
        case .cashapp: "Cash App $cashtag"
        case .paypal: "PayPal.me link name"
        }
    }
}

struct PayMethodEditor: View {
    let model: PayMethodsModel
    /// nil = adding; otherwise the kind is fixed.
    let editing: PayKind?
    @Environment(\.dismiss) private var dismiss
    @State private var kind: PayKind
    @State private var text = ""
    @State private var error: PayHandleError?
    @State private var saving = false

    init(model: PayMethodsModel, editing: PayKind?) {
        self.model = model
        self.editing = editing
        let first = editing ?? model.availableKinds.first ?? .venmo
        _kind = State(initialValue: first)
        _text = State(initialValue: editing.flatMap { k in model.methods.first { $0.kind == k }?.handle } ?? "")
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if editing == nil {
                    HStack(spacing: 8) {
                        ForEach(model.availableKinds) { k in
                            Button { kind = k; error = nil } label: {
                                Text(verbatim: k.brand).font(Theme.body(Theme.FontSize.small, .medium))
                                    .foregroundStyle(kind == k ? Theme.Colors.background : Theme.Colors.text)
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(kind == k ? Theme.Colors.accent : Theme.Colors.fill, in: Capsule())
                            }
                            .accessibilityAddTraits(kind == k ? .isSelected : [])
                            .accessibilityIdentifier("pay_method_kind_\(k.rawValue)")
                        }
                    }
                } else {
                    Text(verbatim: kind.brand).font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                }
                XTextField(placeholder: kind.fieldKey, text: $text, id: "pay_method_handle_field", keyboard: .asciiCapable)
                if let error {
                    MessageText(text: PayLinks.errorMessage(error, kind: kind), kind: .error, id: "pay_method_error_text")
                }
                PrimaryButton(title: "Save", id: "pay_method_save", isLoading: saving) { Task { await save() } }
                Spacer()
            }
            .padding(20)
            .screenBackground()
            .navigationTitle(editing == nil ? Text("Add payment method") : Text(verbatim: kind.brand))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Cancel") { dismiss() }.accessibilityIdentifier("pay_method_cancel") } }
            .onChange(of: text) { error = nil }
        }
        .presentationDetents([.medium, .large])
        .screenIdentifier("pay_method_editor")
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let outcome = editing == nil ? await model.add(kind: kind, input: text) : await model.edit(kind: kind, input: text)
        switch outcome {
        case .saved, .failed: dismiss()   // a failure shows the generic alert on the screen behind
        case .invalid(let e): error = e
        }
    }
}

// MARK: Others' methods (Settle Up and profile card)

/// "Pay <first name> with" (Settle Up, debtor only) and the rows of the profile card.
struct PayOptionsView: View {
    enum Mode: Equatable {
        /// `amountText` is the settle field's current text, read when a button is tapped.
        case settle(debt: Decimal, currency: Currency, groupName: String, amountText: String)
        case card
    }

    let model: PayOptionsModel
    let target: UUID
    let firstName: String
    let mode: Mode
    @Environment(\.openURL) private var openURL
    @State private var copiedKind: PayKind?

    private var isSettle: Bool { if case .settle = mode { true } else { false } }
    private var prefix: String { isSettle ? "settle" : "member_card" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isSettle {
                Text("Pay \(firstName) with").font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.textMuted)
            }
            switch model.phase {
            case .loading:
                ProgressView().tint(Theme.Colors.accent).frame(maxWidth: .infinity)
                    .accessibilityIdentifier(isSettle ? "settle_pay_loading" : "member_card_loading")
            case .failed:
                Text("Couldn't load payment options.").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.danger)
                    .accessibilityIdentifier(isSettle ? "settle_pay_error_text" : "member_card_error_text")
            case .loaded(let methods) where methods.isEmpty:
                Text("\(firstName) hasn't added payment methods yet").font(Theme.body(Theme.FontSize.small))
                    .foregroundStyle(Theme.Colors.textMuted)
                    .accessibilityIdentifier(isSettle ? "settle_pay_empty_text" : "member_card_empty_text")
            case .loaded(let methods):
                ForEach(methods) { method in methodRow(method) }
            }
            if isSettle, model.linkOpened {
                Text("Paid \(firstName)? Record it below so your balance updates.")
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.success)
                    .accessibilityIdentifier("settle_paid_prompt")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading) // short content (empty / error text) stays left-aligned
        .task(id: target) { await model.load(target: target) }
    }

    private func link(for method: PaymentMethod) -> (link: PayLink, amount: Decimal, currency: Currency) {
        switch mode {
        case .settle(let debt, let currency, let groupName, let text):
            let amount = PayOptionsModel.settleAmount(fieldText: text, debt: debt, currency: currency)
            return (PayLinks.buildPayLink(kind: method.kind, handle: method.handle, amount: amount, currency: currency,
                                          groupName: groupName, context: .settle), amount, currency)
        case .card:
            return (PayLinks.buildPayLink(kind: method.kind, handle: method.handle, amount: 0, currency: .usd,
                                          groupName: "", context: .card), 0, .usd)
        }
    }

    private func methodRow(_ method: PaymentMethod) -> some View {
        let kind = method.kind
        let built = link(for: method)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button {
                    if let url = URL(string: built.link.url) { openURL(url); model.didOpenLink() }
                } label: {
                    Text("Open \(kind.brand)").font(Theme.body(Theme.FontSize.small, .medium))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Theme.Colors.accent.opacity(0.15), in: Capsule())
                }
                .accessibilityIdentifier(isSettle ? "settle_pay_with_\(kind.rawValue)" : "member_card_pay_\(kind.rawValue)")
                Spacer()
                Button {
                    UIPasteboard.general.string = PayLinks.displayHandle(kind, method.handle)
                    copiedKind = kind
                    Task { try? await Task.sleep(for: .seconds(2)); if copiedKind == kind { copiedKind = nil } }
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: PayLinks.displayHandle(kind, method.handle))
                        if copiedKind == kind { Text("Copied") } else { Image(systemName: "doc.on.doc") }
                    }
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                }
                .accessibilityLabel("Copy")
                .accessibilityIdentifier(isSettle ? "settle_copy_handle_\(kind.rawValue)" : "member_card_copy_\(kind.rawValue)")
            }
            if isSettle, let note = built.link.amountNote {
                Text(PayLinks.amountNoteText(note, amount: built.amount, currency: built.currency))
                    .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                    .accessibilityIdentifier("settle_pay_amount_note_\(kind.rawValue)")
            }
        }
    }
}

/// `member_card` (Group detail -> Members -> the card button).
struct MemberPayCardSheet: View {
    let member: GroupMember
    @State private var model = PayOptionsModel()
    @State private var safety: SafetyRequest?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: member.fullName).font(Theme.display(32, .semibold)).foregroundStyle(Theme.Colors.text)
                        .accessibilityIdentifier("member_card_name")
                    Text("How \(member.firstName) likes to be paid").font(Theme.body(Theme.FontSize.title, .medium))
                        .foregroundStyle(Theme.Colors.text)
                    PayOptionsView(model: model, target: member.userID, firstName: member.firstName, mode: .card)
                    // specs/chat-safety.md: the card only opens for other people.
                    let person = SafetyPerson(id: member.userID, name: member.fullName)
                    HStack(spacing: 24) {
                        Button { safety = .report(.person(person)) } label: { Label("Report", systemImage: "flag").foregroundStyle(Theme.Colors.textMuted) }
                            .accessibilityIdentifier("member_card_report")
                        if !BlockStore.shared.ids.contains(member.userID) {
                            Button(role: .destructive) { safety = .block(person) } label: { Label("Block", systemImage: "hand.raised").foregroundStyle(Theme.Colors.danger) }
                                .accessibilityIdentifier("member_card_block")
                        }
                    }
                    .font(Theme.body(Theme.FontSize.small, .medium))
                }
                .font(Theme.body())
                .padding(20)
            }
            .screenBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() }.accessibilityIdentifier("member_card_done") } }
        }
        .safetyDialogs($safety)
        .presentationDetents([.medium, .large])
        .screenIdentifier("member_card")
    }
}
