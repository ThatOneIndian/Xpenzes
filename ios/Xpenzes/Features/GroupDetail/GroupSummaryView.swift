import SwiftUI

/// specs/group-summary.md, the Stats sheet: total, highlights, spending over time, who paid what vs.
/// their share, and spending by category.
/// Computed from the group data already loaded, so it follows realtime refreshes.
struct GroupSummarySheet: View {
    let model: GroupDetailModel
    let me: UUID?
    /// The group's name as its screen shows it.
    let title: String
    /// An expense was tapped; the sheet closes itself.
    let onOpenExpense: (Int) -> Void
    @Environment(PrefsStore.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var period: SpendingSummary.Period = .all
    /// Rule 8, both included; nil until Custom is first picked.
    @State private var customRange: ClosedRange<Date>?
    @State private var showShare = false
    @State private var showCompare = false
    @State private var showParts = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let data = model.data { content(data) }
                }
                .padding(20)
            }
            .screenBackground()
            .navigationTitle("Stats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }

    @ViewBuilder private func content(_ data: GroupDetailData) -> some View {
        let home = prefs.homeCurrency
        let converter = prefs.converter
        let members = data.members.map(\.userID)
        let range = bounds(data)
        let toHome = { (expense: GroupExpense, amount: Decimal) in
            converter.value(amount, expense.currency, savedRateToUSD: expense.rateToUSD)
        }
        let summary = SpendingSummary.compute(
            expenses: data.expenses, shares: data.shares, members: members,
            since: range.since, until: range.until, scale: home.decimals, toHome: toHome)
        let stats = GroupStats.compute(
            expenses: data.expenses, shares: data.shares, members: members, summary: summary,
            since: range.since, until: range.until, scale: home.decimals, toHome: toHome)

        periodPicker(data)
        if period == .custom { datePickers(data) }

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
                averages(stats, mine: summary.people.first { $0.id == me && !$0.isFormer }, home: home)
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
            if summary.count > 0 {
                SummaryPartsSection(
                    isOpen: $showParts,
                    parts: showParts ? SpendingSummary.parts(
                        expenses: data.expenses, shares: data.shares, me: me,
                        since: range.since, until: range.until, scale: home.decimals, toHome: toHome) : [],
                    total: summary.total, mine: summary.people.first { $0.id == me && !$0.isFormer }, currency: home,
                    name: { name($0, members: data.members) }
                ) { id in
                    onOpenExpense(id)
                    dismiss()
                }
            }
        }

        if summary.count > 0 {
            Button { showShare = true } label: {
                Label("Share as a picture", systemImage: "square.and.arrow.up")
                    .font(Theme.body(Theme.FontSize.small, .semibold)).foregroundStyle(Theme.Colors.accent)
            }
            .accessibilityIdentifier("stats_share_button")
            .sheet(isPresented: $showShare) {
                StatsShareSheet(data: data, summary: summary, stats: stats, currency: home)
            }
            Button { showCompare = true } label: {
                Label("Compare with another group", systemImage: "arrow.left.arrow.right")
                    .font(Theme.body(Theme.FontSize.small, .semibold)).foregroundStyle(Theme.Colors.accent)
            }
            .accessibilityIdentifier("stats_compare_button")
            .sheet(isPresented: $showCompare) { CompareGroupsSheet(data: data, title: title, me: me) }
        }

        if summary.count == 0 {
            Text("No spending in this period.")
                .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("summary_empty")
        } else {
            StatsHighlightsCard(stats: stats, expenses: data.expenses, currency: home,
                                name: { name($0, members: data.members) }) { id in
                onOpenExpense(id)
                dismiss()
            }
            if let timeline = stats.timeline { StatsTimelineCard(timeline: timeline, currency: home) }

            Card {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Who paid what").font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                    Text("Share is each person's part of the spending. Settle-ups aren't counted, so this isn't what anyone owes.")
                        .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 12) {
                    ForEach(summary.people) { person in
                        SummaryPersonRow(name: name(person.id, members: data.members), person: person, currency: home)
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
                        SummaryCategoryRow(category: .of(row.id), amount: row.amount, percent: summary.percent(row), currency: home,
                                           leaders: stats.categoryLeaders[row.id].map { StatsText.names($0.ids) { name($0, members: data.members) } })
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("summary_category_list")
            }
        }
    }

    /// Two buttons (not a segmented Picker) so each period has its own accessibility ID.
    private func periodPicker(_ data: GroupDetailData) -> some View {
        // Scrolls sideways when large text makes the three wider than the screen.
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 4) {
            ForEach(SpendingSummary.Period.allCases) { option in
                let on = period == option
                let title: LocalizedStringKey = switch option {
                case .all: "All time"
                case .month: "This month"
                case .custom: "Custom"
                }
                Button(title) {
                    if option == .custom, customRange == nil { customRange = defaultRange(data) }
                    period = option
                }
                    .font(Theme.body(Theme.FontSize.small, .semibold))
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(on ? Theme.Colors.background : Theme.Colors.text)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(on ? Theme.Colors.accent : Theme.Colors.fill, in: Capsule())
                    .accessibilityIdentifier("summary_period_\(option.rawValue)")
                    .accessibilityAddTraits(on ? .isSelected : [])
            }
        } }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Rule 8: from the group's oldest expense to today.
    private func defaultRange(_ data: GroupDetailData) -> ClosedRange<Date> {
        let today = Calendar.current.startOfDay(for: .now)
        let oldest = data.expenses.map(\.createdAt).min().map { Calendar.current.startOfDay(for: $0) } ?? today
        return min(oldest, today)...today
    }

    private func bounds(_ data: GroupDetailData) -> (since: Date?, until: Date?) {
        switch period {
        case .all: return (nil, nil)
        case .month: return (HomeStats.startOfMonth(.now), nil)
        case .custom: return GroupStats.bounds(customRange ?? defaultRange(data))
        }
    }

    private func datePickers(_ data: GroupDetailData) -> some View {
        let range = customRange ?? defaultRange(data)
        // Rule 8: moving one end past the other takes the other along.
        let from = Binding { range.lowerBound } set: { customRange = $0...max($0, range.upperBound) }
        let to = Binding { range.upperBound } set: { customRange = min($0, range.lowerBound)...$0 }
        return VStack(spacing: 8) {
            DatePicker("From", selection: from, in: ...Date.now, displayedComponents: .date)
                .accessibilityIdentifier("stats_date_from")
            DatePicker("To", selection: to, in: ...Date.now, displayedComponents: .date)
                .accessibilityIdentifier("stats_date_to")
        }
        .font(Theme.body(Theme.FontSize.body)).foregroundStyle(Theme.Colors.text)
        .tint(Theme.Colors.accent)
        .environment(\.locale, L10n.locale)
    }

    @ViewBuilder private func averages(_ stats: GroupStats, mine: SpendingSummary.Person?, home: Currency) -> some View {
        Group {
            if let mine, stats.count > 0 {
                Text("You paid \(Money.format(mine.paid, home)) · Your share \(Money.format(mine.share, home))")
                    .accessibilityIdentifier("stats_mine")
            }
            if let perPerson = stats.perPerson {
                Text("\(Money.format(perPerson, home)) per person").accessibilityIdentifier("stats_per_person")
            }
            if let perDay = stats.perDay {
                Text("\(Money.format(perDay.amount, home)) per day over \(perDay.days) days")
                    .accessibilityIdentifier("stats_per_day")
            }
        }
        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.text)
    }

    private func name(_ id: UUID, members: [GroupMember]) -> String {
        if id == me { return String(localized: "You", bundle: .ui) }
        return members.first { $0.userID == id }?.firstName ?? String(localized: "Former member", bundle: .ui)
    }
}

