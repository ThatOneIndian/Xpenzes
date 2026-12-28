import SwiftUI

/// What `safetyDialogs` shows. Report and Block buttons set it.
enum SafetyRequest: Equatable {
    case report(ReportTarget)
    case block(SafetyPerson)
}

extension View {
    /// The report sheet and the block confirmation of a screen (specs/chat-safety.md).
    /// `onBlocked` runs after someone was blocked.
    func safetyDialogs(_ request: Binding<SafetyRequest?>, onBlocked: @escaping () -> Void = {}) -> some View {
        modifier(SafetyDialogs(request: request, onBlocked: onBlocked))
    }
}

private struct SafetyDialogs: ViewModifier {
    @Binding var request: SafetyRequest?
    let onBlocked: () -> Void

    private struct Report: Identifiable {
        let target: ReportTarget
        var id: String { "\(target.kind.rawValue)-\(target.id)" }
    }

    private var report: Binding<Report?> {
        Binding(get: { if case .report(let target)? = request { Report(target: target) } else { nil } },
                set: { if $0 == nil, case .report? = request { request = nil } })
    }

    private var person: Binding<SafetyPerson?> {
        Binding(get: { if case .block(let person)? = request { person } else { nil } },
                set: { if $0 == nil, case .block? = request { request = nil } })
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: report) { ReportSheet(target: $0.target, onBlocked: onBlocked) }
            .modifier(BlockConfirmation(person: person, onBlocked: onBlocked))
    }
}

/// "Block Ana?", and what went wrong when it failed.
private struct BlockConfirmation: ViewModifier {
    @Binding var person: SafetyPerson?
    let onBlocked: () -> Void
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .alert(person.map { Text("Block \($0.name)?") } ?? Text(verbatim: ""), isPresented: Binding(
                get: { person != nil }, set: { if !$0 { person = nil } }
            ), presenting: person) { person in
                Button("Block", role: .destructive) { Task { await block(person) } }
                    .accessibilityIdentifier("block_confirm")
                Button("Cancel", role: .cancel) {}
                    .accessibilityIdentifier("block_cancel")
            } message: { _ in
                Text("You won't see their messages or comments, and neither of you can send the other friend requests or direct messages. Shared expenses and balances stay. They won't be told.")
            }
            .background {
                Color.clear.alert("Error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button("OK") {}
                } message: {
                    Text(error ?? "").accessibilityIdentifier("block_error")
                }
            }
    }

    private func block(_ person: SafetyPerson) async {
        do {
            try await BlockStore.shared.block(person.id)
            onBlocked()
        } catch {
            self.error = String(localized: "Couldn't block \(person.name). Try again.", bundle: .ui)
        }
    }
}

private struct ReportSheet: View {
    let target: ReportTarget
    let onBlocked: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason: ReportReason?
    @State private var details = ""
    @State private var sending = false
    @State private var sent = false
    @State private var error: String?
    @State private var toBlock: SafetyPerson?
    @FocusState private var detailsFocused: Bool

    private static let maxDetails = 1000

    var body: some View {
        NavigationStack {
            ScrollView {
                Group { if sent { thanks } else { form } }
                    .font(Theme.body())
                    .foregroundStyle(Theme.Colors.text)
                    .padding(20)
            }
            .scrollDismissesKeyboard(.interactively)
            .screenBackground()
            .toolbar {
                if !sent {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") { dismiss() }.disabled(sending).accessibilityIdentifier("report_cancel")
                    }
                }
            }
        }
        .interactiveDismissDisabled(sending)
        .modifier(BlockConfirmation(person: $toBlock) {
            dismiss()
            onBlocked()
        })
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Why are you reporting this?").font(Theme.display(28, .semibold))
            VStack(spacing: 0) {
                ForEach(ReportReason.allCases) { option in
                    Button {
                        reason = option
                        error = nil
                    } label: {
                        HStack {
                            Text(option.label)
                            Spacer()
                            Image(systemName: reason == option ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(reason == option ? Theme.Colors.accent : Theme.Colors.textMuted)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(reason == option ? .isSelected : [])
                    .accessibilityIdentifier("report_reason_\(option.rawValue)")
                }
            }
            .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
            TextField("", text: $details, prompt: Text("Details (optional)").foregroundColor(Theme.Colors.textMuted), axis: .vertical)
                .lineLimit(2...4)
                .focused($detailsFocused)
                .padding(14)
                .background(Theme.Colors.fill, in: RoundedRectangle(cornerRadius: Theme.Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md).stroke(Theme.Colors.border, lineWidth: 1))
                .onChange(of: details) { if details.count > Self.maxDetails { details = String(details.prefix(Self.maxDetails)) } }
                .accessibilityIdentifier("report_details_field")
            if let error { MessageText(text: error, kind: .error, id: "report_error") }
            PrimaryButton(title: "Send report", id: "report_send", isLoading: sending, isEnabled: reason != nil) { Task { await send() } }
        }
        .disabled(sending)
        .screenIdentifier("report_dialog")
    }

    private var thanks: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Thanks for telling us").font(Theme.display(28, .semibold))
            Text("We'll look at your report and remove anything that breaks the Terms of use.")
            PrimaryButton(title: "Done", id: "report_done") { dismiss() }
            if let person = target.person, !BlockStore.shared.ids.contains(person.id) {
                Button(role: .destructive) { toBlock = person } label: {
                    Text("Block \(person.name)").foregroundStyle(Theme.Colors.danger).frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("report_block")
            }
        }
        .screenIdentifier("report_thanks")
    }

