import SwiftUI

/// specs/group-summary.md: total, who paid what vs. their share, and spending by category.
/// Computed from the group data already loaded, so it follows realtime refreshes.
struct GroupSummarySheet: View {
    let model: GroupDetailModel
    let me: UUID?
    @Environment(PrefsStore.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var period: SpendingSummary.Period = .all

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let data = model.data { content(data) }
                }
                .padding(20)
            }
            .screenBackground()
            .navigationTitle("Spending summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder private func content(_ data: GroupDetailData) -> some View {
        let home = prefs.homeCurrency
        let converter = prefs.converter
        let summary = SpendingSummary.compute(
            expenses: data.expenses, shares: data.shares, members: data.members.map(\.userID),
            since: period == .month ? HomeStats.startOfMonth(.now) : nil, scale: home.decimals
        ) { expense, amount in converter.value(amount, expense.currency, savedRateToUSD: expense.rateToUSD) }

        periodPicker

        Card {
            VStack(alignment: .leading, spacing: 4) {
                Text("Total spent").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                Text(Money.format(summary.total, home))
                    .font(Theme.body(Theme.FontSize.heading, .semibold)).foregroundStyle(Theme.Colors.text)
                    .accessibilityIdentifier("summary_total")
                Text(summary.count == 1 ? String(localized: "1 expense", bundle: .ui)
                                        : String(localized: "\(summary.count) expenses", bundle: .ui))
                    .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.text)
                    .accessibilityIdentifier("summary_count")
                Text("In \(home.code). Settle-ups and pending expenses aren't counted.")
                    .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                if summary.pendingCount > 0 {
                    Label(summary.pendingCount == 1
                          ? String(localized: "1 pending expense isn't counted yet.", bundle: .ui)
                          : String(localized: "\(summary.pendingCount) pending expenses aren't counted yet.", bundle: .ui),
                          systemImage: "hourglass")
                        .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.warning)
                        .accessibilityIdentifier("summary_pending_note")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        if summary.count == 0 {
            Text("No spending in this period.")
                .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("summary_empty")
        } else {
            Card {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Who paid what").font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                    Text("Share is each person's part of the spending. Settle-ups aren't counted, so this isn't what anyone owes.")
                        .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 12) {
                    ForEach(summary.people) { person in
                        SummaryPersonRow(name: name(person, members: data.members), person: person, currency: home)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("summary_people_list")
            }

            Card {
                Text("By category").font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 12) {
                    ForEach(summary.categories) { row in
                        SummaryCategoryRow(category: .of(row.id), amount: row.amount, percent: summary.percent(row), currency: home)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("summary_category_list")
            }
        }
    }

    /// Two buttons (not a segmented Picker) so each period has its own accessibility ID.
    private var periodPicker: some View {
        HStack(spacing: 4) {
            ForEach(SpendingSummary.Period.allCases) { option in
                let on = period == option
                let title: LocalizedStringKey = option == .all ? "All time" : "This month"
                Button(title) { period = option }
                    .font(Theme.body(Theme.FontSize.small, .semibold))
                    .foregroundStyle(on ? Theme.Colors.background : Theme.Colors.text)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(on ? Theme.Colors.accent : Theme.Colors.fill, in: Capsule())
                    .accessibilityIdentifier("summary_period_\(option.rawValue)")
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer()
        }
    }

    private func name(_ person: SpendingSummary.Person, members: [GroupMember]) -> String {
        if person.id == me { return String(localized: "You", bundle: .ui) }
        return members.first { $0.userID == person.id }?.firstName ?? String(localized: "Former member", bundle: .ui)
    }
}

private struct SummaryPersonRow: View {
    let name: String
    let person: SpendingSummary.Person
    let currency: Currency

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Theme.body(Theme.FontSize.body, .medium)).foregroundStyle(Theme.Colors.text)
                Text("Paid \(Money.format(person.paid, currency)) · Share \(Money.format(person.share, currency))")
                    .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
            }
            Spacer()
            Text(verbatim: (person.net > 0 ? "+" : "") + Money.format(person.net, currency))
                .font(Theme.body(Theme.FontSize.body, .semibold))
                .foregroundStyle(person.net > 0 ? Theme.Colors.success : person.net < 0 ? Theme.Colors.danger : Theme.Colors.textMuted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("summary_person_\(person.id.uuidString.lowercased())")
    }
}

private struct SummaryCategoryRow: View {
    let category: ExpenseCategory
    let amount: Decimal
    let percent: Int
    let currency: Currency

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: category.systemImage).foregroundStyle(category.color).frame(width: 22)
                Text(category.label).font(Theme.body(Theme.FontSize.body)).foregroundStyle(Theme.Colors.text)
                Spacer()
                Text(Money.format(amount, currency)).font(Theme.body(Theme.FontSize.body, .semibold)).foregroundStyle(Theme.Colors.text)
                Text(verbatim: "\(percent)%").font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                    .frame(width: 40, alignment: .trailing)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.Colors.fill)
                    Capsule().fill(category.color).frame(width: geo.size.width * CGFloat(percent) / 100) // layout only
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("summary_category_\(category.id)")
    }
}
