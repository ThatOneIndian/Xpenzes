import SwiftUI

/// specs/group-summary.md rules 26-30: pick another group, then see both side by side.
struct CompareGroupsSheet: View {
    let data: GroupDetailData
    /// This group's name as its screen shows it ("You & Ken" for a 1:1 group).
    let title: String
    let me: UUID?
    @Environment(PrefsStore.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var groups: GroupArchive.Sections?
    @State private var picked: GroupSummary?
    @State private var other: GroupDetailData?
    @State private var error: String?
    @State private var attempt = 0

    private struct LoadKey: Equatable {
        let group: UUID?
        let attempt: Int
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let error {
                        MessageText(text: error, kind: .error)
                        LinkButton(title: "Try again", id: "compare_retry") { attempt += 1 }
                    } else if let picked {
                        if let other { comparison(picked, other) } else { spinner }
                    } else if let groups {
                        picker(groups)
                    } else {
                        spinner
                    }
                    if picked != nil {
                        LinkButton(title: "Choose another group", id: "compare_change") { pick(nil) }
                    }
                }
                .padding(20)
            }
            .screenBackground()
            .navigationTitle("Compare groups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .task(id: LoadKey(group: picked?.id, attempt: attempt)) { await load() }
        }
    }

    private var spinner: some View {
        ProgressView().tint(Theme.Colors.accent).frame(maxWidth: .infinity).padding(.top, 40)
    }

    private func pick(_ group: GroupSummary?) {
        error = nil
        other = nil
        picked = group
    }

    private func load() async {
        error = nil
        do {
            if let picked {
                let loaded = try await GroupDetailAPI.load(groupID: picked.id)
                if !Task.isCancelled { other = loaded }
            } else if groups == nil, let me {
                async let mine = GroupsAPI.myGroups(userID: me)
                // Best effort, like the Groups list (archive-group.md rule 9).
                async let archived = try? GroupArchiveAPI.archivedIDs()
                let others = try await mine.filter { $0.id != data.info.id }
                groups = GroupArchive.sections(others, pins: [], archived: await archived ?? [])
            }
        } catch {
            // Picking another group cancels this load; that isn't an error to show.
            if !Task.isCancelled { self.error = AuthAPIError.from(error).userMessage }
        }
    }

    @ViewBuilder private func picker(_ groups: GroupArchive.Sections) -> some View {
        if groups.active.isEmpty && groups.archived.isEmpty {
            Text("You're not in any other groups yet.")
                .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                .accessibilityIdentifier("compare_no_groups")
        } else {
            Text("Compare \(title) with")
                .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(groups.active) { row($0) }
            if !groups.archived.isEmpty {
                Text("Archived (\(groups.archived.count))")
                    .font(Theme.body(Theme.FontSize.small, .semibold)).foregroundStyle(Theme.Colors.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(groups.archived) { row($0) }
            }
        }
    }

    private func row(_ group: GroupSummary) -> some View {
        Button { pick(group) } label: {
            Card {
                HStack {
                    Text(verbatim: group.name).font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(Theme.Colors.textMuted)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("compare_group_\(group.id.uuidString.lowercased())")
    }

    @ViewBuilder private func comparison(_ group: GroupSummary, _ other: GroupDetailData) -> some View {
        let home = prefs.homeCurrency
        let converter = prefs.converter
        let toHome = { (expense: GroupExpense, amount: Decimal) in
            converter.value(amount, expense.currency, savedRateToUSD: expense.rateToUSD)
        }
        let both = GroupComparison(left: GroupComparison.side(data, scale: home.decimals, toHome: toHome),
                                   right: GroupComparison.side(other, scale: home.decimals, toHome: toHome))
        let money = { (amount: Decimal?) in amount.map { Money.format($0, home) } }

        Card {
            HStack(alignment: .top, spacing: 12) {
                side(title, Theme.Colors.accent)
                side(group.name, Theme.Colors.textMuted)
            }
            VStack(spacing: 4) {
                Text(verbatim: difference(both, group.name, home))
                    .font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text)
                    .accessibilityIdentifier("compare_difference")
                Text("All time").font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
            }
            .multilineTextAlignment(.center)
        }
        Card {
            CompareRow(id: "total", label: Text("Total spent"), left: money(both.left.total), right: money(both.right.total))
            CompareRow(id: "count", label: Text("Expenses"), left: "\(both.left.count)", right: "\(both.right.count)")
            CompareRow(id: "per_person", label: Text("Per person"), left: money(both.left.perPerson), right: money(both.right.perPerson))
            CompareRow(id: "per_day", label: Text("Per day"), left: money(both.left.perDay), right: money(both.right.perDay))
            CompareRow(id: "biggest", label: Text("Biggest expense"), left: money(both.left.biggest), right: money(both.right.biggest))
        }
        if !both.categories.isEmpty {
            Card {
                Text("By category").font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(both.categories) { row in
                    CompareRow(id: "category_\(row.id)", label: Text(ExpenseCategory.of(row.id).label),
                               left: money(row.left), right: money(row.right), bars: (row.leftBar, row.rightBar))
                }
            }
        }
    }

    private func side(_ name: String, _ color: Color) -> some View {
        VStack(spacing: 6) {
            Capsule().fill(color).frame(width: 28, height: 6)
            Text(verbatim: name).font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.text)
                .multilineTextAlignment(.center)
                // Half the screen each: bigger than this, long words break in the middle.
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .frame(maxWidth: .infinity)
    }

    private func difference(_ both: GroupComparison, _ otherName: String, _ home: Currency) -> String {
        let gap = both.left.total - both.right.total
        if gap == 0 { return String(localized: "Both groups spent the same.", bundle: .ui) }
        return String(localized: "\(gap > 0 ? title : otherName) spent \(Money.format(abs(gap), home)) more.", bundle: .ui)
    }
}

/// One stat for both groups; nothing when neither has it (rule 28).
private struct CompareRow: View {
    let id: String
    let label: Text
    let left: String?
    let right: String?
    var bars: (left: Int, right: Int)?

    var body: some View {
        if left != nil || right != nil {
            VStack(spacing: 4) {
                label.font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                HStack(alignment: .top, spacing: 12) {
                    value(left, bars?.left, Theme.Colors.accent)
                    value(right, bars?.right, Theme.Colors.textMuted)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("compare_\(id)")
        }
    }

    private func value(_ text: String?, _ percent: Int?, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: text ?? "–").font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.text)
                .lineLimit(1).minimumScaleFactor(0.6)
            if let percent {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.Colors.fill)
                        Capsule().fill(color).frame(width: geo.size.width * CGFloat(percent) / 100) // layout only
                    }
                }
                .frame(height: 6)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