/// Rule 31, "How is this calculated?": the expenses behind the total, and the totals they add up to.
private struct SummaryPartsSection: View {
    @Binding var isOpen: Bool
    /// Empty while closed.
    let parts: [SpendingSummary.Part]
    let total: Decimal
    /// Nil when I'm not a member: no shares then.
    let mine: SpendingSummary.Person?
    let currency: Currency
    let name: (UUID) -> String
    let onOpenExpense: (Int) -> Void
    @State private var limit = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { isOpen.toggle() } label: {
                HStack {
                    Text("How is this calculated?").font(Theme.body(Theme.FontSize.small, .medium))
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.caption)
                }
                .foregroundStyle(Theme.Colors.accent)
            }
            .accessibilityIdentifier("stats_parts_toggle")
            if isOpen { list }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var list: some View {
        caption("Every expense in this total, newest first. Other currencies are converted to \(currency.code).")
        VStack(spacing: 0) {
            ForEach(parts.prefix(limit)) { part in
                Button { onOpenExpense(part.id) } label: { row(part) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("stats_part_\(part.id)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stats_parts_list")
        if parts.count > limit {
            Button("Show more") { limit += 50 }
                .font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.accent)
                .accessibilityIdentifier("stats_parts_more")
        }
        Divider().overlay(Theme.Colors.border)
        sum("Total spent", total, id: "stats_parts_total")
        if let mine {
            sum("Your share", mine.share, id: "stats_parts_share")
            sum("You paid", mine.paid, id: "stats_parts_paid")
        }
        if listDiffers {
            caption("Amounts are rounded, so the list can differ slightly from the totals.")
                .accessibilityIdentifier("stats_parts_rounding")
        }
    }

    /// Rule 32.
    private var listDiffers: Bool {
        if parts.map(\.amount).reduce(0, +) != total { return true }
        guard let mine else { return false }
        return parts.map(\.share).reduce(0, +) != mine.share
    }

    private func row(_ part: SpendingSummary.Part) -> some View {
        let expense = part.expense
        let payers = expense.paidAmounts.isEmpty ? String(localized: "Someone", bundle: .ui)
            : StatsText.names(expense.paidAmounts.map(\.userID), name)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(expense.description).font(Theme.body(Theme.FontSize.small, .medium)).foregroundStyle(Theme.Colors.text).lineLimit(2)
                Text("\(StatsText.date(expense.createdAt)) · \(payers) paid")
                if expense.currency != currency { Text(verbatim: Money.format(expense.amount, expense.currency)) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: Money.format(part.amount, currency)).font(Theme.body(Theme.FontSize.small, .semibold)).foregroundStyle(Theme.Colors.text)
                if mine != nil { Text("Your share \(Money.format(part.share, currency))") }
            }
            .multilineTextAlignment(.trailing)
        }
        .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func sum(_ label: LocalizedStringKey, _ amount: Decimal, id: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(verbatim: Money.format(amount, currency)).fontWeight(.semibold)
        }
        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.text)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func caption(_ text: LocalizedStringKey) -> some View {
        Text(text).font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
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
    /// Rule 18, already joined; nil when nobody stands out.
    let leaders: String?

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Image(systemName: category.systemImage).foregroundStyle(category.color).frame(minWidth: 22)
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
            if let leaders {
                Text("Most: \(leaders)")
                    .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("summary_category_\(category.id)")
    }
}