    private func send() async {
        guard let reason else { return }
        detailsFocused = false
        sending = true
        error = nil
        defer { sending = false }
        do {
            try await SafetyService.live.report(target, reason, details)
            sent = true
        } catch {
            self.error = SafetyError(error)?.message ?? String(localized: "Couldn't send your report. Try again.", bundle: .ui)
        }
    }
}

/// Report and Block items of a menu; `idPrefix` starts their accessibility identifiers.
struct SafetyMenuItems: View {
    let idPrefix: String
    let target: ReportTarget
    @Binding var request: SafetyRequest?

    var body: some View {
        Button { request = .report(target) } label: { Label("Report", systemImage: "flag") }
            .accessibilityIdentifier("\(idPrefix)_report")
        if let person = target.person {
            Button(role: .destructive) { request = .block(person) } label: { Label("Block \(person.name)", systemImage: "hand.raised") }
                .accessibilityIdentifier("\(idPrefix)_block")
        }
    }
}

/// The "..." button on a person's row: Report and Block.
struct PersonMenuButton: View {
    let person: SafetyPerson
    @Binding var request: SafetyRequest?

    var body: some View {
        Menu {
            SafetyMenuItems(idPrefix: "person_menu", target: .person(person), request: $request)
        } label: {
            Image(systemName: "ellipsis").foregroundStyle(Theme.Colors.textMuted)
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("More options")
        .accessibilityIdentifier("person_menu_\(person.id.uuidString.lowercased())")
    }
}

/// Settings > Blocked people.
struct BlockedPeopleView: View {
    @State private var people: [BlockedPerson]?
    @State private var failed = false
    @State private var working: UUID?
    @State private var error: String?

    var body: some View {
        List {
            if let error { MessageText(text: error, kind: .error, id: "blocked_people_error").listRowBackground(Color.clear) }
            if people?.isEmpty == true {
                Text("You haven't blocked anyone.").foregroundStyle(Theme.Colors.textMuted)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("blocked_people_empty")
            }
            ForEach(people ?? []) { person in
                let id = person.id.uuidString.lowercased()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: person.displayName).font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text)
                        if let u = person.username {
                            Text(verbatim: "@\(u)").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                        }
                    }
                    Spacer()
                    if working == person.id {
                        ProgressView()
                    } else {
                        Button("Unblock") { Task { await unblock(person) } }
                            .buttonStyle(.borderless)
                            .disabled(working != nil)
                            .accessibilityIdentifier("unblock_\(id)")
                    }
                }
                .listRowBackground(Theme.Colors.surface)
                .screenIdentifier("blocked_person_\(id)")
            }
        }
        .font(Theme.body())
        .scrollContentBackground(.hidden)
        .overlay {
            if failed {
                VStack(spacing: 12) {
                    Text("Couldn't load blocked people.").foregroundStyle(Theme.Colors.danger)
                        .accessibilityIdentifier("blocked_people_error")
                    LinkButton(title: "Try again", id: "blocked_people_retry") { Task { await load() } }
                }
                .font(Theme.body())
            } else if people == nil {
                ProgressView()
            }
        }
        .screenBackground()
        .navigationTitle("Blocked people")
        .task { await load() }
        .background { Color.clear.accessibilityElement(children: .contain).accessibilityIdentifier("blocked_people_screen") }
    }

    private func load() async {
        failed = false
        do { people = try await BlockStore.shared.list() }
        catch { if !Task.isCancelled { failed = people == nil } }
    }

    private func unblock(_ person: BlockedPerson) async {
        working = person.id
        error = nil
        defer { working = nil }
        do {
            try await BlockStore.shared.unblock(person.id)
            people?.removeAll { $0.id == person.id }
        } catch {
            self.error = String(localized: "Couldn't unblock \(person.displayName). Try again.", bundle: .ui)
        }
    }
}
