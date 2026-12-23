import SwiftUI
import WidgetKit

/// specs/balance-widget.md. Draws the snapshot the app saved; never calls the server.
@main
struct BalanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: BalanceWidgetStore.kind, provider: BalanceProvider()) { entry in
            BalanceWidgetView(entry: entry)
                .containerBackground(Theme.Colors.background, for: .widget)
                .widgetURL(BalanceWidgetStore.homeURL)
        }
        .configurationDisplayName("Balance")
        .description("What you owe and are owed, in your home currency.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct BalanceEntry: TimelineEntry {
    let date: Date
    let snapshot: BalanceSnapshot?
    let language: AppLanguage?
}

struct BalanceProvider: TimelineProvider {
    func placeholder(in context: Context) -> BalanceEntry { sample }

    func getSnapshot(in context: Context, completion: @escaping (BalanceEntry) -> Void) {
        let entry = current(at: .now)
        completion(context.isPreview && entry.snapshot == nil ? sample : entry)
    }

    /// The app reloads the widget after each update. The second entry only switches "Updated 3:45 PM"
    /// to "Updated Dec 8" at midnight.
    func getTimeline(in context: Context, completion: @escaping (Timeline<BalanceEntry>) -> Void) {
        var entries = [current(at: .now)]
        let calendar = Calendar.current
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now)) {
            entries.append(current(at: tomorrow))
        }
        completion(Timeline(entries: entries, policy: .never))
    }

    private func current(at date: Date) -> BalanceEntry {
        let store = BalanceWidgetStore.shared
        return BalanceEntry(date: date, snapshot: store?.snapshot, language: store?.language)
    }

    /// Shown in the widget gallery before the app has saved anything.
    private var sample: BalanceEntry {
        let totals = BalanceTotals(owed: 48, owe: 15, currency: .usd)
        return BalanceEntry(date: .now, snapshot: BalanceSnapshot(totals: totals, updatedAt: .now),
                            language: BalanceWidgetStore.shared?.language)
    }
}

struct BalanceWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.locale) private var phoneLocale
    let entry: BalanceEntry

    /// Rule 7: the app's language; the phone's until the app has saved one.
    private var strings: Bundle { entry.language.flatMap(Bundle.strings(for:)) ?? .main }
    private var locale: Locale { entry.language.map { Locale(identifier: $0.rawValue) } ?? phoneLocale }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "Xpenzes")
                .font(Theme.display(Theme.FontSize.title, .semibold))
                .foregroundStyle(Theme.Colors.text)
            Spacer(minLength: 4)
            if let snapshot = entry.snapshot {
                balance(snapshot)
            } else {
                Text(String(localized: "Open Xpenzes to see your balance.", bundle: strings))
                    .font(Theme.body(Theme.FontSize.small))
                    .foregroundStyle(Theme.Colors.textMuted)
                    .minimumScaleFactor(0.7)
                    .accessibilityIdentifier("widget_empty")
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.locale, locale)
    }

    @ViewBuilder private func balance(_ snapshot: BalanceSnapshot) -> some View {
        let totals = snapshot.totals
        let owed = WidgetMetric(label: String(localized: "You are owed", bundle: strings),
                                value: Money.format(totals.owed, totals.currency),
                                color: Theme.Colors.success, id: "widget_owed_total")
        let owe = WidgetMetric(label: String(localized: "You owe", bundle: strings),
                               value: Money.format(totals.owe, totals.currency),
                               color: Theme.Colors.danger, id: "widget_owe_total")
        if family == .systemSmall {
            VStack(alignment: .leading, spacing: 6) { owed; owe }
        } else {
            HStack(alignment: .top, spacing: 16) { owed; owe }
        }
        Spacer(minLength: 4)
        let time = BalanceUpdatedText.format(snapshot.updatedAt, now: entry.date, locale: locale)
        Text(String(localized: "Updated \(time)", bundle: strings))
            .font(Theme.body(Theme.FontSize.caption))
            .foregroundStyle(Theme.Colors.textMuted)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityIdentifier("widget_updated")
    }
}

private struct WidgetMetric: View {
    @Environment(\.widgetFamily) private var family
    let label: String
    let value: String
    let color: Color
    let id: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(Theme.body(Theme.FontSize.caption))
                .foregroundStyle(Theme.Colors.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(value)
                .font(Theme.body(family == .systemSmall ? Theme.FontSize.title : Theme.FontSize.heading, .semibold))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .privacySensitive() // rule 9
                .widgetAccentable()
                .accessibilityIdentifier(id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview(as: .systemSmall) {
    BalanceWidget()
} timeline: {
    BalanceEntry(date: .now, snapshot: BalanceSnapshot(totals: BalanceTotals(owed: 48, owe: 15, currency: .usd), updatedAt: .now), language: .en)
    BalanceEntry(date: .now, snapshot: nil, language: .ja)
}
