import SwiftUI

enum StatsText {
    static func names(_ ids: [UUID], _ name: (UUID) -> String) -> String {
        let cjk = ["ja", "zh"].contains(L10n.locale.language.languageCode?.identifier)
        return ids.map(name).joined(separator: cjk ? "、" : ", ")
    }

    static func date(_ day: Date) -> String {
        day.formatted(Date.FormatStyle().year().month(.abbreviated).day().locale(L10n.locale))
    }

    static func bar(_ day: Date, _ unit: GroupStats.Timeline.Unit) -> String {
        switch unit {
        case .day: date(day)
        case .month: day.formatted(Date.FormatStyle().year().month(.abbreviated).locale(L10n.locale))
        case .year: day.formatted(Date.FormatStyle().year().locale(L10n.locale))
        }
    }
}

/// specs/group-summary.md, "Highlights". Nothing at all when there are no rows.
struct StatsHighlightsCard: View {
    let stats: GroupStats
    let expenses: [GroupExpense]
    let currency: Currency
    let name: (UUID) -> String
    let onOpenExpense: (Int) -> Void

    private struct Row: Identifiable {
        let id: String
        let label: LocalizedStringKey
        let value: String
        let detail: String
        var expenseID: Int?
    }

    private var rows: [Row] {
        var rows: [Row] = []
        func people(_ id: String, _ label: LocalizedStringKey, _ leader: GroupStats.Leader?) {
            guard let leader else { return }
            rows.append(Row(id: id, label: label, value: StatsText.names(leader.ids, name), detail: Money.format(leader.amount, currency)))
        }
        func description(_ id: Int) -> String { expenses.first { $0.id == id }?.description ?? "" }
        people("stats_spent_most", "Spent the most", stats.spentMost)
        people("stats_spent_least", "Spent the least", stats.spentLeast)
        people("stats_paid_most", "Paid the most", stats.paidMost)
        if let biggest = stats.biggest {
            rows.append(Row(id: "stats_biggest", label: "Biggest expense", value: description(biggest.expenseID),
                            detail: Money.format(biggest.amount, currency), expenseID: biggest.expenseID))
        }
        if let day = stats.priciestDay {
            rows.append(Row(id: "stats_priciest_day", label: "Priciest day", value: StatsText.date(day.day),
                            detail: Money.format(day.amount, currency)))
        }
        if let added = stats.mostAdded {
            rows.append(Row(id: "stats_most_added", label: "Most expenses added", value: StatsText.names(added.ids, name),
                            detail: added.count == 1 ? String(localized: "1 expense", bundle: .ui)
                                                     : String(localized: "\(added.count) expenses", bundle: .ui)))
        }
        if let talked = stats.mostTalked {
            rows.append(Row(id: "stats_most_talked", label: "Most talked about", value: description(talked.expenseID),
                            detail: L10n.comments(talked.count), expenseID: talked.expenseID))
        }
        return rows
    }

    var body: some View {
        let rows = rows
        if !rows.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Highlights").font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                    Text("Spent is each person's share. Paid is what they put in up front.")
                        .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 14) {
                    ForEach(rows) { row in
                        if let id = row.expenseID {
                            Button { onOpenExpense(id) } label: { line(row, opens: true) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier(row.id)
                        } else {
                            line(row, opens: false)
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier(row.id)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("stats_highlights")
            }
        }
    }

    private func line(_ row: Row, opens: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(row.label).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: row.value).font(Theme.body(Theme.FontSize.body, .medium))
                    .foregroundStyle(opens ? Theme.Colors.accent : Theme.Colors.text)
                    .multilineTextAlignment(.trailing).lineLimit(3)
                Text(verbatim: row.detail).font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
            }
        }
        .contentShape(Rectangle())
    }
}

/// specs/group-summary.md, "Spending over time": one bar per day, month or year.
struct StatsTimelineCard: View {
    let timeline: GroupStats.Timeline
    let currency: Currency
    /// The tapped bar; the highest one until then, or when the period no longer has it.
    @State private var picked: Date?

    private let height: CGFloat = 110

    var body: some View {
        let highest = timeline.highest
        let selected = timeline.bars.first { $0.day == picked } ?? highest
        Card {
            VStack(alignment: .leading, spacing: 4) {
                Text("Spending over time").font(Theme.body(Theme.FontSize.title, .medium)).foregroundStyle(Theme.Colors.text)
                if let selected {
                    Text(verbatim: "\(StatsText.bar(selected.day, timeline.unit)) · \(Money.format(selected.amount, currency))")
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                        .accessibilityIdentifier("stats_timeline_selected")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 6) {
                HStack(alignment: .bottom, spacing: timeline.bars.count > 12 ? 2 : 6) {
                    ForEach(timeline.bars, id: \.day) { bar in
                        let on = bar.day == selected?.day
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(on ? Theme.Colors.accent : Theme.Colors.accent.opacity(0.4))
                                .frame(height: max(2, height * CGFloat(percent(bar, of: highest)) / 100)) // layout only
                        }
                        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                        .contentShape(Rectangle())
                        .onTapGesture { picked = bar.day }
                        .accessibilityElement()
                        .accessibilityLabel(Text(verbatim: "\(StatsText.bar(bar.day, timeline.unit)), \(Money.format(bar.amount, currency))"))
                        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .frame(maxWidth: .infinity)
                HStack {
                    if let first = timeline.bars.first { Text(verbatim: StatsText.bar(first.day, timeline.unit)) }
                    Spacer()
                    if let last = timeline.bars.last { Text(verbatim: StatsText.bar(last.day, timeline.unit)) }
                }
                .font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("stats_timeline")
        }
    }

    private func percent(_ bar: GroupStats.Day, of highest: GroupStats.Day?) -> Int {
        guard let top = highest?.amount, top > 0 else { return 0 }
        return NSDecimalNumber(decimal: Money.round(bar.amount * 100 / top, scale: 0)).intValue
    }
}
