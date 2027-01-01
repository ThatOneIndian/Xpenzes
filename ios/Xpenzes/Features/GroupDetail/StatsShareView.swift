import SwiftUI

/// specs/group-summary.md rules 21-25: the picture, two switches, and the system share sheet.
struct StatsShareSheet: View {
    let data: GroupDetailData
    let summary: SpendingSummary
    let stats: GroupStats
    let currency: Currency
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @State private var showNames = true
    @State private var showAmounts = true
    @State private var file: ShareFile?
    @State private var failed = false

    var body: some View {
        let picture = StatsPicture(recap: .make(data: data, summary: summary, stats: stats, currency: currency,
                                                showNames: showNames, showAmounts: showAmounts))
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    picture
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl))
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xl).stroke(Theme.Colors.border, lineWidth: 1))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("stats_share_preview")
                    VStack(spacing: 12) {
                        Toggle("Show names", isOn: $showNames).accessibilityIdentifier("stats_share_names")
                        Toggle("Show amounts", isOn: $showAmounts).accessibilityIdentifier("stats_share_amounts")
                    }
                    .font(Theme.body()).foregroundStyle(Theme.Colors.text).tint(Theme.Colors.accent)
                    PrimaryButton(title: "Share", id: "stats_share_send") { share(picture) }
                }
                .padding(20)
            }
            .screenBackground()
            .navigationTitle("Share stats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .sheet(item: $file) { ShareSheet(url: $0.url) }
            .alert("Could not create the picture.", isPresented: $failed) { Button("OK") {} }
        }
    }

    private func share(_ picture: StatsPicture) {
        // The renderer starts from a bare environment, so the app's mode and language are passed in.
        let renderer = ImageRenderer(content: picture
            .environment(\.colorScheme, colorScheme)
            .environment(\.locale, locale))
        renderer.scale = 3
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xpenzes-stats.png")
        do {
            guard let png = renderer.uiImage?.pngData() else { throw CocoaError(.fileWriteUnknown) }
            try png.write(to: url, options: .atomic)
            file = ShareFile(url: url)
        } catch {
            failed = true
        }
    }
}

/// The picture itself. A fixed width and text size, so the preview is what gets sent (rule 25).
struct StatsPicture: View {
    let recap: StatsRecap

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: recap.title).font(Theme.display(30, .semibold)).foregroundStyle(Theme.Colors.text)
                    .lineLimit(2)
                Text(verbatim: recap.dates).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let total = recap.total {
                    Text("Total spent").font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                    headline(total)
                    Text(verbatim: [recap.count, recap.perPerson].compactMap { $0 }.joined(separator: " · "))
                        .font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.text)
                } else {
                    headline(recap.count)
                }
            }
            if !recap.rows.isEmpty {
                Divider().overlay(Theme.Colors.border)
                VStack(spacing: 12) {
                    ForEach(recap.rows) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(label(row.kind)).font(Theme.body(Theme.FontSize.small)).foregroundStyle(Theme.Colors.textMuted)
                            Spacer(minLength: 0)
                            VStack(alignment: .trailing, spacing: 1) {
                                Text(verbatim: row.value).font(Theme.body(Theme.FontSize.body, .medium))
                                    .foregroundStyle(Theme.Colors.text).multilineTextAlignment(.trailing).lineLimit(2)
                                if let detail = row.detail {
                                    Text(verbatim: detail).font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
                                }
                            }
                        }
                    }
                }
            }
            if !recap.categories.isEmpty {
                Divider().overlay(Theme.Colors.border)
                VStack(spacing: 10) {
                    ForEach(recap.categories) { row in
                        let category = ExpenseCategory.of(row.id)
                        HStack {
                            Image(systemName: category.systemImage).foregroundStyle(category.color).frame(width: 22)
                            Text(category.label).foregroundStyle(Theme.Colors.text)
                            Spacer()
                            if let amount = row.amount { Text(verbatim: amount).foregroundStyle(Theme.Colors.text) }
                            Text(verbatim: "\(row.percent)%").foregroundStyle(Theme.Colors.textMuted).frame(width: 44, alignment: .trailing)
                        }
                        .font(Theme.body(Theme.FontSize.small))
                    }
                }
            }
            Text("Made with Xpenzes").font(Theme.body(Theme.FontSize.caption)).foregroundStyle(Theme.Colors.textMuted)
        }
        .padding(24)
        .frame(width: 335, alignment: .leading)
        .background(Theme.Colors.surface)
        .dynamicTypeSize(.large)
    }

    private func headline(_ text: String) -> some View {
        Text(verbatim: text).font(Theme.body(34, .semibold)).foregroundStyle(Theme.Colors.text)
            .lineLimit(1).minimumScaleFactor(0.5)
    }

    private func label(_ kind: StatsRecap.Kind) -> LocalizedStringKey {
        switch kind {
        case .spentMost: "Spent the most"
        case .paidMost: "Paid the most"
        case .biggest: "Biggest expense"
        case .priciestDay: "Priciest day"
        case .mostAdded: "Most expenses added"
        }
    }
}
